// Packaged Ghost fixes: multi-session retained suggestion, repaint after composer
// remount, and Cordis 4.2 root-context lookup. The full behavioural regressions
// live with the plugin; these checks pin the bytes actually shipped in the kit.
import assert from 'node:assert/strict'
import test from 'node:test'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'

const ROOT = process.env.DSH_KIT_PLUGIN_ROOT
if (!ROOT) throw new Error('DSH_KIT_PLUGIN_ROOT must point to extracted payload plugins')
const read = (...parts) => readFile(join(ROOT, ...parts), 'utf8')

test('dsh-suggest-ghost retains its own suggestion without a re-pull loop', async () => {
  const client = await read('dsh-suggest-ghost', 'lib/client.js')
  assert.ok(client.includes('let retainedOwnSuggestion = null;'))
  assert.ok(client.includes('shown.key === key && overlay.isPainted'))
  assert.ok(client.includes('pullHistory(currentId, true)') === false)
  assert.ok(client.includes('lastForeignOwnerRecovery') === false)
  assert.ok(client.includes('text-shadow:none'))
})

test('dsh-suggest-ghost resolves the Cordis root through its symbol on both paths', async () => {
  const host = await read('dsh-suggest-ghost', 'lib/index.js')
  assert.equal((host.match(/ctx\[Symbol\.for\('cordis\.root'\)\]/g) || []).length, 2)
  assert.equal(host.includes('suggest-ghost-diag'), false)
})
