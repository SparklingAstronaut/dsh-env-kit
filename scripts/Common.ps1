$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$script:KitRoot = Split-Path $PSScriptRoot -Parent
$script:KitIsWindows = ($env:OS -eq 'Windows_NT') -or ($PSVersionTable.PSEdition -eq 'Desktop')
$script:KitIsMacOS = -not $script:KitIsWindows -and ([Environment]::OSVersion.Platform -eq [PlatformID]::Unix)
$script:KitHomeAnchor = $null

function Initialize-KitWinFast {
    if (-not $script:KitIsWindows -or ('DshKitWinFast' -as [type])) { return }
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Text;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.Win32.SafeHandles;

public sealed class DshKitTreeEntry {
    public string RelPath { get; set; }
    public string Type { get; set; }
    public string FullPath { get; set; }
    public string Sha256 { get; set; }
    public bool IsLink { get; set; }
}

public static class DshKitWinFast {
    private static readonly char[] HexChars = "0123456789abcdef".ToCharArray();

    private const uint GENERIC_READ = 0x80000000;
    private const uint GENERIC_WRITE = 0x40000000;
    private const uint DELETE_ACCESS = 0x00010000;
    private const uint FILE_LIST_DIRECTORY = 0x0001;
    private const uint FILE_READ_ATTRIBUTES = 0x0080;
    private const uint FILE_WRITE_ATTRIBUTES = 0x0100;
    private const uint FILE_SHARE_READ = 0x00000001;
    private const uint FILE_SHARE_WRITE = 0x00000002;
    private const uint FILE_SHARE_DELETE = 0x00000004;
    private const uint CREATE_NEW = 1;
    private const uint OPEN_EXISTING = 3;
    private const uint FILE_ATTRIBUTE_READONLY = 0x00000001;
    private const uint FILE_ATTRIBUTE_DIRECTORY = 0x00000010;
    private const uint FILE_ATTRIBUTE_NORMAL = 0x00000080;
    private const uint FILE_ATTRIBUTE_REPARSE_POINT = 0x00000400;
    private const uint FILE_FLAG_BACKUP_SEMANTICS = 0x02000000;
    private const uint FILE_FLAG_OPEN_REPARSE_POINT = 0x00200000;
    private const uint FILE_FLAG_SEQUENTIAL_SCAN = 0x08000000;
    private const int ERROR_FILE_NOT_FOUND = 2;
    private const int ERROR_PATH_NOT_FOUND = 3;
    private const int ERROR_ACCESS_DENIED = 5;
    private const int ERROR_FILE_EXISTS = 80;
    private const int ERROR_ALREADY_EXISTS = 183;
    private const int FileBasicInfoClass = 0;
    private const int FileDispositionInfoClass = 4;

    [StructLayout(LayoutKind.Sequential)]
    private struct BY_HANDLE_FILE_INFORMATION {
        public uint FileAttributes;
        public System.Runtime.InteropServices.ComTypes.FILETIME CreationTime;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastAccessTime;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastWriteTime;
        public uint VolumeSerialNumber;
        public uint FileSizeHigh;
        public uint FileSizeLow;
        public uint NumberOfLinks;
        public uint FileIndexHigh;
        public uint FileIndexLow;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct FILE_DISPOSITION_INFO {
        public byte DeleteFile;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct FILE_BASIC_INFO {
        public long CreationTime;
        public long LastAccessTime;
        public long LastWriteTime;
        public long ChangeTime;
        public uint FileAttributes;
    }

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern SafeFileHandle CreateFileW(
        string lpFileName, uint dwDesiredAccess, uint dwShareMode, IntPtr lpSecurityAttributes,
        uint dwCreationDisposition, uint dwFlagsAndAttributes, IntPtr hTemplateFile);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetFileInformationByHandle(
        SafeFileHandle hFile, out BY_HANDLE_FILE_INFORMATION lpFileInformation);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetFileInformationByHandle(
        SafeFileHandle hFile, int FileInformationClass, IntPtr lpFileInformation, uint dwBufferSize);

    private static int GetDop() {
        int n = Environment.ProcessorCount;
        if (n < 4) n = 4;
        if (n > 16) n = 16;
        return n;
    }

    private static string TrimTrailingSeparators(string path) {
        if (string.IsNullOrEmpty(path)) return path;
        string root = Path.GetPathRoot(path);
        string trimmed = path.TrimEnd('\\', '/');
        if (string.IsNullOrEmpty(trimmed) || (!string.IsNullOrEmpty(root) && trimmed.Length < root.TrimEnd('\\', '/').Length)) {
            return path;
        }
        return trimmed;
    }

    private static void DisposeAll(List<SafeFileHandle> handles) {
        for (int i = handles.Count - 1; i >= 0; i--) {
            SafeFileHandle h = handles[i];
            if (h != null && !h.IsClosed) {
                h.Dispose();
            }
        }
        handles.Clear();
    }

    private static SafeFileHandle OpenPinnedDirectory(string path, bool allowDeleteSelf, out uint attrs, out bool missing) {
        missing = false;
        attrs = 0;
        uint access = FILE_LIST_DIRECTORY | FILE_READ_ATTRIBUTES;
        if (allowDeleteSelf) {
            access |= DELETE_ACCESS | FILE_WRITE_ATTRIBUTES;
        }
        // Omit FILE_SHARE_DELETE so this directory cannot be renamed or replaced with a junction while pinned.
        SafeFileHandle handle = CreateFileW(
            path, access, FILE_SHARE_READ | FILE_SHARE_WRITE, IntPtr.Zero,
            OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, IntPtr.Zero);
        if (handle.IsInvalid) {
            int err = Marshal.GetLastWin32Error();
            handle.Dispose();
            if (err == ERROR_FILE_NOT_FOUND || err == ERROR_PATH_NOT_FOUND) {
                missing = true;
                return null;
            }
            throw new Win32Exception(err, "Cannot open directory: " + path);
        }
        BY_HANDLE_FILE_INFORMATION info;
        if (!GetFileInformationByHandle(handle, out info)) {
            int err = Marshal.GetLastWin32Error();
            handle.Dispose();
            throw new Win32Exception(err, "Cannot inspect directory: " + path);
        }
        attrs = info.FileAttributes;
        return handle;
    }

    private static void ClearReadOnlyByHandle(SafeFileHandle handle, uint currentAttrs, string path) {
        if ((currentAttrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0 || (currentAttrs & FILE_ATTRIBUTE_READONLY) == 0) {
            return;
        }
        uint newAttrs = currentAttrs & ~FILE_ATTRIBUTE_READONLY;
        if (newAttrs == 0) newAttrs = FILE_ATTRIBUTE_NORMAL;
        FILE_BASIC_INFO basic = new FILE_BASIC_INFO();
        basic.FileAttributes = newAttrs;
        int size = Marshal.SizeOf(typeof(FILE_BASIC_INFO));
        IntPtr ptr = Marshal.AllocHGlobal(size);
        try {
            Marshal.StructureToPtr(basic, ptr, false);
            if (!SetFileInformationByHandle(handle, FileBasicInfoClass, ptr, (uint)size)) {
                throw new Win32Exception(Marshal.GetLastWin32Error(), "Cannot clear ReadOnly: " + path);
            }
        } finally {
            Marshal.FreeHGlobal(ptr);
        }
    }

    private static void DeleteByHandle(SafeFileHandle handle, string path) {
        FILE_DISPOSITION_INFO disp = new FILE_DISPOSITION_INFO();
        disp.DeleteFile = 1;
        int size = Marshal.SizeOf(typeof(FILE_DISPOSITION_INFO));
        IntPtr ptr = Marshal.AllocHGlobal(size);
        try {
            Marshal.StructureToPtr(disp, ptr, false);
            if (!SetFileInformationByHandle(handle, FileDispositionInfoClass, ptr, (uint)size)) {
                throw new Win32Exception(Marshal.GetLastWin32Error(), "Cannot delete path: " + path);
            }
        } finally {
            Marshal.FreeHGlobal(ptr);
        }
    }

    private static SafeFileHandle OpenRegularFileForRead(string path, out bool missing) {
        missing = false;
        SafeFileHandle handle = CreateFileW(
            path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_DELETE, IntPtr.Zero,
            OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_SEQUENTIAL_SCAN, IntPtr.Zero);
        if (handle.IsInvalid) {
            int err = Marshal.GetLastWin32Error();
            handle.Dispose();
            if (err == ERROR_FILE_NOT_FOUND || err == ERROR_PATH_NOT_FOUND) {
                missing = true;
                return null;
            }
            throw new Win32Exception(err, "Cannot open file: " + path);
        }
        BY_HANDLE_FILE_INFORMATION info;
        if (!GetFileInformationByHandle(handle, out info)) {
            int err = Marshal.GetLastWin32Error();
            handle.Dispose();
            throw new Win32Exception(err, "Cannot inspect file: " + path);
        }
        if ((info.FileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
            handle.Dispose();
            throw new IOException("拒绝读取链接：" + path);
        }
        if ((info.FileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
            handle.Dispose();
            throw new IOException("Expected file, found directory: " + path);
        }
        return handle;
    }

    private static SafeFileHandle OpenRegularFileForWrite(string path) {
        SafeFileHandle handle = CreateFileW(
            path, GENERIC_WRITE | FILE_READ_ATTRIBUTES | FILE_WRITE_ATTRIBUTES, 0, IntPtr.Zero,
            CREATE_NEW, FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT, IntPtr.Zero);
        if (!handle.IsInvalid) {
            return handle;
        }
        int err = Marshal.GetLastWin32Error();
        handle.Dispose();
        if (err != ERROR_FILE_EXISTS && err != ERROR_ALREADY_EXISTS) {
            throw new Win32Exception(err, "Cannot create destination file: " + path);
        }
        handle = CreateFileW(
            path, GENERIC_WRITE | FILE_READ_ATTRIBUTES | FILE_WRITE_ATTRIBUTES, 0, IntPtr.Zero,
            OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, IntPtr.Zero);
        if (handle.IsInvalid) {
            int openErr = Marshal.GetLastWin32Error();
            handle.Dispose();
            if (openErr != ERROR_ACCESS_DENIED) {
                throw new Win32Exception(openErr, "Cannot open destination file: " + path);
            }
            // Possibly ReadOnly: open attributes-only with NO_FOLLOW to inspect before clearing ReadOnly.
            SafeFileHandle attrHandle = CreateFileW(
                path, FILE_READ_ATTRIBUTES | FILE_WRITE_ATTRIBUTES, 0, IntPtr.Zero,
                OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, IntPtr.Zero);
            if (attrHandle.IsInvalid) {
                int attrErr = Marshal.GetLastWin32Error();
                attrHandle.Dispose();
                throw new Win32Exception(attrErr, "Cannot inspect destination file: " + path);
            }
            try {
                BY_HANDLE_FILE_INFORMATION attrInfo;
                if (!GetFileInformationByHandle(attrHandle, out attrInfo)) {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "Cannot inspect destination file: " + path);
                }
                if ((attrInfo.FileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
                    throw new IOException("拒绝写入链接：" + path);
                }
                if ((attrInfo.FileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
                    throw new IOException("Destination is a directory: " + path);
                }
                if (attrInfo.NumberOfLinks > 1) {
                    throw new IOException("拒绝写入硬链接：" + path);
                }
                if ((attrInfo.FileAttributes & FILE_ATTRIBUTE_READONLY) == 0) {
                    throw new Win32Exception(openErr, "Cannot open destination file: " + path);
                }
                ClearReadOnlyByHandle(attrHandle, attrInfo.FileAttributes, path);
            } finally {
                attrHandle.Dispose();
            }
            handle = CreateFileW(
                path, GENERIC_WRITE | FILE_READ_ATTRIBUTES | FILE_WRITE_ATTRIBUTES, 0, IntPtr.Zero,
                OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, IntPtr.Zero);
            if (handle.IsInvalid) {
                int retryErr = Marshal.GetLastWin32Error();
                handle.Dispose();
                throw new Win32Exception(retryErr, "Cannot reopen destination file: " + path);
            }
        }
        BY_HANDLE_FILE_INFORMATION info;
        if (!GetFileInformationByHandle(handle, out info)) {
            int infoErr = Marshal.GetLastWin32Error();
            handle.Dispose();
            throw new Win32Exception(infoErr, "Cannot inspect destination file: " + path);
        }
        if ((info.FileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
            handle.Dispose();
            throw new IOException("拒绝写入链接：" + path);
        }
        if ((info.FileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
            handle.Dispose();
            throw new IOException("Destination is a directory: " + path);
        }
        if (info.NumberOfLinks > 1) {
            handle.Dispose();
            throw new IOException("拒绝写入硬链接：" + path);
        }
        return handle;
    }

    private static bool PinAncestorsFromAnchor(string anchorDir, string targetPath, bool includeLeaf, List<SafeFileHandle> pinnedDirs) {
        if (string.IsNullOrEmpty(anchorDir)) return true;
        string anchorTrim = TrimTrailingSeparators(Path.GetFullPath(anchorDir));
        string targetTrim = TrimTrailingSeparators(Path.GetFullPath(targetPath));
        string limitPath = includeLeaf ? targetTrim : TrimTrailingSeparators(Path.GetDirectoryName(targetTrim));
        if (string.IsNullOrEmpty(limitPath)) return true;
        if (!string.Equals(limitPath, anchorTrim, StringComparison.OrdinalIgnoreCase) &&
            !limitPath.StartsWith(anchorTrim + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase)) {
            throw new IOException("路径超出受管根目录：" + targetPath);
        }
        uint aAttrs;
        bool aMissing;
        SafeFileHandle ah = OpenPinnedDirectory(anchorTrim, false, out aAttrs, out aMissing);
        if (aMissing) return false;
        if ((aAttrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
            ah.Dispose();
            throw new IOException("拒绝通过链接访问：" + anchorTrim);
        }
        if ((aAttrs & FILE_ATTRIBUTE_DIRECTORY) == 0) {
            ah.Dispose();
            throw new IOException("Expected directory: " + anchorTrim);
        }
        pinnedDirs.Add(ah);
        if (string.Equals(limitPath, anchorTrim, StringComparison.OrdinalIgnoreCase)) return true;
        string rel = limitPath.Substring(anchorTrim.Length + 1);
        string[] parts = rel.Split(new char[] { '\\', '/' }, StringSplitOptions.RemoveEmptyEntries);
        string cur = anchorTrim;
        for (int i = 0; i < parts.Length; i++) {
            cur = cur + Path.DirectorySeparatorChar + parts[i];
            uint dAttrs;
            bool dMissing;
            SafeFileHandle dh = OpenPinnedDirectory(cur, false, out dAttrs, out dMissing);
            if (dMissing) return false;
            if ((dAttrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
                dh.Dispose();
                throw new IOException("拒绝通过链接访问：" + cur);
            }
            if ((dAttrs & FILE_ATTRIBUTE_DIRECTORY) == 0) {
                dh.Dispose();
                throw new IOException("Expected directory: " + cur);
            }
            pinnedDirs.Add(dh);
        }
        return true;
    }

    private static void EnsurePinnedParentDir(string anchorDir, string targetPath, List<SafeFileHandle> pinnedDirs) {
        string targetTrim = TrimTrailingSeparators(Path.GetFullPath(targetPath));
        string parentDir = TrimTrailingSeparators(Path.GetDirectoryName(targetTrim));
        if (string.IsNullOrEmpty(parentDir)) return;
        if (string.IsNullOrEmpty(anchorDir)) {
            uint pAttrs;
            bool pMissing;
            SafeFileHandle ph = OpenPinnedDirectory(parentDir, false, out pAttrs, out pMissing);
            if (pMissing) {
                Directory.CreateDirectory(parentDir);
                ph = OpenPinnedDirectory(parentDir, false, out pAttrs, out pMissing);
                if (pMissing) throw new IOException("Destination parent vanished: " + parentDir);
            }
            if ((pAttrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
                ph.Dispose();
                throw new IOException("拒绝通过链接访问：" + parentDir);
            }
            if ((pAttrs & FILE_ATTRIBUTE_DIRECTORY) == 0) {
                ph.Dispose();
                throw new IOException("Expected directory: " + parentDir);
            }
            pinnedDirs.Add(ph);
            return;
        }
        string anchorTrim = TrimTrailingSeparators(Path.GetFullPath(anchorDir));
        if (!string.Equals(parentDir, anchorTrim, StringComparison.OrdinalIgnoreCase) &&
            !parentDir.StartsWith(anchorTrim + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase)) {
            throw new IOException("路径超出受管根目录：" + targetPath);
        }
        uint aAttrs;
        bool aMissing;
        SafeFileHandle ah = OpenPinnedDirectory(anchorTrim, false, out aAttrs, out aMissing);
        if (aMissing) {
            Directory.CreateDirectory(anchorTrim);
            ah = OpenPinnedDirectory(anchorTrim, false, out aAttrs, out aMissing);
            if (aMissing) throw new IOException("Anchor directory vanished: " + anchorTrim);
        }
        if ((aAttrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
            ah.Dispose();
            throw new IOException("拒绝通过链接访问：" + anchorTrim);
        }
        if ((aAttrs & FILE_ATTRIBUTE_DIRECTORY) == 0) {
            ah.Dispose();
            throw new IOException("Expected directory: " + anchorTrim);
        }
        pinnedDirs.Add(ah);
        if (string.Equals(parentDir, anchorTrim, StringComparison.OrdinalIgnoreCase)) return;
        string rel = parentDir.Substring(anchorTrim.Length + 1);
        string[] parts = rel.Split(new char[] { '\\', '/' }, StringSplitOptions.RemoveEmptyEntries);
        string cur = anchorTrim;
        for (int i = 0; i < parts.Length; i++) {
            cur = cur + Path.DirectorySeparatorChar + parts[i];
            uint dAttrs;
            bool dMissing;
            SafeFileHandle dh = OpenPinnedDirectory(cur, false, out dAttrs, out dMissing);
            if (dMissing) {
                Directory.CreateDirectory(cur);
                dh = OpenPinnedDirectory(cur, false, out dAttrs, out dMissing);
                if (dMissing) throw new IOException("Destination ancestor vanished: " + cur);
            }
            if ((dAttrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
                dh.Dispose();
                throw new IOException("拒绝通过链接访问：" + cur);
            }
            if ((dAttrs & FILE_ATTRIBUTE_DIRECTORY) == 0) {
                dh.Dispose();
                throw new IOException("Destination is not a directory: " + cur);
            }
            pinnedDirs.Add(dh);
        }
    }

    public static void CopyFileNoLinks(string fromAnchor, string toAnchor, string fromFile, string toFile) {
        List<SafeFileHandle> pinned = new List<SafeFileHandle>(32);
        try {
            if (!PinAncestorsFromAnchor(fromAnchor, fromFile, false, pinned)) {
                throw new FileNotFoundException("Source ancestor missing: " + fromFile, fromFile);
            }
            EnsurePinnedParentDir(toAnchor, toFile, pinned);
            bool srcMissing;
            SafeFileHandle srcHandle = OpenRegularFileForRead(fromFile, out srcMissing);
            if (srcMissing) throw new FileNotFoundException("Source file missing: " + fromFile, fromFile);
            using (FileStream srcFs = new FileStream(srcHandle, FileAccess.Read, 65536)) {
                SafeFileHandle dstHandle = OpenRegularFileForWrite(toFile);
                using (FileStream dstFs = new FileStream(dstHandle, FileAccess.Write, 65536)) {
                    dstFs.SetLength(0);
                    srcFs.CopyTo(dstFs, 65536);
                }
            }
        } finally {
            DisposeAll(pinned);
        }
    }

    public static bool MoveEntryNoLinks(string fromAnchor, string toAnchor, string fromPath, string toPath) {
        List<SafeFileHandle> pinned = new List<SafeFileHandle>(32);
        try {
            if (!PinAncestorsFromAnchor(fromAnchor, fromPath, false, pinned)) {
                throw new FileNotFoundException("Source ancestor missing: " + fromPath, fromPath);
            }
            EnsurePinnedParentDir(toAnchor, toPath, pinned);
            SafeFileHandle dstProbe = CreateFileW(
                toPath, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, IntPtr.Zero,
                OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, IntPtr.Zero);
            if (!dstProbe.IsInvalid) {
                BY_HANDLE_FILE_INFORMATION dInfo;
                bool gotDst = GetFileInformationByHandle(dstProbe, out dInfo);
                dstProbe.Dispose();
                if (gotDst && (dInfo.FileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
                    throw new IOException("拒绝写入链接：" + toPath);
                }
                return false;
            } else {
                int de = Marshal.GetLastWin32Error();
                dstProbe.Dispose();
                if (de != ERROR_FILE_NOT_FOUND && de != ERROR_PATH_NOT_FOUND) {
                    throw new Win32Exception(de, "Cannot inspect destination: " + toPath);
                }
            }
            SafeFileHandle srcProbe = CreateFileW(
                fromPath, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, IntPtr.Zero,
                OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, IntPtr.Zero);
            if (srcProbe.IsInvalid) {
                int se = Marshal.GetLastWin32Error();
                srcProbe.Dispose();
                throw new Win32Exception(se, "Cannot inspect source: " + fromPath);
            }
            BY_HANDLE_FILE_INFORMATION sInfo;
            bool gotSrc = GetFileInformationByHandle(srcProbe, out sInfo);
            srcProbe.Dispose();
            if (!gotSrc) {
                throw new IOException("Cannot inspect source: " + fromPath);
            }
            if ((sInfo.FileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
                Directory.Move(fromPath, toPath);
            } else {
                File.Move(fromPath, toPath);
            }
            return true;
        } finally {
            DisposeAll(pinned);
        }
    }

    public static void CopyRootLinkNoLinks(string fromAnchor, string toAnchor, string fromPath, string toPath, Action<string, string> copyLink) {
        List<SafeFileHandle> pinned = new List<SafeFileHandle>(32);
        try {
            if (!PinAncestorsFromAnchor(fromAnchor, fromPath, false, pinned)) {
                throw new FileNotFoundException("Source ancestor missing: " + fromPath, fromPath);
            }
            EnsurePinnedParentDir(toAnchor, toPath, pinned);
            SafeFileHandle srcProbe = CreateFileW(
                fromPath, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, IntPtr.Zero,
                OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, IntPtr.Zero);
            if (srcProbe.IsInvalid) {
                int se = Marshal.GetLastWin32Error();
                srcProbe.Dispose();
                throw new Win32Exception(se, "Cannot inspect source link: " + fromPath);
            }
            BY_HANDLE_FILE_INFORMATION sInfo;
            bool gotSrc = GetFileInformationByHandle(srcProbe, out sInfo);
            srcProbe.Dispose();
            if (!gotSrc || (sInfo.FileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) == 0) {
                throw new IOException("源链接类型已变化：" + fromPath);
            }
            SafeFileHandle dstProbe = CreateFileW(
                toPath, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, IntPtr.Zero,
                OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, IntPtr.Zero);
            if (!dstProbe.IsInvalid) {
                BY_HANDLE_FILE_INFORMATION dInfo;
                bool gotDst = GetFileInformationByHandle(dstProbe, out dInfo);
                dstProbe.Dispose();
                if (gotDst && (dInfo.FileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
                    throw new IOException("拒绝写入链接：" + toPath);
                }
                throw new IOException("链接目标已存在：" + toPath);
            } else {
                int de = Marshal.GetLastWin32Error();
                dstProbe.Dispose();
                if (de != ERROR_FILE_NOT_FOUND && de != ERROR_PATH_NOT_FOUND) {
                    throw new Win32Exception(de, "Cannot inspect destination link: " + toPath);
                }
            }
            if (copyLink == null) {
                throw new InvalidOperationException("Missing link copy callback for: " + fromPath);
            }
            copyLink(fromPath, toPath);
        } finally {
            DisposeAll(pinned);
        }
    }

    public static byte[] ReadFileBytesNoFollow(string anchorDir, string filePath) {
        List<SafeFileHandle> pinned = new List<SafeFileHandle>(16);
        try {
            if (!PinAncestorsFromAnchor(anchorDir, filePath, false, pinned)) {
                throw new FileNotFoundException("Ancestor missing: " + filePath, filePath);
            }
            bool missing;
            SafeFileHandle fh = OpenRegularFileForRead(filePath, out missing);
            if (missing) {
                throw new FileNotFoundException("File missing: " + filePath, filePath);
            }
            using (FileStream fs = new FileStream(fh, FileAccess.Read, 65536)) {
                using (MemoryStream ms = new MemoryStream()) {
                    fs.CopyTo(ms, 65536);
                    return ms.ToArray();
                }
            }
        } finally {
            DisposeAll(pinned);
        }
    }

    public static bool VerifySingleFileHash(string anchorDir, string filePath, string expectedHex) {
        List<SafeFileHandle> pinned = new List<SafeFileHandle>(16);
        try {
            if (!PinAncestorsFromAnchor(anchorDir, filePath, false, pinned)) {
                return false;
            }
            using (SHA256 sha = SHA256.Create()) {
                string actual = ComputeFileSha256NoFollow(filePath, sha);
                return string.Equals(actual, expectedHex, StringComparison.OrdinalIgnoreCase);
            }
        } catch (IOException) {
            return false;
        } catch (UnauthorizedAccessException) {
            return false;
        } catch (Win32Exception) {
            return false;
        } finally {
            DisposeAll(pinned);
        }
    }

    private static string ToHexLower(byte[] bytes) {
        char[] c = new char[bytes.Length * 2];
        for (int i = 0; i < bytes.Length; i++) {
            int b = bytes[i];
            c[i * 2] = HexChars[b >> 4];
            c[i * 2 + 1] = HexChars[b & 0x0F];
        }
        return new string(c);
    }

    private static string ComputeFileSha256NoFollow(string path, SHA256 sha) {
        bool missing;
        SafeFileHandle handle = OpenRegularFileForRead(path, out missing);
        if (missing) {
            throw new FileNotFoundException("File missing: " + path, path);
        }
        using (FileStream fs = new FileStream(handle, FileAccess.Read, 65536)) {
            return ToHexLower(sha.ComputeHash(fs));
        }
    }

    private static string GetRelativePosix(string baseTrimmed, string basePrefix, string fullPath) {
        if (fullPath.StartsWith(basePrefix, StringComparison.OrdinalIgnoreCase)) {
            return fullPath.Substring(baseTrimmed.Length + 1).Replace('\\', '/');
        }
        return Path.GetFileName(fullPath);
    }

    public static DshKitTreeEntry[] ScanAndHash(string rootDir) {
        string baseTrimmed = TrimTrailingSeparators(rootDir);
        string basePrefix = baseTrimmed + Path.DirectorySeparatorChar;
        List<DshKitTreeEntry> entries = new List<DshKitTreeEntry>(1024);
        List<SafeFileHandle> pinnedDirs = new List<SafeFileHandle>(256);
        try {
            uint rootAttrs;
            bool rootMissing;
            SafeFileHandle rootHandle = OpenPinnedDirectory(baseTrimmed, false, out rootAttrs, out rootMissing);
            if (rootMissing) throw new DirectoryNotFoundException("Directory not found: " + baseTrimmed);
            if ((rootAttrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
                rootHandle.Dispose();
                throw new IOException("拒绝扫描链接目录：" + baseTrimmed);
            }
            if ((rootAttrs & FILE_ATTRIBUTE_DIRECTORY) == 0) {
                rootHandle.Dispose();
                throw new IOException("Expected directory: " + baseTrimmed);
            }
            pinnedDirs.Add(rootHandle);
            Stack<string> stack = new Stack<string>();
            stack.Push(baseTrimmed);
            while (stack.Count > 0) {
                string dir = stack.Pop();
                DirectoryInfo di = new DirectoryInfo(dir);
                FileSystemInfo[] items = di.GetFileSystemInfos();
                for (int i = 0; i < items.Length; i++) {
                    FileSystemInfo item = items[i];
                    FileAttributes attrs = item.Attributes;
                    bool isLink = (attrs & FileAttributes.ReparsePoint) != 0;
                    bool isDir = (attrs & FileAttributes.Directory) != 0;
                    if (isDir && !isLink) {
                        uint childAttrs;
                        bool childMissing;
                        SafeFileHandle childHandle = OpenPinnedDirectory(item.FullName, false, out childAttrs, out childMissing);
                        if (childMissing) continue;
                        if ((childAttrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
                            childHandle.Dispose();
                            isLink = true;
                        } else if ((childAttrs & FILE_ATTRIBUTE_DIRECTORY) == 0) {
                            childHandle.Dispose();
                            isDir = false;
                        } else {
                            pinnedDirs.Add(childHandle);
                            stack.Push(item.FullName);
                        }
                    }
                    DshKitTreeEntry entry = new DshKitTreeEntry();
                    entry.RelPath = GetRelativePosix(baseTrimmed, basePrefix, item.FullName);
                    entry.FullPath = item.FullName;
                    entry.IsLink = isLink;
                    entry.Type = isLink ? null : (isDir ? "dir" : "file");
                    entry.Sha256 = null;
                    entries.Add(entry);
                }
            }
            ParallelOptions opts = new ParallelOptions();
            opts.MaxDegreeOfParallelism = GetDop();
            try {
                Parallel.For(0, entries.Count, opts,
                    delegate { return SHA256.Create(); },
                    delegate (int i, ParallelLoopState state, SHA256 sha) {
                        DshKitTreeEntry e = entries[i];
                        if (!e.IsLink && e.Type == "file") {
                            e.Sha256 = ComputeFileSha256NoFollow(e.FullPath, sha);
                        }
                        return sha;
                    },
                    delegate (SHA256 sha) { sha.Dispose(); }
                );
            } catch (AggregateException ae) {
                if (ae.InnerExceptions.Count > 0) throw ae.InnerExceptions[0];
                throw;
            }
            return entries.ToArray();
        } finally {
            DisposeAll(pinnedDirs);
        }
    }

    public static string JsonArrayToNdjson(string json) {
        if (string.IsNullOrEmpty(json)) return null;
        int start = 0;
        int end = json.Length - 1;
        while (start <= end && char.IsWhiteSpace(json[start])) start++;
        while (end >= start && char.IsWhiteSpace(json[end])) end--;
        if (end - start < 1 || json[start] != '[' || json[end] != ']') return null;
        if (start + 1 == end) return "";
        StringBuilder sb = new StringBuilder(end - start);
        bool inString = false;
        bool escape = false;
        int depth = 0;
        for (int i = start + 1; i < end; i++) {
            char c = json[i];
            if (inString) {
                sb.Append(c);
                if (escape) {
                    escape = false;
                } else if (c == '\\') {
                    escape = true;
                } else if (c == '"') {
                    inString = false;
                }
            } else {
                if (c == '"') {
                    inString = true;
                    sb.Append(c);
                } else if (c == '{' || c == '[') {
                    depth++;
                    sb.Append(c);
                } else if (c == '}' || c == ']') {
                    depth--;
                    if (depth < 0) return null;
                    sb.Append(c);
                } else if (c == ',' && depth == 0) {
                    sb.Append('\n');
                } else if (depth == 0 && (c == ' ' || c == '\t' || c == '\r' || c == '\n')) {
                    // skip inter-element whitespace
                } else {
                    sb.Append(c);
                }
            }
        }
        if (inString || depth != 0) return null;
        return sb.ToString();
    }

    private static SafeFileHandle CreateOrOpenPinnedDestDir(string dstDir) {
        uint attrs;
        bool missing;
        SafeFileHandle handle = OpenPinnedDirectory(dstDir, false, out attrs, out missing);
        if (missing) {
            Directory.CreateDirectory(dstDir);
            handle = OpenPinnedDirectory(dstDir, false, out attrs, out missing);
            if (missing) throw new IOException("Destination directory vanished: " + dstDir);
        }
        if ((attrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
            handle.Dispose();
            throw new IOException("拒绝写入链接：" + dstDir);
        }
        if ((attrs & FILE_ATTRIBUTE_DIRECTORY) == 0) {
            handle.Dispose();
            throw new IOException("Destination is not a directory: " + dstDir);
        }
        return handle;
    }

    public static void CopyDirectoryNoLinks(string fromAnchor, string toAnchor, string fromDir, string toDir, Action<string, string> copyLink) {
        List<SafeFileHandle> pinnedDirs = new List<SafeFileHandle>(512);
        List<string[]> files = new List<string[]>(1024);
        List<string[]> links = new List<string[]>();
        try {
            if (!PinAncestorsFromAnchor(fromAnchor, fromDir, false, pinnedDirs)) {
                throw new DirectoryNotFoundException("Source ancestor not found: " + fromDir);
            }
            EnsurePinnedParentDir(toAnchor, toDir, pinnedDirs);
            uint srcRootAttrs;
            bool srcMissing;
            SafeFileHandle srcRoot = OpenPinnedDirectory(fromDir, false, out srcRootAttrs, out srcMissing);
            if (srcMissing) throw new DirectoryNotFoundException("Source directory not found: " + fromDir);
            if ((srcRootAttrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
                srcRoot.Dispose();
                throw new IOException("拒绝读取链接目录：" + fromDir);
            }
            if ((srcRootAttrs & FILE_ATTRIBUTE_DIRECTORY) == 0) {
                srcRoot.Dispose();
                throw new IOException("Source is not a directory: " + fromDir);
            }
            pinnedDirs.Add(srcRoot);
            pinnedDirs.Add(CreateOrOpenPinnedDestDir(toDir));

            Stack<string[]> stack = new Stack<string[]>();
            stack.Push(new string[] { fromDir, toDir });
            while (stack.Count > 0) {
                string[] pair = stack.Pop();
                string srcDir = pair[0];
                string dstDir = pair[1];
                DirectoryInfo di = new DirectoryInfo(srcDir);
                FileSystemInfo[] items = di.GetFileSystemInfos();
                for (int i = 0; i < items.Length; i++) {
                    FileSystemInfo item = items[i];
                    string dstPath = Path.Combine(dstDir, item.Name);
                    FileAttributes srcAttrs = item.Attributes;
                    bool isSrcLink = (srcAttrs & FileAttributes.ReparsePoint) != 0;
                    bool isSrcDir = (srcAttrs & FileAttributes.Directory) != 0;
                    if (isSrcLink) {
                        uint dstAttrs;
                        bool dstMissing;
                        SafeFileHandle existing = CreateFileW(
                            dstPath, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, IntPtr.Zero,
                            OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, IntPtr.Zero);
                        dstMissing = existing.IsInvalid;
                        if (!dstMissing) {
                            BY_HANDLE_FILE_INFORMATION dInfo;
                            bool gotInfo = GetFileInformationByHandle(existing, out dInfo);
                            dstAttrs = gotInfo ? dInfo.FileAttributes : 0;
                            existing.Dispose();
                            if (gotInfo && (dstAttrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
                                throw new IOException("拒绝写入链接：" + dstPath);
                            }
                        } else {
                            int e = Marshal.GetLastWin32Error();
                            existing.Dispose();
                            if (e != ERROR_FILE_NOT_FOUND && e != ERROR_PATH_NOT_FOUND) {
                                throw new Win32Exception(e, "Cannot inspect destination: " + dstPath);
                            }
                        }
                        links.Add(new string[] { item.FullName, dstPath });
                    } else if (isSrcDir) {
                        uint childSrcAttrs;
                        bool childSrcMissing;
                        SafeFileHandle childSrcHandle = OpenPinnedDirectory(item.FullName, false, out childSrcAttrs, out childSrcMissing);
                        if (childSrcMissing) continue;
                        if ((childSrcAttrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
                            childSrcHandle.Dispose();
                            links.Add(new string[] { item.FullName, dstPath });
                            continue;
                        }
                        if ((childSrcAttrs & FILE_ATTRIBUTE_DIRECTORY) == 0) {
                            childSrcHandle.Dispose();
                            files.Add(new string[] { item.FullName, dstPath });
                            continue;
                        }
                        pinnedDirs.Add(childSrcHandle);
                        pinnedDirs.Add(CreateOrOpenPinnedDestDir(dstPath));
                        stack.Push(new string[] { item.FullName, dstPath });
                    } else {
                        // Validate destination is not currently a reparse point before any copy starts.
                        SafeFileHandle probe = CreateFileW(
                            dstPath, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, IntPtr.Zero,
                            OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, IntPtr.Zero);
                        if (!probe.IsInvalid) {
                            BY_HANDLE_FILE_INFORMATION dInfo;
                            bool gotInfo = GetFileInformationByHandle(probe, out dInfo);
                            probe.Dispose();
                            if (gotInfo && (dInfo.FileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
                                throw new IOException("拒绝写入链接：" + dstPath);
                            }
                        } else {
                            int e = Marshal.GetLastWin32Error();
                            probe.Dispose();
                            if (e != ERROR_FILE_NOT_FOUND && e != ERROR_PATH_NOT_FOUND) {
                                throw new Win32Exception(e, "Cannot inspect destination: " + dstPath);
                            }
                        }
                        files.Add(new string[] { item.FullName, dstPath });
                    }
                }
            }
            ParallelOptions opts = new ParallelOptions();
            opts.MaxDegreeOfParallelism = 8;
            try {
                Parallel.ForEach(files, opts, delegate (string[] pair) {
                    string src = pair[0];
                    string dst = pair[1];
                    bool srcMissingInner;
                    SafeFileHandle srcHandle = OpenRegularFileForRead(src, out srcMissingInner);
                    if (srcMissingInner) throw new FileNotFoundException("Source file missing: " + src, src);
                    using (FileStream srcFs = new FileStream(srcHandle, FileAccess.Read, 65536)) {
                        SafeFileHandle dstHandle = OpenRegularFileForWrite(dst);
                        using (FileStream dstFs = new FileStream(dstHandle, FileAccess.Write, 65536)) {
                            dstFs.SetLength(0);
                            srcFs.CopyTo(dstFs, 65536);
                        }
                    }
                });
            } catch (AggregateException ae) {
                if (ae.InnerExceptions.Count > 0) throw ae.InnerExceptions[0];
                throw;
            }
            for (int i = 0; i < links.Count; i++) {
                string srcLink = links[i][0];
                string dstLink = links[i][1];
                // Re-verify source is still a reparse point and destination is absent while directory handles remain pinned.
                SafeFileHandle srcProbe = CreateFileW(
                    srcLink, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, IntPtr.Zero,
                    OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, IntPtr.Zero);
                if (srcProbe.IsInvalid) {
                    int se = Marshal.GetLastWin32Error();
                    srcProbe.Dispose();
                    throw new Win32Exception(se, "Cannot inspect source link: " + srcLink);
                }
                BY_HANDLE_FILE_INFORMATION sInfo;
                bool gotSrc = GetFileInformationByHandle(srcProbe, out sInfo);
                srcProbe.Dispose();
                if (!gotSrc || (sInfo.FileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) == 0) {
                    throw new IOException("源链接类型已变化：" + srcLink);
                }
                SafeFileHandle dstProbe = CreateFileW(
                    dstLink, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, IntPtr.Zero,
                    OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, IntPtr.Zero);
                if (!dstProbe.IsInvalid) {
                    BY_HANDLE_FILE_INFORMATION dInfo;
                    bool gotDst = GetFileInformationByHandle(dstProbe, out dInfo);
                    dstProbe.Dispose();
                    if (gotDst && (dInfo.FileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
                        throw new IOException("拒绝写入链接：" + dstLink);
                    }
                    throw new IOException("链接目标已存在：" + dstLink);
                } else {
                    int de = Marshal.GetLastWin32Error();
                    dstProbe.Dispose();
                    if (de != ERROR_FILE_NOT_FOUND && de != ERROR_PATH_NOT_FOUND) {
                        throw new Win32Exception(de, "Cannot inspect destination link: " + dstLink);
                    }
                }
                if (copyLink == null) {
                    throw new InvalidOperationException("Missing link copy callback for: " + srcLink);
                }
                copyLink(srcLink, dstLink);
            }
        } finally {
            DisposeAll(pinnedDirs);
        }
    }

    private static void DeleteLeafNoFollow(string path, bool mustBeLink) {
        SafeFileHandle handle = CreateFileW(
            path, FILE_READ_ATTRIBUTES | FILE_WRITE_ATTRIBUTES | DELETE_ACCESS,
            FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, IntPtr.Zero,
            OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, IntPtr.Zero);
        if (handle.IsInvalid) {
            int err = Marshal.GetLastWin32Error();
            handle.Dispose();
            if (err == ERROR_FILE_NOT_FOUND || err == ERROR_PATH_NOT_FOUND) return;
            throw new Win32Exception(err, "Cannot open path for deletion: " + path);
        }
        try {
            BY_HANDLE_FILE_INFORMATION info;
            if (!GetFileInformationByHandle(handle, out info)) {
                throw new Win32Exception(Marshal.GetLastWin32Error(), "Cannot inspect path for deletion: " + path);
            }
            bool isDir = (info.FileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
            bool isLink = (info.FileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0;
            if (mustBeLink && !isLink) {
                throw new IOException("Expected link before deletion: " + path);
            }
            if (isDir && !isLink) {
                throw new IOException("Unexpected directory replaced leaf during deletion: " + path);
            }
            if (!isLink && (info.FileAttributes & FILE_ATTRIBUTE_READONLY) != 0) {
                ClearReadOnlyByHandle(handle, info.FileAttributes, path);
            }
            DeleteByHandle(handle, path);
        } finally {
            handle.Dispose();
        }
    }

    public static void RemoveTreeNoFollow(string anchorDir, string path) {
        List<SafeFileHandle> ancestorHandles = new List<SafeFileHandle>(16);
        try {
            if (!PinAncestorsFromAnchor(anchorDir, path, false, ancestorHandles)) {
                return;
            }
            uint rootAttrs;
            bool rootMissing;
            SafeFileHandle rootHandle = OpenPinnedDirectory(path, true, out rootAttrs, out rootMissing);
            if (rootMissing) return;
            bool isRootDir = (rootAttrs & FILE_ATTRIBUTE_DIRECTORY) != 0;
            bool isRootLink = (rootAttrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0;
            if (!isRootDir || isRootLink) {
                try {
                    if (!isRootLink && (rootAttrs & FILE_ATTRIBUTE_READONLY) != 0) {
                        ClearReadOnlyByHandle(rootHandle, rootAttrs, path);
                    }
                    DeleteByHandle(rootHandle, path);
                } finally {
                    rootHandle.Dispose();
                }
                return;
            }
            List<string> files = new List<string>(1024);
            List<string> linkDirs = new List<string>();
            List<string> realDirPaths = new List<string>(256);
            List<SafeFileHandle> realDirHandles = new List<SafeFileHandle>(256);
            List<uint> realDirAttrs = new List<uint>(256);
            try {
                realDirPaths.Add(path);
                realDirHandles.Add(rootHandle);
                realDirAttrs.Add(rootAttrs);
                Stack<string> stack = new Stack<string>();
                stack.Push(path);
                while (stack.Count > 0) {
                    string dir = stack.Pop();
                    DirectoryInfo di = new DirectoryInfo(dir);
                    FileSystemInfo[] items = di.GetFileSystemInfos();
                    for (int i = 0; i < items.Length; i++) {
                        FileSystemInfo item = items[i];
                        FileAttributes attrs = item.Attributes;
                        bool isDir = (attrs & FileAttributes.Directory) != 0;
                        bool isLink = (attrs & FileAttributes.ReparsePoint) != 0;
                        if (isDir && isLink) {
                            linkDirs.Add(item.FullName);
                        } else if (isDir) {
                            uint childAttrs;
                            bool childMissing;
                            SafeFileHandle childHandle = OpenPinnedDirectory(item.FullName, true, out childAttrs, out childMissing);
                            if (childMissing) continue;
                            if ((childAttrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
                                childHandle.Dispose();
                                linkDirs.Add(item.FullName);
                            } else if ((childAttrs & FILE_ATTRIBUTE_DIRECTORY) == 0) {
                                childHandle.Dispose();
                                files.Add(item.FullName);
                            } else {
                                realDirPaths.Add(item.FullName);
                                realDirHandles.Add(childHandle);
                                realDirAttrs.Add(childAttrs);
                                stack.Push(item.FullName);
                            }
                        } else {
                            files.Add(item.FullName);
                        }
                    }
                }
                ParallelOptions opts = new ParallelOptions();
                opts.MaxDegreeOfParallelism = 8;
                try {
                    Parallel.ForEach(files, opts, delegate (string f) {
                        DeleteLeafNoFollow(f, false);
                    });
                } catch (AggregateException ae) {
                    if (ae.InnerExceptions.Count > 0) throw ae.InnerExceptions[0];
                    throw;
                }
                for (int i = 0; i < linkDirs.Count; i++) {
                    DeleteLeafNoFollow(linkDirs[i], true);
                }
                for (int i = realDirHandles.Count - 1; i >= 0; i--) {
                    SafeFileHandle h = realDirHandles[i];
                    realDirHandles[i] = null;
                    try {
                        if ((realDirAttrs[i] & FILE_ATTRIBUTE_READONLY) != 0) {
                            ClearReadOnlyByHandle(h, realDirAttrs[i], realDirPaths[i]);
                        }
                        DeleteByHandle(h, realDirPaths[i]);
                    } finally {
                        if (h != null && !h.IsClosed) h.Dispose();
                    }
                }
            } finally {
                DisposeAll(realDirHandles);
            }
        } finally {
            DisposeAll(ancestorHandles);
        }
    }

    public static string VerifyFileHashes(string anchorDir, string rootDir, string[] paths, string[] expectedHex, string[] labels) {
        if (paths.Length != expectedHex.Length || paths.Length != labels.Length) {
            throw new ArgumentException("VerifyFileHashes array length mismatch.");
        }
        string rootTrimmed = TrimTrailingSeparators(Path.GetFullPath(rootDir));
        string rootPrefix = rootTrimmed + Path.DirectorySeparatorChar;
        Dictionary<string, SafeFileHandle> pinned = new Dictionary<string, SafeFileHandle>(StringComparer.OrdinalIgnoreCase);
        HashSet<string> badDirs = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        List<SafeFileHandle> handleList = new List<SafeFileHandle>(64);
        try {
            try {
                if (!string.IsNullOrEmpty(anchorDir) &&
                    !string.Equals(TrimTrailingSeparators(Path.GetFullPath(anchorDir)), rootTrimmed, StringComparison.OrdinalIgnoreCase) &&
                    !PinAncestorsFromAnchor(anchorDir, rootTrimmed, false, handleList)) {
                    return labels.Length > 0 ? labels[0] : rootTrimmed;
                }
            } catch (IOException) {
                return labels.Length > 0 ? labels[0] : rootTrimmed;
            } catch (Win32Exception) {
                return labels.Length > 0 ? labels[0] : rootTrimmed;
            }
            uint rootAttrs;
            bool rootMissing;
            SafeFileHandle rootHandle = OpenPinnedDirectory(rootTrimmed, false, out rootAttrs, out rootMissing);
            if (rootMissing || (rootAttrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0 || (rootAttrs & FILE_ATTRIBUTE_DIRECTORY) == 0) {
                if (rootHandle != null) rootHandle.Dispose();
                return labels.Length > 0 ? labels[0] : rootTrimmed;
            }
            pinned[rootTrimmed] = rootHandle;
            handleList.Add(rootHandle);

            bool[] pathBlocked = new bool[paths.Length];
            for (int i = 0; i < paths.Length; i++) {
                string full = Path.GetFullPath(paths[i]);
                if (!full.StartsWith(rootPrefix, StringComparison.OrdinalIgnoreCase)) {
                    pathBlocked[i] = true;
                    continue;
                }
                string parent = Path.GetDirectoryName(full);
                if (string.IsNullOrEmpty(parent)) {
                    pathBlocked[i] = true;
                    continue;
                }
                string relDir = parent.Length <= rootTrimmed.Length ? "" : parent.Substring(rootTrimmed.Length + 1);
                if (relDir.Length == 0) continue;
                string[] parts = relDir.Split(new char[] { '\\', '/' }, StringSplitOptions.RemoveEmptyEntries);
                string cur = rootTrimmed;
                for (int j = 0; j < parts.Length; j++) {
                    cur = cur + Path.DirectorySeparatorChar + parts[j];
                    if (badDirs.Contains(cur)) {
                        pathBlocked[i] = true;
                        break;
                    }
                    if (!pinned.ContainsKey(cur)) {
                        uint dAttrs;
                        bool dMissing;
                        try {
                            SafeFileHandle dh = OpenPinnedDirectory(cur, false, out dAttrs, out dMissing);
                            if (dMissing || (dAttrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0 || (dAttrs & FILE_ATTRIBUTE_DIRECTORY) == 0) {
                                if (dh != null) dh.Dispose();
                                badDirs.Add(cur);
                                pathBlocked[i] = true;
                                break;
                            }
                            pinned[cur] = dh;
                            handleList.Add(dh);
                        } catch (IOException) {
                            badDirs.Add(cur);
                            pathBlocked[i] = true;
                            break;
                        } catch (Win32Exception) {
                            badDirs.Add(cur);
                            pathBlocked[i] = true;
                            break;
                        }
                    }
                }
            }

            int firstFail = int.MaxValue;
            object failLock = new object();
            ParallelOptions opts = new ParallelOptions();
            opts.MaxDegreeOfParallelism = GetDop();
            Parallel.For(0, paths.Length, opts,
                delegate { return SHA256.Create(); },
                delegate (int i, ParallelLoopState state, SHA256 sha) {
                    if (i >= Volatile.Read(ref firstFail)) return sha;
                    bool ok = false;
                    if (!pathBlocked[i]) {
                        try {
                            string actual = ComputeFileSha256NoFollow(paths[i], sha);
                            ok = string.Equals(actual, expectedHex[i], StringComparison.OrdinalIgnoreCase);
                        } catch (IOException) {
                            ok = false;
                        } catch (UnauthorizedAccessException) {
                            ok = false;
                        } catch (Win32Exception) {
                            ok = false;
                        }
                    }
                    if (!ok) {
                        lock (failLock) {
                            if (i < firstFail) firstFail = i;
                        }
                    }
                    return sha;
                },
                delegate (SHA256 sha) { sha.Dispose(); }
            );
            return firstFail == int.MaxValue ? null : labels[firstFail];
        } finally {
            DisposeAll(handleList);
        }
    }

    public static void CheckTreePathBudget(string prefix, string targetRel, string dirPath) {
        string baseTrimmed = TrimTrailingSeparators(dirPath);
        List<SafeFileHandle> pinnedDirs = new List<SafeFileHandle>(256);
        try {
            uint rootAttrs;
            bool rootMissing;
            SafeFileHandle rootHandle = OpenPinnedDirectory(baseTrimmed, false, out rootAttrs, out rootMissing);
            if (rootMissing) return;
            if ((rootAttrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0 || (rootAttrs & FILE_ATTRIBUTE_DIRECTORY) == 0) {
                rootHandle.Dispose();
                return;
            }
            pinnedDirs.Add(rootHandle);
            Stack<string> stack = new Stack<string>();
            stack.Push(baseTrimmed);
            while (stack.Count > 0) {
                string dir = stack.Pop();
                DirectoryInfo di = new DirectoryInfo(dir);
                FileSystemInfo[] items = di.GetFileSystemInfos();
                for (int i = 0; i < items.Length; i++) {
                    FileSystemInfo item = items[i];
                    FileAttributes attrs = item.Attributes;
                    bool isDir = (attrs & FileAttributes.Directory) != 0;
                    bool isLink = (attrs & FileAttributes.ReparsePoint) != 0;
                    string relative = targetRel + "/" + item.FullName.Substring(baseTrimmed.Length + 1);
                    int limit = isDir ? 247 : 259;
                    int length = prefix.Length + relative.Length;
                    if (length > limit) {
                        throw new IOException("Windows MAX_PATH: " + length + " > " + limit + " (" + prefix + relative + ")。请缩短 DSH 数据目录或文件路径。");
                    }
                    if (isDir && !isLink) {
                        uint childAttrs;
                        bool childMissing;
                        SafeFileHandle childHandle = OpenPinnedDirectory(item.FullName, false, out childAttrs, out childMissing);
                        if (childMissing) continue;
                        if ((childAttrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0 || (childAttrs & FILE_ATTRIBUTE_DIRECTORY) == 0) {
                            childHandle.Dispose();
                            continue;
                        }
                        pinnedDirs.Add(childHandle);
                        stack.Push(item.FullName);
                    }
                }
            }
        } finally {
            DisposeAll(pinnedDirs);
        }
    }
}
'@
}

function Read-Json([string]$Path) { Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json }
function Write-Json([string]$Path,$Value) { $text = $Value | ConvertTo-Json -Depth 40; [IO.File]::WriteAllText($Path,$text,(New-Object Text.UTF8Encoding($false))) }
function Read-JsonMap([string]$Path) {
    ConvertFrom-KitJsonMap ([IO.File]::ReadAllText($Path))
}
function ConvertFrom-KitJsonMap([string]$Raw) {
    if ($PSVersionTable.PSEdition -eq 'Desktop') {
        Add-Type -AssemblyName System.Web.Extensions
        $s = New-Object Web.Script.Serialization.JavaScriptSerializer
        $s.MaxJsonLength = [int]::MaxValue
        $s.RecursionLimit = 500
        return ,$s.DeserializeObject($raw)
    }
    return (ConvertFrom-Json -InputObject $Raw -AsHashtable)
}
function Full-Path([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path) -or -not [IO.Path]::IsPathRooted($Path)) { throw '请使用绝对路径。' }
    [IO.Path]::GetFullPath($Path).TrimEnd('\','/')
}
function Test-Member($Object,[string]$Name) { $null -ne $Object -and $null -ne $Object.PSObject.Properties[$Name] }
function Set-Member($Object,[string]$Name,$Value) { $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force }
function Join-Rel([string]$Base,[string]$Rel) {
    $p = $Base
    foreach ($seg in ($Rel -split '[\\/]+' | Where-Object { $_ })) { $p = Join-Path $p $seg }
    $p
}
function Get-ProfileRel([string]$HomeDir) { Join-Path (Join-Path $HomeDir 'profiles') 'desktop' }
function Get-KitPlatform {
    if ($script:KitIsWindows -and [Environment]::Is64BitOperatingSystem) { return 'win32-x64' }
    if ($script:KitIsMacOS -and [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -eq [Runtime.InteropServices.Architecture]::Arm64) { return 'darwin-arm64' }
    throw '仅支持 Windows x64 与 macOS arm64。'
}
function Get-CanonicalKitHome([string]$Path) {
    $full = Full-Path $Path
    if (Test-Path -LiteralPath $full) {
        $item = Get-Item -LiteralPath $full -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "DSH 数据目录不能是链接：$full" }
    }
    if ($script:KitIsMacOS) { return (& /usr/bin/python3 -c 'import os,sys;print(os.path.realpath(sys.argv[1]))' $full).Trim() }
    return $full
}
function Assert-KitHomeSafe([string]$HomeDir) {
    $full = Get-CanonicalKitHome $HomeDir
    $root = [IO.Path]::GetPathRoot($full).TrimEnd('\','/')
    $base = $root.TrimEnd('\','/')
    if (-not $full -or $full -eq $base) { throw '拒绝根目录作为 DSH 数据目录。' }
    foreach ($protected in @($HOME,$env:USERPROFILE,$env:SystemRoot,$env:ProgramFiles,${env:ProgramFiles(x86)},$env:ProgramData)) {
        if (!$protected -or ![IO.Path]::IsPathRooted($protected)) { continue }
        $candidate = Full-Path $protected
        if ($full -eq $candidate -or ($script:KitIsMacOS -and $full -eq (Get-CanonicalKitHome $protected))) {
            throw '拒绝用户主目录或系统目录作为 DSH 数据目录。'
        }
    }
    foreach ($rel in @('env-kit-backups','.env-kit.json','profiles','skills','companions',
        'profiles/desktop/package.json','profiles/desktop/node_modules','profiles/desktop/pinned-packages',
        'profiles/desktop/cordis.patch.yml','profiles/desktop/pnpm-lock.yaml') + $script:KitTargets) {
        if (Test-IsLink (Join-Path $full $rel)) { throw "禁止通过链接写入受管路径：$rel" }
    }
    $nm=Join-Path $full 'profiles/desktop/node_modules'
    if (Test-Path -LiteralPath $nm -PathType Container) {
        foreach ($scope in Get-ChildItem -LiteralPath $nm -Force -Filter '@*') {
            if (Test-IsLink $scope.FullName) { throw "依赖作用域不能为链接：$($scope.Name)" }
        }
    }
    $script:KitHomeAnchor = $full
    return $full
}
function Get-KitAnchorForPath([string]$Path) {
    if (-not $script:KitHomeAnchor) { return $null }
    try {
        $full = Full-Path $Path
        if ($full.Equals($script:KitHomeAnchor, [StringComparison]::OrdinalIgnoreCase) -or
            $full.StartsWith($script:KitHomeAnchor + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
            return $script:KitHomeAnchor
        }
    } catch {}
    return $null
}
function Resolve-DshExe([string]$DshExe) {
    if ($DshExe) { $p = Full-Path $DshExe; if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { throw "找不到 DSH 程序：$p" }; return $p }
    $leaf = if ($script:KitIsMacOS) { 'DeepSeek Harness' } else { 'DeepSeek Harness.exe' }
    $candidates = New-Object Collections.Generic.List[string]
    if ($script:KitIsMacOS) {
        $candidates.Add((Join-Path '/Applications' (Join-Path 'DeepSeek Harness.app' (Join-Path 'Contents' (Join-Path 'MacOS' 'DeepSeek Harness')))))
        $candidates.Add((Join-Path $HOME (Join-Path 'Applications' (Join-Path 'DeepSeek Harness.app' (Join-Path 'Contents' (Join-Path 'MacOS' 'DeepSeek Harness'))))))
    } else {
        foreach ($key in 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*') {
            foreach ($entry in @(Get-ItemProperty -Path $key -ErrorAction SilentlyContinue)) {
                if (-not (Test-Member $entry 'DisplayName') -or $entry.DisplayName -notlike 'DeepSeek Harness*') { continue }
                if ((Test-Member $entry 'InstallLocation') -and $entry.InstallLocation) { $candidates.Add((Join-Path $entry.InstallLocation.Trim('"') $leaf)) }
            }
        }
        if ($env:LOCALAPPDATA) { $candidates.Add((Join-Path (Join-Path (Join-Path $env:LOCALAPPDATA 'Programs') 'DeepSeek Harness') $leaf)) }
        if ($env:ProgramFiles) { $candidates.Add((Join-Path (Join-Path $env:ProgramFiles 'DeepSeek Harness') $leaf)) }
    }
    foreach ($candidate in $candidates) { if (Test-Path -LiteralPath $candidate -PathType Leaf) { return (Full-Path $candidate) } }
    throw '没有找到已安装的 DeepSeek Harness；如果装在特殊位置，请加 -DshExe <完整路径>。'
}
function Resolve-DshHome([string]$DshHome) {
    if ($DshHome) { return (Get-CanonicalKitHome $DshHome) }
    if ($env:DSH_HOME -and $env:DSH_HOME.Trim()) { return (Get-CanonicalKitHome $env:DSH_HOME.Trim()) }
    $base = if ($script:KitIsWindows) { $env:USERPROFILE } else { $HOME }
    Full-Path (Join-Path $base '.dsh')
}
function Get-HostVersion([string]$DshExe) {
    if ($script:KitIsMacOS) {
        $macos = Split-Path $DshExe -Parent
        $contents = Split-Path $macos -Parent
        $plist = Join-Path $contents 'Info.plist'
        if (-not (Test-Path -LiteralPath $plist -PathType Leaf)) { throw "找不到 DSH 版本文件：$plist" }
        $v = (& /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' $plist 2>$null | Select-Object -First 1)
        if (-not $v) { throw '无法读取 DSH 版本。' }
        return $v.Trim()
    }
    $asar = Join-Path (Join-Path (Split-Path $DshExe -Parent) 'resources') 'app.asar'
    if (-not (Test-Path -LiteralPath $asar -PathType Leaf)) { throw "找不到 $asar" }
    return Get-AsarVersion $asar
}
function Get-AsarVersion([string]$Asar) {
    $reader = New-Object IO.BinaryReader([IO.File]::OpenRead($asar))
    try {
        $null = $reader.ReadUInt32(); $headerSize = $reader.ReadUInt32(); $null = $reader.ReadUInt32(); $jsonSize = $reader.ReadUInt32()
        $json = [Text.Encoding]::UTF8.GetString($reader.ReadBytes($jsonSize))
        $header = ConvertFrom-KitJsonMap $json
        $entry = $header['files']['package.json']
        $null = $reader.BaseStream.Seek((8 + [long]$headerSize + [long]$entry['offset']), [IO.SeekOrigin]::Begin)
        $package = [Text.Encoding]::UTF8.GetString($reader.ReadBytes([int]$entry['size'])) | ConvertFrom-Json
        return $package.version
    } finally { $reader.Dispose() }
}
function Assert-Host([string]$DshExe,$Manifest) {
    $version = Get-HostVersion $DshExe
    if (!$version) { throw '无法读取 DSH 版本。' }
    if ($version -ne $Manifest.hostVersion) {
        Write-Warning "当前 DSH $version 与测试基准 $($Manifest.hostVersion) 不同，将继续检查。"
    }
    return $version
}
function Assert-KitNotRunning([string]$DshHome) {
    $homeNorm = $DshHome.Replace('\','/').TrimEnd('/')
    if ($script:KitIsMacOS) {
        $ps = & /bin/ps -axo pid=,command=
        $matches = @($ps | Where-Object { $_.Trim() -and $_ -notmatch 'ps -axo' -and ($_ -like "*$DshHome/companions/whale-desktop*" -or ($_ -match '/DeepSeek Harness\.app/Contents/MacOS/DeepSeek Harness' -and $_ -notmatch 'Helper' -and $_ -notmatch '--type=')) })
        if ($matches.Count) { throw "请先完全退出 DeepSeek Harness 及鲸鱼桌宠（或使用 -Force 仅在隔离测试中覆盖）。运行进程数：$($matches.Count)" }
    } else {
        $matches = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { $_.ExecutablePath -and ($_.ExecutablePath -eq $DshHome -or $_.CommandLine -like "*$DshHome\companions\whale-desktop*") })
        $dsh = @(Get-Process -Name 'DeepSeek Harness' -ErrorAction SilentlyContinue)
        if ($matches.Count -or $dsh.Count) { throw '请先完全退出 DeepSeek Harness 及鲸鱼桌宠（或仅在隔离测试中使用 -Force）。' }
    }
}
function Assert-Hash([string]$Path,[string]$Expected) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "缺少文件：$Path" }
    if ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() -ne $Expected.ToLowerInvariant()) { throw "文件校验不一致：$Path" }
}
function Get-ComponentPlugins($Manifest,[string[]]$Components,[bool]$LinkedWarm = $false) {
    @($Manifest.plugins | Where-Object {
        $Components -contains $_.component -and !($LinkedWarm -and $_.component -eq 'warm-collab')
    })
}

# A developer link stays outside kit ownership and the frozen dependency set.
function Test-WarmCollabLink($ProfileDir,$Package,$Marker) {
    $name='dsh-warm-collab'
    $dir=Join-Path $ProfileDir "node_modules/$name"
    $wasLinked=(Test-Member $Marker 'linkedWarmCollab') -and $Marker.linkedWarmCollab
    $declared=$Package -and (Test-Member $Package 'dependencies') -and (Test-Member $Package.dependencies $name)
    $spec=if ($declared) { [string]$Package.dependencies.$name } else { '' }
    $link=Test-IsLink $dir
    if (!$link -and !$wasLinked -and $spec -notlike 'link:*') { return $false }
    $pkgFile=Join-Path $dir 'package.json'
    if (!$link -or !$declared -or !$spec -or !(Test-Path -LiteralPath $pkgFile -PathType Leaf) -or
        (Read-Json $pkgFile).name -ne $name -or $Package.dsh.profile.bundles -notcontains $name) {
        throw '暖流本地链接或注册不完整。请先在 DSH 中修复链接，套件不会覆盖它。'
    }
    return $true
}
# Never discover obsolete packages by glob. A catalog match alone does not
# establish ownership: require a matching installation or its snapshot too.
function Get-PinRel($Pin) {
    if ($Pin.source -cnotmatch '^file:\./(pinned-packages/[a-zA-Z0-9_+.-]+\.tgz)$') { throw "Invalid pin: $($Pin.source)" }
    return $Matches[1]
}
function Test-PinBytes($Path,$Pin) {
    if ((Test-IsLink $Path) -or !(Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -eq $Pin.sha256
}
function Test-PinReferenced($ProfileDir,$Package,$Path,$Replacing) {
    foreach ($field in 'dependencies','optionalDependencies','devDependencies','peerDependencies') {
        if (!(Test-Member $Package $field)) { continue }
        foreach ($dep in $Package.$field.PSObject.Properties) {
            if ($field -eq 'dependencies' -and $dep.Name -eq $Replacing) { continue }
            $ref=[string]$dep.Value -replace '^(file:|link:)',''
            if ($ref -notmatch '\.tgz$') { continue }
            $ref=[Uri]::UnescapeDataString($ref).Replace('\','/')
            if (![IO.Path]::IsPathRooted($ref)) { $ref=Join-Path $ProfileDir $ref }
            if ((Full-Path $ref) -eq (Full-Path $Path)) { return $true }
        }
    }
    return $false
}
function Undo-KitPin($ProfileDir,$Package,$Pin,$Original) {
    $rel=Get-PinRel $Pin
    $path=Join-Path $ProfileDir $rel
    if (Test-IsLink (Split-Path $path -Parent)) { throw "Linked pin directory: $rel" }
    if ((Test-IsLink $path) -or ((Test-Path -LiteralPath $path) -and !(Test-PinBytes $path $Pin))) {
        Write-Warning "Preserving changed or linked archive: $rel"
        return
    }
    if ($Original) {
        if ((Test-IsLink $Original) -or !(Test-Path -LiteralPath $Original -PathType Leaf)) { throw "Missing original pin: $rel" }
        Copy-Item -LiteralPath $Original -Destination $path -Force
    } elseif ((Test-Path -LiteralPath $path) -and !(Test-PinReferenced $ProfileDir $Package $path)) {
        Remove-Item -LiteralPath $path -Force
    }
}
function Get-PinHistory($DshHome,$Marker,$Plugin,$Pin) {
    $name=$Plugin.name
    $seen=@{}
    while ($Marker -and (Test-Member $Marker 'payloadSha256')) {
        if ((Test-Member $Marker 'pinCleanup') -and $Marker.pinCleanup -contains $Pin.sha256) { return }
        if ($Marker.payloadSha256 -eq $Pin.payloadSha256) {
            if ($Marker.layout -ne 'official-home' -or ((Test-Member $Marker 'linkedWarmCollab') -and $Marker.linkedWarmCollab -and $name -eq 'dsh-warm-collab')) { return }
            if (!(Test-Member $Marker 'installedPlugins') -or !(Test-Member $Marker 'pluginProvenance')) {
                # v1.x markers have no plugin provenance map. previousPins only
                # names archives shipped by those releases; a byte match plus
                # the caller's reference checks establishes safe cleanup.
                return [pscustomobject]@{state='legacy-kit'}
            }
            if ($Marker.installedPlugins -contains $name -and (Test-Member $Marker.pluginProvenance $name)) {
                return $Marker.pluginProvenance.$name
            }
            return
        }
        # Released 2.0.1 did not record the former pin. Follow only validated
        # transaction parents, never scan unrelated backups or follow a link.
        if (!(Test-Member $Marker 'backup') -or !$Marker.backup -or $seen.ContainsKey($Marker.backup)) { return }
        $backup=$Marker.backup
        $seen[$backup]=$true
        Assert-HomeBackup $DshHome $backup
        $bin=Join-Path $backup 'marker.bin'
        if (!(Test-Path -LiteralPath $bin -PathType Leaf)) { return }
        $saved=Join-Path $backup ('files/profiles/desktop/'+(Get-PinRel $Pin))
        if (!(Test-PinBytes $saved $Pin)) { return }
        $Marker=Read-Json $bin
    }
}
function Get-OldPinActions($DshHome,$Marker,$Manifest,$Package) {
    if (!$Marker -or !(Test-Member $Package 'dependencies')) { return }
    $profileDir=Get-ProfileRel $DshHome
    foreach ($plugin in $Manifest.plugins) {
        if (!(Test-Member $plugin 'previousPins')) { continue }
        $name=$plugin.name
        if ((Test-IsLink (Join-Path $profileDir "node_modules/$name")) -or
            ((Test-Member $Package.dependencies $name) -and $Package.dependencies.$name -like 'link:*')) { continue }
        foreach ($pin in $plugin.previousPins) {
            $rel=Get-PinRel $pin
            if ($pin.source -eq $plugin.source -or !(Test-PinBytes (Join-Path $profileDir $rel) $pin)) { continue }
            $replacing=$null
            if ($Marker.payloadSha256 -eq $pin.payloadSha256 -and (Test-Member $Package.dependencies $name) -and
                $Package.dependencies.$name -ceq $pin.source) { $replacing=$name }
            if (Test-PinReferenced $profileDir $Package (Join-Path $profileDir $rel) $replacing) { continue }
            try { $prov=Get-PinHistory $DshHome $Marker $plugin $pin }
            catch { Write-Warning "Cannot verify ownership, preserving $rel"; continue }
            if (!$prov -or $prov.state -notin 'kit-created','preexisting','legacy-kit') { continue }
            $original=$null
            if ($prov.state -eq 'preexisting') {
                if ($prov.kitPinRel -cne $rel -or $prov.originalKitPinExisted -isnot [bool]) { continue }
                if ($prov.originalKitPinExisted) {
                    Assert-HomeBackup $DshHome $prov.originalBackup
                    $original=Join-Path $prov.originalBackup "files/profiles/desktop/$rel"
                }
            }
            [pscustomobject]@{pin=$pin;original=$original}
        }
    }
}
function Get-LegacyPinActions($ProfileDir,$Manifest,$PluginProv) {
    foreach ($plugin in $Manifest.plugins) {
        if (!(Test-Member $plugin 'previousPins')) { continue }
        $prov=$PluginProv[$plugin.name]
        if (!$prov -or $prov.state -ne 'legacy-kit') { continue }
        foreach ($pin in $plugin.previousPins) {
            if ($pin.source -eq $plugin.source -or $prov.originalSpec -cne $pin.source) { continue }
            if (!(Test-PinBytes (Join-Path $ProfileDir (Get-PinRel $pin)) $pin)) { continue }
            [pscustomobject]@{pin=$pin;original=$null}
        }
    }
}
function Invoke-OldPinActions($Actions,$ProfileDir,$Package,$Marker) {
    $done=@()
    if (Test-Member $Marker 'pinCleanup') { $done=@($Marker.pinCleanup) }
    foreach ($action in $Actions) {
        Undo-KitPin $ProfileDir $Package $action.pin $action.original
        if (!(Test-PinReferenced $ProfileDir $Package (Join-Path $ProfileDir (Get-PinRel $action.pin)))) {
            $done+=$action.pin.sha256
        }
    }
    return $done
}

function Get-ComponentModules($Manifest,[string[]]$Components) {
    $set = New-Object 'Collections.Generic.HashSet[string]'
    foreach ($c in $Manifest.components) { if ($Components -contains $c.id) { foreach ($m in @($c.modules)) { $null = $set.Add($m) } } }
    @($set | Sort-Object)
}
function Get-ModuleRelPath([string]$Name) {
    if ($Name -notmatch '^(?:@[a-z0-9_.-]+/)?[a-z0-9_-][a-z0-9_.-]*$') { throw "非法包名：$Name" }
    return $Name
}
function Get-SelectionKey([string[]]$Components) { $order = @('core','opencode','pet','win-voice-notify','win-local-llm','warm-collab'); @($order | Where-Object { $Components -contains $_ }) -join '+' }
function Get-SelectedComponents([string]$PlatformId,[string[]]$Components,$Manifest,[switch]$WithOpenCode,[switch]$WithWarmCollab,[switch]$WithPet,[switch]$WithVoiceNotify,[switch]$WithLocalLlm,[switch]$WithWindowsExtras,[switch]$SkipDesktopPet) {
    $ids = @('core')
    foreach ($c in @($Components)) { foreach ($x in @($c -split ',')) { if ($x.Trim()) { $ids += $x.Trim().ToLowerInvariant() } } }
    if ($WithWarmCollab) { $ids += 'warm-collab' }
    if ($WithOpenCode) { $ids += 'opencode' }; if ($WithPet) { $ids += 'pet' }; if ($WithVoiceNotify) { $ids += 'win-voice-notify' }; if ($WithLocalLlm) { $ids += 'win-local-llm' }
    if ($WithWindowsExtras) { $ids += 'win-voice-notify'; $ids += 'win-local-llm' }
    if ($SkipDesktopPet -and ($ids -contains 'pet')) { throw '-SkipDesktopPet 与 pet 组件请求冲突；v2 中 pet 默认不安装，省略 -WithPet/-Components pet 即可。' }
    $valid = @($Manifest.components | ForEach-Object { $_.id })
    foreach ($id in $ids) { if ($valid -notcontains $id) { throw "未知组件：$id" }; $meta = $Manifest.components | Where-Object { $_.id -eq $id }; if (@($meta.platforms) -notcontains $PlatformId) { throw "组件 $id 不支持当前平台 $PlatformId" } }
    @($Manifest.components | Where-Object { $ids -contains $_.id } | ForEach-Object { $_.id })
}
function Expand-SafeZip([string]$Archive,[string]$Destination) {
    Add-Type -AssemblyName System.IO.Compression; Add-Type -AssemblyName System.IO.Compression.FileSystem
    $root = (Full-Path $Destination) + [IO.Path]::DirectorySeparatorChar
    $zip = [IO.Compression.ZipFile]::OpenRead($Archive)
    try {
        foreach ($entry in $zip.Entries) {
            if ($entry.FullName -match '(^|[\\/])\.\.([\\/]|$)|:|^[\\/]') { throw '压缩包内有不安全的路径。' }
            $target = [IO.Path]::GetFullPath((Join-Path $Destination $entry.FullName))
            if (-not $target.StartsWith($root,[StringComparison]::Ordinal)) { throw '压缩包路径越界。' }
            $mode = ($entry.ExternalAttributes -shr 16) -band 0xF000
            if ($mode -eq 0xA000) { throw '压缩包内不允许链接。' }
        }
        [IO.Compression.ZipFileExtensions]::ExtractToDirectory($zip,$Destination)
    } finally { $zip.Dispose() }
}
function Expand-TrustedElectronArchive([string]$Archive,[string]$Destination,[string]$PlatformId) {
    $null = New-Item -ItemType Directory -Path $Destination -Force
    if ($PlatformId -eq 'darwin-arm64') {
        if (-not $script:KitIsMacOS) { throw 'darwin-arm64 Electron 只能在 macOS 解压。' }
        & /usr/bin/ditto -x -k $Archive $Destination
        if ($LASTEXITCODE -ne 0) { throw 'Electron 官方归档解压失败。' }
        $exe = Join-Path $Destination 'Electron.app/Contents/MacOS/Electron'
        if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw 'Electron 可执行文件缺失。' }
        & /bin/chmod +x $exe
    } else {
        Expand-SafeZip $Archive $Destination
        if (-not (Test-Path -LiteralPath (Join-Path $Destination 'electron.exe') -PathType Leaf)) { throw 'Electron 可执行文件缺失。' }
    }
}
function Copy-Tree([string]$From,[string]$To,[switch]$Move,[string]$FromAnchor,[string]$ToAnchor) {
    if ($script:KitIsWindows) {
        Initialize-KitWinFast
        $fAnc = if ($FromAnchor) { $FromAnchor } else { Get-KitAnchorForPath $From }
        $tAnc = if ($ToAnchor) { $ToAnchor } else { Get-KitAnchorForPath $To }
        if ($Move -and [DshKitWinFast]::MoveEntryNoLinks($fAnc, $tAnc, $From, $To)) { return }
        $copyLink = {
            param([string]$srcLink, [string]$dstLink)
            $li = Get-Item -LiteralPath $srcLink -Force
            if (-not ($li.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "源链接类型已变化：$srcLink" }
            $target = Get-LinkValue $li
            if ($li.LinkType -eq 'Junction') {
                $null = New-Item -ItemType Junction -Path $dstLink -Target $target
            } elseif ($li.LinkType -eq 'SymbolicLink') {
                $null = New-Item -ItemType SymbolicLink -Path $dstLink -Target $target
            } else { throw "不支持的链接：$srcLink" }
        }
        $item = Get-Item -LiteralPath $From -Force
        if (Test-IsLink $From) {
            [DshKitWinFast]::CopyRootLinkNoLinks($fAnc, $tAnc, $From, $To, [Action[string,string]]$copyLink)
        } elseif ($item.PSIsContainer) {
            [DshKitWinFast]::CopyDirectoryNoLinks($fAnc, $tAnc, $From, $To, [Action[string,string]]$copyLink)
        } else {
            [DshKitWinFast]::CopyFileNoLinks($fAnc, $tAnc, $From, $To)
        }
        if ($Move) { Remove-Tree $From -Anchor $fAnc }
    } else {
        $parent = Split-Path $To -Parent; if ($parent -and -not (Test-Path -LiteralPath $parent)) { $null = New-Item -ItemType Directory -Path $parent -Force }
        if (Test-Path -LiteralPath $To) { & /bin/cp -a "$From/." "$To/"; if ($LASTEXITCODE -ne 0) { throw "复制失败：$From" }; if ($Move) { Remove-Tree $From } }
        elseif ($Move) { & /bin/mv -- $From $To; if ($LASTEXITCODE -ne 0) { throw "移动失败：$From" } }
        else { & /bin/cp -a -- $From $To; if ($LASTEXITCODE -ne 0) { throw "复制失败：$From" } }
    }
}
function Remove-Tree([string]$Path,[string]$Anchor) {
    if (-not (Test-Path -LiteralPath $Path) -and -not (Test-IsLink $Path)) { return }
    if ($script:KitIsWindows) {
        Initialize-KitWinFast
        $anc = if ($Anchor) { $Anchor } else { Get-KitAnchorForPath $Path }
        [DshKitWinFast]::RemoveTreeNoFollow($anc, $Path)
    }
    else { & /bin/rm -rf -- $Path; if ($LASTEXITCODE -ne 0) { throw "无法删除：$Path" } }
}
function Test-IsLink([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    return [bool]($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint))
}
function Get-LinkValue($Item) {
    if (Test-Member $Item 'LinkTarget') { return $Item.LinkTarget }
    return @($Item.Target)[0]
}
function Get-EntryMode($Item) {
    if (!$script:KitIsMacOS) { return $null }
    if ((Test-Member $Item 'UnixFileMode') -and !($Item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        return [Convert]::ToString([int]$Item.UnixFileMode,8)
    }
    if ($IsLinux) { return (& /usr/bin/stat -c '%a' -- $Item.FullName).Trim() }
    return (& /usr/bin/stat -f '%Lp' -- $Item.FullName).Trim()
}
function Get-ChildrenNoFollow($Dir) {
    foreach ($child in Get-ChildItem -LiteralPath $Dir -Force) {
        $child
        if ($child.PSIsContainer -and !($child.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            Get-ChildrenNoFollow $child.FullName
        }
    }
}
function Replace-Tree([string]$From,[string]$To) { Remove-Tree $To; Copy-Tree $From $To -Move }
function Get-KitTreeManifest([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path) -and -not (Test-IsLink $Path)) { return @() }
    if (Test-IsLink $Path) { $i=Get-Item -LiteralPath $Path -Force; return @([ordered]@{path='.';type=$(if($i.LinkType -eq 'Junction'){'junction'}else{'symlink'});linkTarget=(Get-LinkValue $i);sha256=$null;mode=$null}) }
    $leafItem=Get-Item -LiteralPath $Path -Force
    if (-not $leafItem.PSIsContainer) { $h=(Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant(); $m=$null; if($script:KitIsMacOS){$m=Get-EntryMode $leafItem}; return @([ordered]@{path='';type='file';linkTarget=$null;sha256=$h;mode=$m}) }
    $result = New-Object Collections.Generic.List[object]
    $base = (Resolve-Path -LiteralPath $Path).ProviderPath.TrimEnd('\','/')
    if ($script:KitIsWindows) {
        Initialize-KitWinFast
        foreach ($entry in [DshKitWinFast]::ScanAndHash($base)) {
            $type = $entry.Type; $hash = $entry.Sha256; $target = $null
            if ($entry.IsLink) {
                $item = Get-Item -LiteralPath $entry.FullPath -Force
                $type = if ($item.LinkType -eq 'Junction') { 'junction' } else { 'symlink' }
                $target = Get-LinkValue $item
            }
            $result.Add([ordered]@{path=$entry.RelPath;type=$type;linkTarget=$target;sha256=$hash;mode=$null})
        }
    } else {
        foreach ($item in @(Get-ChildrenNoFollow $base)) {
            $rel = if ($item.FullName.StartsWith($base + [IO.Path]::DirectorySeparatorChar)) { $item.FullName.Substring($base.Length+1).Replace('\','/') } else { $item.Name }; $type='file'; $hash=$null; $target=$null; $mode=$null
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { $type=if($item.LinkType -eq 'Junction'){'junction'}else{'symlink'}; $target=Get-LinkValue $item }
            elseif ($item.PSIsContainer) { $type='dir' }
            else { $hash=(Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash.ToLowerInvariant() }
            if ($script:KitIsMacOS) { $mode=Get-EntryMode $item }
            $result.Add([ordered]@{path=$rel;type=$type;linkTarget=$target;sha256=$hash;mode=$mode})
        }
    }
    return @($result | Sort-Object { $_.path })
}
function Get-TreeDigest($Entries) {
    $items = @($Entries)
    $j = $null
    if ($items.Count -eq 0) {
        $j = ''
    } elseif ($script:KitIsWindows) {
        Initialize-KitWinFast
        $arrJson = ConvertTo-Json -InputObject $items -Compress -Depth 10
        $j = [DshKitWinFast]::JsonArrayToNdjson($arrJson)
    }
    if ($null -eq $j) {
        $j = ($items | ForEach-Object { $_ | ConvertTo-Json -Compress }) -join "`n"
    }
    $sha=[Security.Cryptography.SHA256]::Create()
    try {
        $h=$sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($j))
        ([BitConverter]::ToString($h)).Replace('-','').ToLowerInvariant()
    } finally { $sha.Dispose() }
}
$script:KitTargets = @('profiles/desktop','AGENTS.md','skills/anima-prompt','skills/qwen-prompt','skills/story','companions/whale-desktop')

# The rollback aside is deeper than files/, .kit-restore-*, and the live tree.
function Get-WindowsAsidePrefix([string]$DshHome) {
    return "$DshHome/env-kit-backups/00000000-000000-000000000000/current-after/00000000/"
}
function Assert-WindowsPathBudget([string]$Prefix,[string]$Relative,[bool]$Directory) {
    $limit = if ($Directory) { 247 } else { 259 }
    $length = $Prefix.Length + $Relative.Length
    if ($length -gt $limit) {
        throw "Windows MAX_PATH: $length > $limit ($Prefix$Relative)。请缩短 DSH 数据目录或文件路径。"
    }
}
function Assert-WindowsTreeBudget([string]$DshHome,[string]$Source) {
    $prefix = Get-WindowsAsidePrefix $DshHome
    foreach ($rel in $script:KitTargets) {
        Assert-WindowsPathBudget $prefix $rel $true
        $path = Join-Path $Source $rel
        if (!(Test-Path -LiteralPath $path -PathType Container) -or (Test-IsLink $path)) { continue }
        if ($script:KitIsWindows) {
            Initialize-KitWinFast
            [DshKitWinFast]::CheckTreePathBudget($prefix, $rel, $path)
        } else {
            foreach ($item in (Get-ChildrenNoFollow $path)) {
                $relative = $rel + '/' + $item.FullName.Substring($path.Length + 1)
                Assert-WindowsPathBudget $prefix $relative $item.PSIsContainer
            }
        }
    }
}
function Assert-WindowsArchiveBudget([string]$DshHome,[string]$Archive,$Packages,[bool]$Pet,[switch]$Electron) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $stage = "$DshHome/.kit-stage-00000000/"
    $aside = Get-WindowsAsidePrefix $DshHome
    $zip = [IO.Compression.ZipFile]::OpenRead($Archive)
    try {
        foreach ($entry in $zip.Entries) {
            $rel = $entry.FullName.Replace('\','/')
            $dir = $rel.EndsWith('/')
            $rel = $rel.TrimEnd('/')
            if ($Electron) { $rel = 'companions/whale-desktop/node_modules/electron/dist/' + $rel }
            # The entire ZIP is staged, even for a core-only installation.
            $prefix = $aside
            if (!$Electron) {
                if ($rel -match '^profiles/desktop/node_modules/((?:@[^/]+/)?[^/]+)(?:/|$)' -and !$Packages.ContainsKey($Matches[1])) { $prefix = $stage }
                if (($rel -like 'companions/*' -and !$Pet) -or $rel -like 'profiles/desktop/locks/*') { $prefix = $stage }
            }
            Assert-WindowsPathBudget $prefix $rel $dir
            # ZIP archives need not contain explicit directory entries.
            $slash = $rel.LastIndexOf('/')
            if (!$dir -and $slash -gt 0) { Assert-WindowsPathBudget $prefix $rel.Substring(0,$slash) $true }
        }
    } finally { $zip.Dispose() }
}
function New-KitSnapshot([string]$DshHome) {
    if ($script:KitIsWindows) { Assert-WindowsTreeBudget $DshHome $DshHome }
    $root = Join-Path $DshHome 'env-kit-backups'; $stamp = (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0,12); $dir = Join-Path $root $stamp
    $null = New-Item -ItemType Directory -Path $dir -Force
    $files = Join-Path $dir 'files'
    $targetRels = $script:KitTargets
    $state = [ordered]@{format=1;id=$stamp;targets=[ordered]@{};parents=[ordered]@{};entries=[ordered]@{};markerKind='absent';markerSha256=$null}
    foreach ($p in 'profiles','skills','companions') { $state.parents[$p] = Test-Path -LiteralPath (Join-Path $DshHome $p) }
    for ($i=0; $i -lt $targetRels.Count; $i++) {
        $rel=$targetRels[$i]; $src=Join-Rel $DshHome $rel; $exists=(Test-Path -LiteralPath $src) -or (Test-IsLink $src); $state.targets[$rel]=[ordered]@{existed=[bool]$exists}
        if ($exists) { $dst=Join-Path $files $rel; $par=Split-Path $dst -Parent; $null=New-Item -ItemType Directory -Path $par -Force; Copy-Tree $src $dst; $state.targets[$rel].rootMode=Get-EntryMode (Get-Item -LiteralPath $src -Force); $entries=@(Get-KitTreeManifest $src); $state.entries[$rel]=$entries; $state.targets[$rel]['digest']=(Get-TreeDigest $entries) }
    }
    $marker = Join-Path $DshHome '.env-kit.json'
    if (Test-Path -LiteralPath $marker -PathType Leaf) { $bytes=[IO.File]::ReadAllBytes($marker); [IO.File]::WriteAllBytes((Join-Path $dir 'marker.bin'),$bytes); $old=$null; try{$old=([Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json)}catch{}; $state.markerKind=$(if($old -and (Test-Member $old 'version') -and $old.version -like '2.*' -and (Test-Member $old 'components')){'v2'}else{'official-v1'}); $state.markerSha256=(Get-FileHash -LiteralPath $marker -Algorithm SHA256).Hash.ToLowerInvariant() }
    $json=$state|ConvertTo-Json -Depth 20; [IO.File]::WriteAllText((Join-Path $dir 'snapshot.json'),$json,(New-Object Text.UTF8Encoding($false))); $null=Test-KitSnapshot $dir; return $dir
}
function Test-KitSnapshot([string]$Path) {
    $full=Full-Path $Path; if (-not (Test-Path -LiteralPath (Join-Path $full 'snapshot.json') -PathType Leaf)) { throw "快照损坏：$full" }
    if ((Test-IsLink $full) -or (Test-IsLink (Join-Path $full 'snapshot.json')) -or
        (Test-IsLink (Join-Path $full 'marker.bin')) -or (Test-IsLink (Join-Path $full 'current-after'))) { throw '快照控制路径不能为链接。' }
    $s=Read-Json (Join-Path $full 'snapshot.json')
    if ($s.format -ne 1 -or $s.markerKind -notin 'absent','official-v1','v2') { throw '无法识别快照格式。' }
    if ($s.markerKind -eq 'absent') { if (Test-Path -LiteralPath (Join-Path $full 'marker.bin')) { throw '快照 marker 状态不一致。' } } else { $mb=Join-Path $full 'marker.bin'; if (-not (Test-Path -LiteralPath $mb -PathType Leaf)) { throw '快照缺少 marker.bin。' }; if ((Get-FileHash -LiteralPath $mb -Algorithm SHA256).Hash.ToLowerInvariant() -ne $s.markerSha256) { throw '快照 marker.bin 校验失败。' } }
    Assert-SnapshotTree $s (Join-Path $full 'files')
    return $true
}
function Assert-SnapshotTree($State,$Root) {
    if (Test-IsLink $Root) { throw "快照根路径是链接：$Root" }
    foreach ($rel in $script:KitTargets) {
        $target=$State.targets.$rel
        $file=Join-Path $Root $rel
        if (Test-IsLink (Split-Path $file -Parent)) { throw "快照父目录是链接：$rel" }
        $item=Get-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
        if ($target.existed -isnot [bool] -or $target.existed -ne ($null -ne $item)) { throw "快照目标不符：$rel" }
        if (!$target.existed) { continue }
        if ((Test-Member $target 'rootMode') -and $target.rootMode -ne (Get-EntryMode $item)) { throw "权限不符：$rel" }
        if ((Get-TreeDigest @($State.entries.$rel)) -ne $target.digest -or
            (Get-TreeDigest @(Get-KitTreeManifest $file)) -ne $target.digest) { throw "快照树校验失败：$rel" }
    }
}
function Restore-KitSnapshot([string]$DshHome,[string]$Path) {
    $null=Test-KitSnapshot $Path
    $s=Read-Json (Join-Path $Path 'snapshot.json')
    $id=[guid]::NewGuid().ToString('N').Substring(0,8)
    $aside=Join-Path $Path "current-after/$id"
    $stage=Join-Path $DshHome ".kit-restore-$id"
    $rels=$script:KitTargets
    $null=New-Item -ItemType Directory -Path $stage
    try {
        foreach ($rel in $rels) {
            if ($s.targets.$rel.existed) { Copy-Tree (Join-Path $Path "files/$rel") (Join-Path $stage $rel) }
        }
        Assert-SnapshotTree $s $stage
        foreach ($rel in $rels) {
            $live=Join-Path $DshHome $rel
            if ((Test-Path -LiteralPath $live) -or (Test-IsLink $live)) { Copy-Tree $live (Join-Path $aside $rel) -Move }
            if ($s.targets.$rel.existed) { Copy-Tree (Join-Path $stage $rel) $live -Move }
        }
        foreach ($p in 'profiles','skills','companions') {
            $pd=Join-Path $DshHome $p
            if (!$s.parents.$p -and (Test-Path -LiteralPath $pd) -and !(Get-ChildItem -LiteralPath $pd -Force | Select-Object -First 1)) { Remove-Item -LiteralPath $pd -Force }
        }
    } finally { Remove-Tree $stage }
}
function Remove-RetiredKitPlugins([string]$ProfileDir,$Manifest) {
    if (-not (Test-Member $Manifest 'retiredPlugins')) { return $false }
    $packagePath=Join-Path $ProfileDir 'package.json'; if (-not (Test-Path -LiteralPath $packagePath)) { return $false }
    $changed=$false; $package=Read-Json $packagePath; $modules=Join-Path $ProfileDir 'node_modules'
    foreach ($rule in @($Manifest.retiredPlugins)) {
        $name=$rule.name
        if ((Test-Member $package 'dependencies') -and (Test-Member $package.dependencies $name)) { $package.dependencies.PSObject.Properties.Remove($name); $changed=$true }
        $bundles=@($package.dsh.profile.bundles); if ($bundles -contains $name) { Set-Member $package.dsh.profile 'bundles' @($bundles | Where-Object { $_ -ne $name }); $changed=$true }
        $dir=Join-Path $modules $name; if ((Test-Path -LiteralPath $dir) -or (Test-IsLink $dir)) { Remove-Tree $dir; $changed=$true }
        if ((Test-Member $rule 'lastSource') -and $rule.lastSource) { $pin=Join-Rel $ProfileDir ($rule.lastSource -replace '^file:\./',''); if (Test-Path -LiteralPath $pin) { Remove-Item -LiteralPath $pin -Force; $changed=$true } }
    }
    if ($changed) { Write-Json $packagePath $package }
    $lock=Join-Path $ProfileDir 'pnpm-lock.yaml'
    if (Test-Path -LiteralPath $lock) {
        $text=[IO.File]::ReadAllText($lock); $orig=$text
        $names=@($Manifest.retiredPlugins | ForEach-Object { $_.name })
        $lines=$text -split "`r?`n"; $out=New-Object Collections.Generic.List[string]; $removedAny=$false; $i=0
        while($i -lt $lines.Length){ $line=$lines[$i]; $trim=$line.TrimStart(' '); $indent=$line.Length-$trim.Length; $isHeader=$false; foreach($n in $names){ if($trim.StartsWith($n+':') -or $trim.StartsWith($n+'@')){$isHeader=$true;break} }
            if($isHeader){ $removedAny=$true; $i++; while($i -lt $lines.Length -and $lines[$i].Trim().Length -gt 0 -and ($lines[$i].Length-$lines[$i].TrimStart(' ').Length) -gt $indent){$i++}; continue }
            $out.Add($line); $i++ }
        if($removedAny){ $tail=if($text.EndsWith("`n")){"`n"}else{""}; $text=($out -join "`n")+$tail }
        if ($text -ne $orig) { [IO.File]::WriteAllText($lock,$text,(New-Object Text.UTF8Encoding($false))); $changed=$true }
    }
    $speech=Join-Path $ProfileDir 'cordis.patch.yml'
    if (Test-Path -LiteralPath $speech) {
        $t=[IO.File]::ReadAllText($speech); if ($t -match '(?m)^- id:\s*["'']?speech-to-text["'']?\s*$') { $lines=$t -split "`r?`n"; $out=New-Object Collections.Generic.List[string]; $skip=$false; foreach($l in $lines){ if($skip){ if($l -match '^- '){$skip=$false}else{continue} }; if($l -match '^- id:\s*["'']?speech-to-text["'']?\s*$'){$skip=$true;continue}; $out.Add($l) }; [IO.File]::WriteAllText($speech,(($out -join "`n").TrimEnd("`r","`n")+"`n"),(New-Object Text.UTF8Encoding($false))) }
    }
    return $changed
}
function Reset-PackageManagerState([string]$DshHome) {
    $nm=Join-Path (Get-ProfileRel $DshHome) 'node_modules'
    foreach ($n in '.modules.yaml','.pnpm-workspace-state-v1.json','.package-map.json','.pnpm','.bin') { $p=Join-Path $nm $n; if ((Test-Path -LiteralPath $p) -or (Test-IsLink $p)) { Remove-Tree $p } }
}
function Assert-CompanionState($DshHome,$Manifest,$Marker) {
    $active=@($Marker.components) -contains 'pet'
    if (!(Test-Member $Marker 'desktopPet') -or $Marker.desktopPet -isnot [bool] -or $Marker.desktopPet -ne $active) {
        throw 'desktopPet 与 pet 组件记录不一致。'
    }
    $state=if (Test-Member $Marker 'companionState') { $Marker.companionState } else { $null }
    if ($null -eq $state) {
        if ($active) { throw '缺少 companionState，无法确认桌宠归属。' }
        return
    }
    foreach ($key in 'installed','provenance','sourceDigest','originalBackup','lastRuntimeBackup','restoredRuntimeFingerprint') {
        if (!(Test-Member $state $key)) { throw "companionState 缺少字段：$key" }
    }
    if ($state.installed -isnot [bool] -or $state.installed -ne $active) { throw 'companionState.installed 与组件不符。' }
    if ($state.provenance -isnot [string] -or $state.provenance -cnotin 'kit-created','legacy-kit','preexisting') {
        throw 'companionState.provenance 无效。'
    }
    if ($state.sourceDigest -isnot [string] -or ($active -and $state.sourceDigest -cne $Manifest.companion.sourceDigest)) { throw 'companionState.sourceDigest 不匹配。' }
    if (!$active) { return }
    if ($state.provenance -eq 'preexisting') {
        Assert-HomeBackup $DshHome $state.originalBackup
        if (!(Test-Path -LiteralPath (Join-Path $state.originalBackup 'files/companions/whale-desktop') -PathType Container)) {
            throw '原桌宠快照缺失。'
        }
    } elseif ($state.originalBackup) { throw '桌宠归属与原始备份记录冲突。' }
    if (!(Test-ElectronRuntime $DshHome $Marker.platform)) { throw '桌宠 Electron 缺失或不可执行，请重新运行安装。' }
}

function Test-ElectronRuntime($DshHome,$Platform) {
    $dist=Join-Path $DshHome 'companions/whale-desktop/node_modules/electron/dist'
    if ($Platform -eq 'win32-x64') { return Test-Path -LiteralPath (Join-Path $dist 'electron.exe') -PathType Leaf }
    $exe=Join-Path $dist 'Electron.app/Contents/MacOS/Electron'
    if (!(Test-Path -LiteralPath $exe -PathType Leaf)) { return $false }
    & /bin/test -x $exe
    return ($LASTEXITCODE -eq 0)
}

function Read-JsonNoFollow([string]$AnchorDir,[string]$Path) {
    Initialize-KitWinFast
    $bytes = [DshKitWinFast]::ReadFileBytesNoFollow($AnchorDir, $Path)
    $text = [Text.Encoding]::UTF8.GetString($bytes)
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
    return ($text | ConvertFrom-Json)
}

function Test-KitInstalled([string]$DshHome,$Manifest,[string[]]$Components) {
    $profileDir=Get-ProfileRel $DshHome; $packagePath=Join-Path $profileDir 'package.json'
    if (-not (Test-Path -LiteralPath $packagePath -PathType Leaf)) { throw "缺少 profile：$packagePath" }
    $package = if ($script:KitIsWindows) { Read-JsonNoFollow $DshHome $packagePath } else { Read-Json $packagePath }
    $pf=Read-JsonMap (Join-Path $KitRoot 'payload-files.json')
    $marker=Read-Json (Join-Path $DshHome '.env-kit.json')
    Assert-CompanionState $DshHome $Manifest $marker
    $linkedWarm=$false
    if ($Components -contains 'warm-collab') {
        $linkedWarm=Test-WarmCollabLink $profileDir $package $marker
        if ($linkedWarm -ne $marker.linkedWarmCollab) { throw '暖流来源已更改，请检查本地链接。' }
    }
    $plugins=@(Get-ComponentPlugins $Manifest $Components $linkedWarm)
    $nmDir = Join-Path $profileDir 'node_modules'
    if (Test-IsLink $nmDir) { throw "插件目录不能为链接：$nmDir" }
    $pinsDir = Join-Path $profileDir 'pinned-packages'
    if (Test-IsLink $pinsDir) { throw "插件归档目录不能为链接：$pinsDir" }
    foreach ($p in $plugins) {
        $n=$p.name
        if (-not (Test-Member $package.dependencies $n) -or $package.dependencies.$n -ne $p.source) { throw "插件声明不一致：$n" }
        if ($n.StartsWith('@', [StringComparison]::Ordinal)) {
            $scopeDir = Join-Path $nmDir ($n.Split('/')[0])
            if (Test-IsLink $scopeDir) { throw "插件作用域目录不能为链接：$scopeDir" }
        }
        $pkgDir = Join-Path $nmDir $n
        if (Test-IsLink $pkgDir) { throw "插件目录不能为链接：$n" }
        $installedPath = Join-Path $pkgDir 'package.json'
        if (Test-IsLink $installedPath) { throw "插件清单不能为链接：$n/package.json" }
        if ($script:KitIsWindows) {
            Initialize-KitWinFast
            try {
                $installedPkg = Read-JsonNoFollow $DshHome $installedPath
            } catch {
                if ($_.Exception.Message -match '拒绝') { throw }
                throw "插件未正确安装：$n"
            }
            if ($installedPkg.version -ne $p.version) { throw "插件未正确安装：$n" }
            $pinPath = Join-Rel $profileDir ($p.source -replace '^file:\./','')
            if (Test-IsLink $pinPath) { throw "插件归档不能为链接：$($p.source)" }
            if (-not [DshKitWinFast]::VerifySingleFileHash($DshHome, $pinPath, $p.sha256)) {
                throw "文件校验不一致：$pinPath"
            }
        } else {
            if (-not (Test-Path -LiteralPath $installedPath -PathType Leaf) -or (Read-Json $installedPath).version -ne $p.version) { throw "插件未正确安装：$n" }
            $pinPath = Join-Rel $profileDir ($p.source -replace '^file:\./','')
            if (Test-IsLink $pinPath) { throw "插件归档不能为链接：$($p.source)" }
            Assert-Hash $pinPath $p.sha256
        }
    }
    $pluginSet = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($p in $plugins) { $null = $pluginSet.Add($p.name) }
    $checkPaths = New-Object 'Collections.Generic.List[string]'
    $checkHashes = New-Object 'Collections.Generic.List[string]'
    $checkLabels = New-Object 'Collections.Generic.List[string]'
    $rootPrefix = 'profiles/desktop/node_modules/'
    foreach ($key in $pf.Keys) {
        if (-not $key.StartsWith($rootPrefix, [StringComparison]::Ordinal)) { continue }
        $rest = $key.Substring($rootPrefix.Length)
        $slash = $rest.IndexOf('/')
        if ($slash -lt 0) { continue }
        $pkg = $rest.Substring(0, $slash)
        if ($pkg.StartsWith('@', [StringComparison]::Ordinal)) {
            $slash2 = $rest.IndexOf('/', $slash + 1)
            if ($slash2 -lt 0) { continue }
            $pkg = $rest.Substring(0, $slash2)
            $rel = $rest.Substring($slash2 + 1)
        } else {
            $rel = $rest.Substring($slash + 1)
        }
        if (-not $pluginSet.Contains($pkg)) { continue }
        if ($rel.StartsWith('node_modules/', [StringComparison]::Ordinal) -or $rel.Contains('/node_modules/')) { continue }
        $checkPaths.Add((Join-Path (Join-Path $nmDir $pkg) $rel))
        $checkHashes.Add([string]$pf[$key])
        $checkLabels.Add("$pkg/$rel")
    }
    if ($checkPaths.Count) {
        if ($script:KitIsWindows) {
            Initialize-KitWinFast
            $failed = [DshKitWinFast]::VerifyFileHashes($DshHome, $nmDir, $checkPaths.ToArray(), $checkHashes.ToArray(), $checkLabels.ToArray())
            if ($null -ne $failed) { throw "插件文件损坏：$failed" }
        } else {
            for ($i = 0; $i -lt $checkPaths.Count; $i++) {
                $live = $checkPaths[$i]
                if (-not (Test-Path -LiteralPath $live -PathType Leaf) -or (Get-FileHash -LiteralPath $live -Algorithm SHA256).Hash.ToLowerInvariant() -ne $checkHashes[$i]) { throw "插件文件损坏：$($checkLabels[$i])" }
            }
        }
    }
    $bundles=@($package.dsh.profile.bundles)
    foreach ($b in @($Manifest.officialBundles)) { if ($bundles -notcontains $b) { throw "缺少官方 bundle：$b" } }
    foreach ($p in $plugins) { if ($bundles -notcontains $p.name) { throw "插件未启用：$($p.name)" } }
    foreach ($r in @($Manifest.retiredPlugins)) {
        $n=$r.name
        if ((Test-Member $package.dependencies $n) -or ($bundles -contains $n) -or (Test-Path -LiteralPath (Join-Path (Join-Path $profileDir 'node_modules') $n)) -or (Test-Path -LiteralPath (Join-Rel $profileDir ($r.lastSource -replace '^file:\./','')))) { throw "已退役插件仍有残留：$n" }
    }
    return $true
}

function Assert-DependencyRanges($Edges,[string]$DshExe) {
    if (!$Edges.Count) { return }
    $exe = Resolve-DshExe $DshExe
    $base = Split-Path $exe -Parent
    if ($script:KitIsMacOS) { $base = Split-Path $base -Parent }
    $deps = Join-Path $base 'Resources/runtime/primary-runtime/dependencies'
    $node = Join-Path $deps 'node/bin/node'
    if ($script:KitIsWindows) {
        $node = Join-Path $deps 'node/node.exe'
        if (!(Test-Path -LiteralPath $node)) { $node = Join-Path $deps 'node/bin/node.exe' }
    }
    $semver = Join-Path $deps 'pnpm/dist/node_modules/semver'
    $OutputEncoding = New-Object Text.UTF8Encoding($false)
    ConvertTo-Json -InputObject $Edges -Compress | & $node (Join-Path $KitRoot 'scripts/semver.cjs') $semver
    if ($LASTEXITCODE -ne 0) { throw '外部依赖版本冲突或无法校验，拒绝卸载。' }
}

function Assert-HomeBackup($DshHome,$Path) {
    $base=Join-Path $DshHome 'env-kit-backups'
    if (!$Path -or (Split-Path (Full-Path $Path) -Parent) -cne $base -or (Test-IsLink $base) -or (Test-IsLink $Path)) { throw "非法备份目录：$Path" }
    $null=Test-KitSnapshot $Path
    if ($script:KitIsWindows) { Assert-WindowsTreeBudget $DshHome (Join-Path $Path 'files') }
}
