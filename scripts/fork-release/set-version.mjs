// Usage: node scripts/fork-release/set-version.mjs <version>
// Sets every shipped @pandacss package (and the compiler's platform packages)
// to <version> in the working tree. Run it before `napi build` so binding.cjs
// expects the same version the platform packages carry. Build worktree only (scripts/build-fork-release.sh): never commit the result.
import { jsPackages, platformPackages, writeJson } from './packages.mjs'

const version = process.argv[2]
if (!/^\d+\.\d+\.\d+-solidv2\.\d+$/.test(version ?? '')) {
  console.error(`Expected a version like 2.6.0-solidv2.1, got ${version}`)
  process.exit(1)
}

for (const pkg of [...jsPackages(), ...platformPackages()]) {
  pkg.json.version = version
  writeJson(pkg.file, pkg.json)
  console.log(`${pkg.json.name} -> ${version}`)
}
