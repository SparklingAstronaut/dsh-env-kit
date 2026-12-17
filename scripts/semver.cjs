// Use only the official host's copy, never a user profile module.
const fs = require('node:fs')
const path = require('node:path')
const dir = path.resolve(process.argv[2])
if (require(path.join(dir, 'package.json')).version !== '7.8.5') throw Error('Unexpected semver version')
const semver = require(dir)
const edges = JSON.parse(fs.readFileSync(0, 'utf8').replace(/^\uFEFF/, ''))
for (const {from, name, range, version} of edges) {
  if (!range.trim() || !semver.valid(version) || !semver.satisfies(version, range)) {
    throw Error(`${from} requires ${name}@${range}, found ${version}`)
  }
}
