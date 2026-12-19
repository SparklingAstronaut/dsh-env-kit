"""Offline audit for DSH Environment Kit v2 shared payload."""
from pathlib import Path, PurePosixPath
import base64, hashlib, io, json, re, sys, tarfile, zipfile
root=Path(__file__).resolve().parents[1]
manifest=json.loads((root/'manifest.json').read_text('utf-8'))
assert manifest['format']==2 and manifest['version']=='2.0.4'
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
    # 2.0.4 ships the reviewed AGENTS.md verbatim. It is agent behavior,
    # not plugin code; keep an exact-byte pin plus the routing contract so a
    # rebuild cannot silently regress to the older Kimi-default document.
    agents=z.read('AGENTS.md')
    assert len(agents)==3759 and hashlib.sha256(agents).hexdigest()=='eaf3c7ce5ac5fa6f5cc6e367da80fb3f08fcc3c48cfd300e077e4b8ce0e59f0d'
    agents_text=agents.decode('utf-8')
    for marker in ['dsh-engineering-discipline','archify-explainer','egm-local-model-policy','Steps 5–9 全部用 DeepSeek 默认档','deepseek-account/deepseek-flash','reasoning_effort: "max"','仅当我在当轮明确说','Steps 5、7、9','dsh-opencode-go/kimi-k3.1-pro','reasoning_effort: "high"','Steps 6、8 仍用 DeepSeek 默认档','不靠继承父模型','`egm-review-loop` 只在交互式 Step 7/9 内运行','不换模型、不静默回退']:
        assert marker in agents_text,('AGENTS contract marker',marker)
    for forbidden in ['全程 Kimi','Step 5 (Initial Zoom Out)','省略 `provider`、`model`、`reasoning_effort`，继承父模型']:
        assert forbidden not in agents_text,('AGENTS forbidden regression',forbidden)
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
    selection='''# EGM reviewer routing: default DeepSeek; Kimi only when explicitly requested.
- id: subagent-model-selection-settings
  config:
    enabled: true
    allowedModels:
      - provider: deepseek-account
        model: deepseek-flash
      - provider: dsh-opencode-go
        model: kimi-k3.1-pro
'''
    assert patch.endswith(selection),'public profile must end with the two-route EGM allowlist'
    assert patch.count('- id: subagent-model-selection-settings')==1
    # shared pet source actually includes Mac-verified fixes
    w=z.read('companions/whale-desktop/lib/render/window.mjs').decode()
    assert 'petClamp' in w and 'wg:edges' in w and "return { hit:" in w
    r=z.read('companions/whale-desktop/render/renderer.js').decode()
    assert 'devicePixelRatio' in r and 'near-top' in z.read('companions/whale-desktop/render/index.html').decode()
    integ=z.read('profiles/desktop/node_modules/dsh-whale-desktop-integration/index.mjs').decode()
    assert "process.platform==='darwin'" in integ and 'Electron.app' in integ and 'electron.exe' in integ
    pkg=z.read('profiles/desktop/node_modules/dsh-egm/package.json')
    assert json.loads(pkg)['version']=='0.3.2-dsh030.2'
    # 2.0.4: four pinned plugins carry the reviewed kit adaptations. Verify both the
    # exact public bytes and the behavior markers so a rebuild cannot silently drop them.
    kit_adaptations={
     'dsh-ego-browser/runtime/PATCHES.md':'68514ceded03cbbd763bba812aecf487b7fb914e64d2c1c9fd1ec9c1355e4244',
     'dsh-ego-browser/runtime/ego-linux/src/chrome.mjs':'2ebd4e66c2d33a270e8e4f6916d408ccf230fae06bc2f1b41caac327262fd54d',
     'dsh-quota-dashboard/lib/client.js':'9835701ae1ec108af9c84fc44be87f10704a4296949bdcde97b8a2eb0cccfcd5',
     'dsh-quota-dashboard/lib/data.js':'74bf3cfcbc3ab96b706726e5b456b59201c2e6d3bfc4390280ff01af944bd8d6',
     'dsh-quota-dashboard/lib/host.js':'000f60875fe78762b9afbd69f440f67d2c39991a25ae7ea98d4783798845ad47',
     'dsh-opencode-go/lib/client.js':'62846de5c98a25504dc988d777222c7bba06b2cd6644a8d34e0042b03f791502',
     'whale-girl/lib/client.js':'14dbc593f8bc7a9d3c0abdcffd4ec62011bf4d4c58aeca0c53b6678e1afaed75',
     'whale-girl/lib/client/index.mjs':'99b70841ab851f9eb710b4a8d797b5370b4351eaed5990b3e4324e513f484cdc',
     'whale-girl/lib/client/logic.mjs':'b88142072d9ec2aa477b121b8505cbd7b7939d910905cc35e50eef7ba8ae43d7',
     'whale-girl/lib/index.mjs':'e2fbcb5cab7c0363b4f1f64a7859ec026f2d044ebb8c00b6df5b866013e2d1a5',
     'whale-girl/lib/src/activity.mjs':'3fe812b78faf63bbed2f56c96ee8c24a0772cf84e5c158800f464bd40adbece9',
     'whale-girl/lib/src/session-events.mjs':'aab558243b95388674c62b3756a061384c3fc491b98c170f2aeb4005e234c31a',
    }
    assert len(kit_adaptations)==12 and set(kit_adaptations)<=set(manifest['patchedFiles'])
    for rel,expected_sha in kit_adaptations.items():
        data=z.read('profiles/desktop/node_modules/'+rel)
        assert hashlib.sha256(data).hexdigest()==expected_sha,('kit adaptation bytes',rel)
    ego=z.read('profiles/desktop/node_modules/dsh-ego-browser/runtime/ego-linux/src/chrome.mjs').decode()
    assert 'process.platform === "darwin" ? [] : ["--force-device-scale-factor=1"]' in ego
    qdata=z.read('profiles/desktop/node_modules/dsh-quota-dashboard/lib/data.js').decode()
    qhost=z.read('profiles/desktop/node_modules/dsh-quota-dashboard/lib/host.js').decode()
    qclient=z.read('profiles/desktop/node_modules/dsh-quota-dashboard/lib/client.js').decode()
    assert 'export function pickPrimaryBalance' in qdata and 'export function shapeGoUsage' in qdata
    assert 'https://opencode.ai/inference/go/v1/usage' in qhost and 'shapeGoUsage(payload)' in qhost
    assert 'function buildGoUsagePlan' in qclient and 'infos.find((info) => Number(info.total) > 0)' in qclient
    oc=z.read('profiles/desktop/node_modules/dsh-opencode-go/lib/client.js').decode()
    assert 'DSH layout compatibility: keep the inline summary out of native composer stats when space is tight.' in oc
    assert 'DSH layout compatibility: yield the composer control row when native controls need the room.' in oc
    assert 'DSH layout compatibility: keep the quota card at full width beside other footer actions.' in oc
    assert 'container:go-composer-root / inline-size' in oc and 'flex-wrap:wrap;row-gap:4px' in oc
    assert '@container (max-width:543px){.W0wN9q_root:not(.Ye_ubq_sidebarRoot){display:none}}' in oc
    windex=z.read('profiles/desktop/node_modules/whale-girl/lib/index.mjs').decode()
    wact=z.read('profiles/desktop/node_modules/whale-girl/lib/src/activity.mjs').decode()
    wsession=z.read('profiles/desktop/node_modules/whale-girl/lib/src/session-events.mjs').decode()
    wlogic=z.read('profiles/desktop/node_modules/whale-girl/lib/client/logic.mjs').decode()
    assert 'mergeCelebrate' in wact and 'errorUntil > 0' in wact
    assert 'export function isCompletedTurnEnd' in wsession and "reason.kind === 'completed'" in wsession
    assert 'turnCompletedUntil' in windex and 'isCompletedTurnEnd(event)' in windex
    assert 'celebrateUntilFromActivity' in wlogic and 'turnCompletedUntil' in wlogic
    # Each v2.0.4 pin is the kit journal: manifest hash and every lock SRI agree.
    for p in plugins:
     if p['name'] not in ('dsh-ego-browser','dsh-quota-dashboard','dsh-opencode-go','whale-girl'): continue
     assert p.get('previousSha256') and p['previousSha256']!=p['sha256'] and p.get('patchSource')
     tb=z.read('profiles/desktop/'+p['source'][len('file:./'):])
     sri='sha512-'+base64.b64encode(hashlib.sha512(tb).digest()).decode()
     for key in locks:
      text=z.read('profiles/desktop/locks/'+key+'.yaml').decode()
      expected_names={q['name'] for q in plugins if q['component'] in key.split('+')}
      if p['name'] in expected_names:
       assert text.count(sri)==1,(key,p['name'],'integrity missing')
      else:
       assert sri not in text,(key,p['name'],'unexpected package')
