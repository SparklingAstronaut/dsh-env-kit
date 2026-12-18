"""Offline audit for DSH Environment Kit v2 shared payload."""
from pathlib import Path, PurePosixPath
import base64, hashlib, io, json, re, sys, tarfile, zipfile
root=Path(__file__).resolve().parents[1]
manifest=json.loads((root/'manifest.json').read_text('utf-8'))
assert manifest['format']==2 and manifest['version']=='2.0.2'
assert manifest['hostVersion']=='0.3.0-rc.2'
assert manifest['platforms']==['win32-x64','darwin-arm64']
archive=root/manifest['payload']['file']
assert hashlib.sha256(archive.read_bytes()).hexdigest()==manifest['payload']['sha256']
expected=json.loads((root/'payload-files.json').read_text('utf-8'))
components={c['id']:c for c in manifest['components']}
assert list(components)==['core','opencode','pet','win-voice-notify','win-local-llm','warm-collab']
assert [c['id'] for c in manifest['components'] if c.get('default')]==['core']
assert components['win-voice-notify']['platforms']==['win32-x64'] and components['win-local-llm']['platforms']==['win32-x64']
retired=manifest['retiredPlugins']; retired_names={r['name'] for r in retired}
assert {'dsh-gemini-voice','dsh-voice-router','dsh-computer-use-win'}<=retired_names
assert all(isinstance(r,dict) and r.get('lastSource','').startswith('file:./pinned-packages/') for r in retired)
plugins=manifest['plugins']; names={p['name'] for p in plugins}
assert len(plugins)==17 and len(names)==17
expected_components={'core':{'dsh-better-sidebar','dsh-context','dsh-deepseek-chat','dsh-doublecheck','dsh-ego-browser','dsh-paste-spill','dsh-suggest-ghost','superpowers-dsh','@tt-a1i/archify-dsh','dsh-egm','dsh-quota-dashboard'},'opencode':{'dsh-opencode-go'},'pet':{'whale-girl','dsh-whale-desktop-integration'},'win-voice-notify':{'dsh-voice-notify'},'win-local-llm':{'dsh-local-llm-controller'},'warm-collab':{'dsh-warm-collab'}}
for cid,expected_names in expected_components.items():
    assert {p['name'] for p in plugins if p['component']==cid}==expected_names,cid
for p in plugins:
    assert p['source'].startswith('file:./pinned-packages/') and p['sha256']
    assert p['name'] not in retired_names
