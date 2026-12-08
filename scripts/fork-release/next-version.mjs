// Usage: node scripts/fork-release/next-version.mjs <existing tags...>
// Prints the next fork version for the upstream version this checkout is on,
// e.g. 2.6.0-solidv2.3 when v2.6.0-solidv2.1 and .2 already exist.
import { join } from 'node:path'
import { readJson, root } from './packages.mjs'

const base = readJson(join(root, 'packages/dev/package.json')).version.replace(/-.*$/, '')
const pattern = new RegExp(`^v${base.replaceAll('.', '\\.')}-solidv2\\.(\\d+)$`)
const taken = process.argv.slice(2).map((tag) => tag.match(pattern)?.[1]).filter(Boolean).map(Number)
console.log(`${base}-solidv2.${taken.length ? Math.max(...taken) + 1 : 1}`)