# The reviewed patch archive and new isolated regression tests are public release
# files too, even though they sit outside the payload zip.
for rel in ['docs/patches','tests/plugins','tools/run-plugin-tests.py']:
 path=root/rel
 for f in ([path] if path.is_file() else sorted(path.rglob('*'))):
  if not f.is_file(): continue
  text=f.read_text('utf-8-sig')
  for rule in [r'/Users/[A-Za-z0-9._-]+(?:/|\b)',r'(?i)[A-Z]:[\\/]+Users[\\/]+(?!Public|Default)[^\s"<>]+',r'(?<![\w-])sk-[A-Za-z0-9]{24,}',r'AIza[A-Za-z0-9_-]{30,}',r'-----BEGIN (?:RSA |OPENSSH )?PRIVATE KEY-----']:
   if re.search(rule,text):failures.append({'file':f.relative_to(root).as_posix(),'rule':rule})
assert not failures,json.dumps(failures,ensure_ascii=False)
tp=json.loads((root/'third-party.json').read_text('utf-8'))
assert len(tp)>=80
assert any(p['name']==warm['name'] and p['version']==warm['version'] and p['license']=='MIT' for p in tp)
print(json.dumps({'passed':True,'filesChecked':len(expected),'plugins':len(plugins),'components':len(components),'locks':len(locks),'thirdPartyEntries':len(tp),'secretAndPathFindings':0}))
