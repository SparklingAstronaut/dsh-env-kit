#!/usr/bin/env python3
"""Run plugin regression tests against the adapted plugins in the public payload.

The tests never import from the user's real DSH profile. The payload is extracted
to a fresh temporary directory, then Node's built-in test runner executes
tests/plugins/*.test.mjs against those isolated files.
"""
from pathlib import Path
import hashlib, json, os, shutil, subprocess, sys, tempfile, zipfile

root = Path(__file__).resolve().parents[1]
manifest = json.loads((root / 'manifest.json').read_text('utf-8'))
node = shutil.which('node')
if not node:
    raise SystemExit('Node.js (node) is required to run plugin regression tests')
adapted = ('dsh-ego-browser', 'dsh-quota-dashboard', 'dsh-opencode-go', 'whale-girl', 'dsh-suggest-ghost')
archive = root / manifest['payload']['file']
assert hashlib.sha256(archive.read_bytes()).hexdigest() == manifest['payload']['sha256'], 'payload hash mismatch'
with tempfile.TemporaryDirectory(prefix='dsh-kit-plugin-tests-') as tmp:
    plugins = Path(tmp) / 'node_modules'
    plugins.mkdir()
    with zipfile.ZipFile(archive) as z:
        prefix = 'profiles/desktop/node_modules/'
        extracted = 0
        present = set()
        for name in z.namelist():
            if not name.startswith(prefix) or name.endswith('/'):
                continue
            rel = name[len(prefix):]
            assert rel and '..' not in rel.split('/') and not rel.startswith('/'), f'unsafe payload path: {name}'
            target = (plugins / rel).resolve()
            assert target.is_relative_to(plugins.resolve()), f'unsafe payload path: {name}'
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(z.read(name))
            extracted += 1
            present.add(rel.split('/')[0])
        for plugin in adapted:
            assert plugin in present, f'missing adapted plugin in payload: {plugin}'
    tests = sorted((root / 'tests/plugins').glob('*.test.mjs'))
    assert len(tests) >= 5, tests
    env = dict(os.environ, DSH_KIT_PLUGIN_ROOT=str(plugins))
    env.pop('WHALE_GIRL_PLUGIN_DIR', None)
    print(f'Running {len(tests)} plugin test files against {len(adapted)} isolated payload plugins', flush=True)
    result = subprocess.run([node, '--test', *map(str, tests)], env=env, cwd=root)
    if result.returncode:
        raise SystemExit(result.returncode)
