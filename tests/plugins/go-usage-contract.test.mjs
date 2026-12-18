import assert from 'node:assert/strict'
import test from 'node:test'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

const ROOT = process.env.DSH_KIT_PLUGIN_ROOT
if (!ROOT) throw new Error('DSH_KIT_PLUGIN_ROOT must point to extracted payload plugins')
const DIR = join(ROOT, 'dsh-quota-dashboard')
const { shapeGoUsage } = await import(pathToFileURL(join(DIR, 'lib/data.js')).href + `?t=${Date.now()}`)
const host = await readFile(join(DIR, 'lib/host.js'), 'utf8')
const client = await readFile(join(DIR, 'lib/client.js'), 'utf8')

const windows = {
  rolling: { percent: 74, status: 'ok', resetsAt: '2026-12-18T10:00:00Z' },
  weekly: { percent: 29, status: 'ok', resetsAt: '2026-12-21T00:00:00Z' },
  monthly: { percent: 100, status: 'rate-limited', resetsAt: '2027-01-01T00:00:00Z' },
}

test('official Go usage keeps three percentages without inventing amounts', () => {
  const shaped = shapeGoUsage({ usage: windows })
  assert.equal(shaped.source, 'usage-api')
  assert.equal(shaped.product, 'go')
  assert.equal(shaped.ok, true)
  assert.equal(shaped.month, shaped.meters.monthly)
  for (const [name, raw] of Object.entries(windows)) {
    const meter = shaped.meters[name]
    assert.equal(meter.percent, raw.percent)
    assert.equal(meter.rawPercent, raw.percent)
    assert.equal(meter.status, raw.status)
    assert.equal(meter.over, raw.status === 'rate-limited')
    assert.equal(meter.limit, null)
    assert.equal(meter.used, null)
    assert.equal(meter.remaining, null)
  }
})

test('malformed or incomplete Go usage is rejected instead of rendered as zero', () => {
  assert.throws(() => shapeGoUsage({}), /响应格式异常/)
  for (const [key, bad] of Object.entries({
    missing: undefined,
    nan: { percent: 'nope', status: 'ok', resetsAt: '2026-12-18T10:00:00Z' },
    over: { percent: 101, status: 'ok', resetsAt: '2026-12-18T10:00:00Z' },
    negative: { percent: -1, status: 'ok', resetsAt: '2026-12-18T10:00:00Z' },
    status: { percent: 1, status: 'unknown', resetsAt: '2026-12-18T10:00:00Z' },
    date: { percent: 1, status: 'ok', resetsAt: 'not-a-date' },
  })) {
    assert.throws(() => shapeGoUsage({ usage: { ...windows, rolling: bad } }), key === 'missing' ? /缺少 rolling/ : /rolling\.(percent|status|resetsAt)/, key)
  }
})

test('host uses the official usage endpoint and the client renders source-aware plans', () => {
  assert.match(host, /https:\/\/opencode\.ai\/inference\/go\/v1\/usage/)
  assert.doesNotMatch(host, /https:\/\/opencode\.ai\/console\/api\/go\/status/)
  assert.match(host, /shapeGoUsage\(payload\)/)
  assert.match(client, /status\?\.source === "usage-api"\) return buildGoUsagePlan\(status\)/)
  assert.match(client, /function buildGoUsagePlan\(status\)/)
  assert.match(client, /if \(go\?\.models\?\.skipped\) return null;/)
  assert.match(host, /models:\s*status\.ok\s*\?\s*\{[^}]*skipped:\s*true/s)
})
