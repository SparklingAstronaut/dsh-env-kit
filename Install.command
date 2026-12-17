#!/bin/sh
# macOS convenience launcher: forwards arguments to the cross-platform PowerShell installer.
set -e
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
for p in "$(command -v pwsh 2>/dev/null || true)" /usr/local/bin/pwsh /opt/homebrew/bin/pwsh; do
  if [ -n "$p" ] && [ -x "$p" ]; then exec "$p" -NoProfile -File "$DIR/scripts/Install-DSHKit.ps1" "$@"; fi
done
echo "PowerShell 7 (pwsh) is required. Install it first: brew install --cask powershell" >&2
exit 1
