// Use only the official host's copy, never a user profile module.
const fs = require('node:fs')
const path = require('node:path')
const dir = path.resolve(process.argv[2])
const semver = require(dir)
if (typeof semver.valid !== 'function' || typeof semver.satisfies !== 'function') {
  throw Error('Host semver API unavailable')
}
const edges = JSON.parse(fs.readFileSync(0, 'utf8').replace(/^\uFEFF/, ''))
for (const {from, name, range, version} of edges) {
  if (!range.trim() || !semver.valid(version) || !semver.satisfies(version, range)) {
    throw Error(`${from} requires ${name}@${range}, found ${version}`)
  }
}