assert not any('anchored-standard-preset' in p['name'] or p['name']=='dsh-computer-use-win' for p in plugins)
assert '@deepseek-ai/dsh-experimental-plugin-market-bundle' in manifest['officialBundles']
assert '@deepseek-ai/dsh-experimental-session-search' in manifest['officialBundles']
assert len(manifest['officialBundles'])==8
assert manifest['companion']['component']=='pet'
assert set(manifest['companion']['electron'])=={'win32-x64','darwin-arm64'}
assert manifest['companion']['electron']['darwin-arm64']['sha256']=='002b71efcf90e247317d3da486f2d4e51860e9c2889d49f33e229ab2268b0f3b'
assert manifest['companion']['electron']['win32-x64']['sha256']=='55eaba17abff7b5bba6c3bbc85068967379024fe742fe9c7fdba9118922ccbe2'
failures=[]
forbidden_dirs={'sessions','storages','.credentials','electron-user-data','.git','.pnpm','user-data'}
allowed_personal_exempt={'payload-files.json'}
with zipfile.ZipFile(archive) as z:
    actual={p.filename for p in z.infolist() if not p.is_dir()}
    assert actual==set(expected),'Unexpected or missing payload files'
    assert not any('/._' in '/'+name or name.startswith('._') for name in actual)
    for name in sorted(actual):
        parts=PurePosixPath(name).parts
        assert not (set(parts)&forbidden_dirs) and '..' not in parts
        assert not name.startswith('/') and ':' not in name
        assert not any(x in name for x in ['anchored-standard-preset','dsh-computer-use-win','dsh-gemini-voice','dsh-voice-router'])
        data=z.read(name)
        assert hashlib.sha256(data).hexdigest()==expected[name],name
        if not name.startswith('profiles/desktop/pinned-packages/'):
            assert not name.endswith(('.gguf','.safetensors','.log','.bak','.sqlite','.tgz'))
        try:text=data.decode('utf-8-sig')
        except UnicodeError:continue
        for rule in [r'(?i)(?<![\w])[A-Z]:[\\/]+Users[\\/]+(?![\\/])(?!(?:Public|Default|u|me|you)(?:[\\/]|\b)|\.{3}|…|<)[^\s"<>]+',
                     r'(?i)[A-Z]:[\\/]+AI[\\/]',
                     r'/Users/michaelli(?:/|\b)', r'(?<![\w-])sk-[A-Za-z0-9]{24,}',r'AIza[A-Za-z0-9_-]{30,}',r'-----BEGIN (?:RSA |OPENSSH )?PRIVATE KEY-----']:
            if re.search(rule,text):failures.append({'file':name,'rule':rule})
    # every active plugin pinned tgz matches installed tree byte-for-byte
    for p in plugins:
        name=p['name']; rel=p['source'][len('file:./'):]; tarbytes=z.read('profiles/desktop/'+rel)
        assert hashlib.sha256(tarbytes).hexdigest()==p['sha256'],name
        shown={}
        with tarfile.open(fileobj=io.BytesIO(tarbytes)) as t:
            for item in t.getmembers():
                if item.name.rstrip('/')=='package': continue
                assert not item.issym() and not item.islnk()
                assert item.name.startswith('package/') and '..' not in PurePosixPath(item.name).parts
                if item.isfile(): shown[item.name[len('package/'):]]=t.extractfile(item).read()
        installed={}
        prefix='profiles/desktop/node_modules/'+name+'/'
        for k in actual:
            if k.startswith(prefix) and k!=prefix:
                # nested node_modules inside plugin package is part of checksum tree only if shipped in tgz; pnpm may nest external deps outside
                installed[k[len(prefix):]]=z.read(k)
        # Every file of the pinned package must exist identically installed. Extra nested external deps are allowed.
        for k,v in shown.items():
            assert k in installed, name+' missing '+k
            assert installed[k]==v, name+' mismatch '+k
        # installed files that came from tgz only: allow nested dependency paths
        for k in installed:
            if k not in shown and '/node_modules/' not in k and not k.startswith('node_modules/'):
                raise AssertionError(name+' unexpected '+k)
    # module ownership covers every top-level package except plugins, full npm package keys
    all_pkgs=set()
    for k in actual:
        if not k.startswith('profiles/desktop/node_modules/'): continue
        parts=k[len('profiles/desktop/node_modules/'):].split('/')
        if not parts or parts[0].startswith('.'): continue
        if parts[0].startswith('@'):
            if len(parts)>=2: all_pkgs.add(parts[0]+'/'+parts[1])
        else: all_pkgs.add(parts[0])
    non_plugin=all_pkgs-names
    declared=set()
    for c in manifest['components']:
        for m in c['modules']:
            assert m not in declared,'module declared twice '+m
            declared.add(m)
            if m.startswith('@'):
                assert len(m.split('/'))==2,m
            else: assert '/' not in m,m
    assert declared==non_plugin, ('module ownership mismatch', sorted(non_plugin-declared), sorted(declared-non_plugin))
    assert declared.isdisjoint(names)
    # locks: every supported selection present; core-only excludes opencode-only modules/plugins
    locks={n[len('profiles/desktop/locks/'):-5] for n in actual if n.startswith('profiles/desktop/locks/') and n.endswith('.yaml')}
    import itertools
    expected_keys=set()
    optional=['opencode','pet','win-voice-notify','win-local-llm','warm-collab']
    for r in range(len(optional)+1):
        for combo in itertools.combinations(optional,r): expected_keys.add('+'.join(('core',)+combo))
    assert locks==expected_keys, (sorted(expected_keys-locks),sorted(locks-expected_keys))
    def lock_deps(text):
        section=text.split('importers:',1)[1].split('\npackages:',1)[0]
        deps=re.findall(r'^      [\'"]?([^\s\'":]+)[\'"]?:\s*$',section,re.M)
        return set(deps)
    corelock=z.read('profiles/desktop/locks/core.yaml').decode()
    core_deps=lock_deps(corelock)
    assert core_deps==expected_components['core'],('core lock deps',core_deps^expected_components['core'])
    for op in ['dsh-opencode-go','@opencode/ai','undici','@aws-sdk/core']:
        assert op not in corelock
    lock_op=z.read('profiles/desktop/locks/core+opencode.yaml').decode()
    assert 'dsh-opencode-go' in lock_deps(lock_op) and 'undici' in lock_op
    for key in expected_keys:
        text=z.read('profiles/desktop/locks/'+key+'.yaml').decode()
        expected_plugin_names={p['name'] for p in plugins if p['component'] in key.split('+')}
        assert lock_deps(text)==expected_plugin_names,('lock importer',key,lock_deps(text)^expected_plugin_names)
        assert 'anchored-standard-preset' not in text and 'dsh-computer-use-win' not in text
    warm=next(p for p in plugins if p['component']=='warm-collab')
    assert components['warm-collab']['platforms']==manifest['platforms']
    assert not components['warm-collab']['modules']
    assert re.fullmatch(r'[0-9a-f]{40}',warm['revision'])
    prefix='profiles/desktop/node_modules/dsh-warm-collab/'
    assert {k[len(prefix):] for k in actual if k.startswith(prefix)}==set(
        'LICENSE package.json cordis.patch.yml icon.svg index.js client.js lib/prompt.js lib/state.js locale/en.json locale/zh.json'.split())
    meta=json.loads(z.read(prefix+'package.json'))
    assert meta['name']==warm['name'] and meta['version']==warm['version']
    assert not meta.get('dependencies') and meta['dsh']['bundle']['patch']=='./cordis.patch.yml'
    assert 'name: dsh-warm-collab' in z.read(prefix+'cordis.patch.yml').decode()
    rel=warm['source'][len('file:./'):]
    sri=base64.b64encode(hashlib.sha512(z.read('profiles/desktop/'+rel)).digest()).decode()
    for key in locks:
        text=z.read('profiles/desktop/locks/'+key+'.yaml').decode()
        if 'warm-collab' in key.split('+'):
            assert 'specifier: '+warm['source'] in text
            assert 'integrity: sha512-'+sri+', tarball: file:'+rel in text
            package_key=warm['name']+'@file:'+rel+':'
            assert text.count(package_key)==2
            record=text.split(package_key,1)[1].split('\n\n',1)[0]
            assert 'version: '+warm['version'] in record and meta['engines']['dsh'] in record
            assert 'integrity: sha512-'+sri in record
        else:
            assert 'dsh-warm-collab' not in text
    patch=z.read('profiles/desktop/cordis.patch.yml').decode()
    assert 'warm-collab' not in patch
    assert 'preference: zh' in patch and 'zh-CN' not in patch
    assert all(k not in patch for k in ['apiKey:','llamaDir:','providers:','OPENCODE_API_KEY','agent-default-model','/Users/'])
    assert 'https://cdn.jsdelivr.net/npm/dsh-plugin-catalog/index.json' in patch
    assert all(k in patch for k in ['testCommandPatterns:','testFilePatterns:','reportTestCommandPatterns:','reportTestFilePatterns:'])
    # shared pet source actually includes Mac-verified fixes
    w=z.read('companions/whale-desktop/lib/render/window.mjs').decode()
    assert 'petClamp' in w and 'wg:edges' in w and "return { hit:" in w
    r=z.read('companions/whale-desktop/render/renderer.js').decode()
    assert 'devicePixelRatio' in r and 'near-top' in z.read('companions/whale-desktop/render/index.html').decode()
    integ=z.read('profiles/desktop/node_modules/dsh-whale-desktop-integration/index.mjs').decode()
    assert "process.platform==='darwin'" in integ and 'Electron.app' in integ and 'electron.exe' in integ
    pkg=z.read('profiles/desktop/node_modules/dsh-egm/package.json')
    assert json.loads(pkg)['version']=='0.3.2-dsh030.2'
assert not failures,json.dumps(failures,ensure_ascii=False)
tp=json.loads((root/'third-party.json').read_text('utf-8'))
assert len(tp)>=80
assert any(p['name']==warm['name'] and p['version']==warm['version'] and p['license']=='MIT' for p in tp)
print(json.dumps({'passed':True,'filesChecked':len(expected),'plugins':len(plugins),'components':len(components),'locks':len(locks),'thirdPartyEntries':len(tp),'secretAndPathFindings':0}))
