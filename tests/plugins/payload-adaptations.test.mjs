// Static behavior contracts for adaptations that live in bundled/minified files
// or launcher flags. The audit also pins the exact bytes of all 12 files.
import assert from 'node:assert/strict'
import test from 'node:test'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'

const ROOT = process.env.DSH_KIT_PLUGIN_ROOT
if (!ROOT) throw new Error('DSH_KIT_PLUGIN_ROOT must point to extracted payload plugins')
const read = (...parts) => readFile(join(ROOT, ...parts), 'utf8')

test('dsh-ego-browser keeps native device scale on macOS and preserves other launch flags', async () => {
  const chrome = await read('dsh-ego-browser', 'runtime/ego-linux/src/chrome.mjs')
  assert.ok(chrome.includes('...(process.platform === "darwin" ? [] : ["--force-device-scale-factor=1"]),'))
  assert.equal((chrome.match(/--force-device-scale-factor=1/g) || []).length, 1)
  const notes = await read('dsh-ego-browser', 'runtime/PATCHES.md')
  assert.match(notes, /macOS Retina/)
})

test('dsh-opencode-go carries all three DSH layout compatibility rules', async () => {
  const client = await read('dsh-opencode-go', 'lib/client.js')
  const comments = client.match(/DSH layout compatibility:[^*]+/g) || []
  assert.ok(comments.some((line) => line.includes('keep the inline summary out of native composer stats when space is tight.')))
  assert.ok(comments.some((line) => line.includes('yield the composer control row when native controls need the room.')))
  assert.ok(comments.some((line) => line.includes('keep the quota card at full width beside other footer actions.')))
  // Rule 1: inline summary becomes a container-aware 100% box; hidden below 699px.
  assert.ok(client.includes('.JZLxKW_root:has([data-composer-dock] ._6R2BYW_root){container:go-composer-root / inline-size;width:100%;box-sizing:border-box}'))
  assert.ok(client.includes('@container go-composer-root (max-width:699px){._6R2BYW_root{display:none}}'))
  // Rule 2: extra composer usage pill yields at <=543px, but not the sidebar card root.
  assert.ok(client.includes('@container (max-width:543px){.W0wN9q_root:not(.Ye_ubq_sidebarRoot){display:none}}'))
  // Rule 3: sidebar footer action row wraps; quota card does not shrink.
  assert.ok(client.includes('div:has(> [data-slot="sidebar.footer.action"] > [data-plugin="dsh-opencode-go"] .Ye_ubq_sidebarRoot){flex-wrap:wrap;row-gap:4px}'))
  assert.ok(client.includes('[data-slot="sidebar.footer.action"] [data-plugin="dsh-opencode-go"] > .Ye_ubq_sidebarRoot{flex:0 0 auto}'))
})
