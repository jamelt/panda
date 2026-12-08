// Usage: node scripts/fork-release/pack.mjs <owner/repo> <out-dir>
// Called by scripts/build-fork-release.sh in its build worktree, after set-version, the native
// builds and `napi artifacts`. Writes one self-contained tarball per shipped package to
// <out-dir>, plus SHA256SUMS, manifest.json and release-notes.md.
//
// Self-contained: pnpm 11+ refuses tarball-URL dependencies below the top level
// (blockExoticSubdeps), so a fork tarball cannot depend on another fork tarball by URL.
// Instead each tarball carries its internal @pandacss closure (including the native
// compiler packages) as bundleDependencies under its own node_modules, and lists the
// closure's third-party dependencies as its own, which pnpm installs from npm as usual.
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { cpSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { jsPackages, platformPackages, readJson, releaseTag, releaseUrl, root, tarballName, writeJson } from './packages.mjs'

const [repo, outArg] = process.argv.slice(2)
if (!repo || !outArg) {
  console.error('Usage: node scripts/fork-release/pack.mjs <owner/repo> <out-dir>')
  process.exit(1)
}
const out = resolve(outArg)
const parts = join(out, '.parts')
const stage = join(out, '.stage')
rmSync(out, { recursive: true, force: true })
mkdirSync(parts, { recursive: true })

const version = readJson(join(root, 'packages/compiler/package.json')).version
if (!version.includes('-solidv2.')) throw new Error(`Run set-version first (compiler is at ${version})`)

const js = jsPackages()
const platforms = platformPackages().filter((pkg) => readdirSync(pkg.dir).some((f) => f.endsWith('.node')))
if (platforms.length === 0) throw new Error('No native binaries staged under packages/compiler/npm')

const all = new Map([...js, ...platforms].map((pkg) => [pkg.json.name, pkg]))
for (const pkg of all.values()) {
  if (pkg.json.version !== version) throw new Error(`${pkg.json.name} is at ${pkg.json.version}, expected ${version}`)
}
const isInternal = (name) => name.startsWith('@pandacss/')

// The compiler finds its native binding through these optional packages.
const compiler = js.find((pkg) => pkg.json.name === '@pandacss/compiler')
compiler.json.optionalDependencies = Object.fromEntries(platforms.map((pkg) => [pkg.json.name, version]))

// 1. Pack every package as-is (internal deps pinned to `version`), as parts to assemble from.
for (const pkg of all.values()) {
  for (const field of ['dependencies', 'optionalDependencies', 'peerDependencies']) {
    for (const dep of Object.keys(pkg.json[field] ?? {})) {
      if (!isInternal(dep)) continue
      if (!all.has(dep)) throw new Error(`${pkg.json.name} depends on ${dep}, which the fork does not ship`)
      pkg.json[field][dep] = version
    }
  }
  delete pkg.json.devDependencies
  writeJson(pkg.file, pkg.json)
  const before = new Set(readdirSync(parts))
  execFileSync('pnpm', ['pack', '--pack-destination', parts], { cwd: pkg.dir, stdio: ['ignore', 'ignore', 'inherit'] })
  const created = readdirSync(parts).filter((f) => !before.has(f) && f.endsWith('.tgz'))
  if (created.length !== 1) throw new Error(`Expected one tarball for ${pkg.json.name}, got ${created}`)
  pkg.part = join(parts, created[0])
}

const internalDeps = (pkg) =>
  Object.keys({ ...pkg.json.dependencies, ...pkg.json.optionalDependencies }).filter(isInternal)

function closure(name, seen = new Set()) {
  for (const dep of internalDeps(all.get(name))) {
    if (!seen.has(dep)) {
      seen.add(dep)
      closure(dep, seen)
    }
  }
  return seen
}

const extract = (tarball, dir) => {
  mkdirSync(dir, { recursive: true })
  execFileSync('tar', ['-xzf', tarball, '-C', dir, '--strip-components=1'])
}

// 2. Assemble one self-contained tarball per JS package.
const files = []
for (const pkg of js) {
  const name = pkg.json.name
  const bundled = [...closure(name)].sort()
  const dir = join(stage, 'package')
  rmSync(stage, { recursive: true, force: true })
  extract(pkg.part, dir)

  const manifest = readJson(join(dir, 'package.json'))
  const deps = Object.fromEntries(Object.entries(manifest.dependencies ?? {}).filter(([dep]) => !isInternal(dep)))
  for (const dep of bundled) {
    const depDir = join(dir, 'node_modules', dep)
    extract(all.get(dep).part, depDir)
    const depManifest = readJson(join(depDir, 'package.json'))
    for (const [third, range] of Object.entries({ ...depManifest.dependencies, ...depManifest.optionalDependencies })) {
      if (isInternal(third)) continue
      if (deps[third] && deps[third] !== range) {
        console.warn(`${name}: ${third} wanted as ${deps[third]} and ${range} (${dep}); keeping ${deps[third]}`)
        continue
      }
      deps[third] = range
    }
  }
  for (const dep of bundled) deps[dep] = version
  manifest.dependencies = Object.fromEntries(Object.entries(deps).sort(([a], [b]) => a.localeCompare(b)))
  delete manifest.optionalDependencies
  delete manifest.scripts
  if (bundled.length) manifest.bundleDependencies = bundled
  else delete manifest.bundleDependencies
  writeJson(join(dir, 'package.json'), manifest)

  const file = tarballName(name, version)
  execFileSync('tar', ['-czf', join(out, file), '-C', stage, 'package'], { env: { ...process.env, COPYFILE_DISABLE: '1' } })
  files.push({ name, file, bundled })
}
rmSync(stage, { recursive: true, force: true })
rmSync(parts, { recursive: true, force: true })

const url = (name) => releaseUrl(repo, version, name)
const manifest = files
  .sort((a, b) => a.name.localeCompare(b.name))
  .map(({ name, file, bundled }) => {
    const bytes = readFileSync(join(out, file))
    return {
      name,
      version,
      file,
      url: url(name),
      bundles: bundled,
      sha256: createHash('sha256').update(bytes).digest('hex'),
      integrity: `sha512-${createHash('sha512').update(bytes).digest('base64')}`,
    }
  })

writeFileSync(join(out, 'SHA256SUMS'), manifest.map((m) => `${m.sha256}  ${m.file}`).join('\n') + '\n')
writeJson(join(out, 'manifest.json'), { version, tag: releaseTag(version), repo, packages: manifest })

const native = platforms.map((p) => p.json.name.replace('@pandacss/compiler-', '')).join(', ')
writeFileSync(
  join(out, 'release-notes.md'),
  `Panda ${version.replace(/-.*/, '')} with the \`solid-v2\` JSX framework (chakra-ui/panda#4126), built from \`${process.env.FORK_BUILD_SHA ?? 'a local checkout'}\`.

Install (no registry auth needed). Each tarball is self-contained: it bundles the @pandacss packages it needs, including the native compiler for ${native}.

\`\`\`json
"devDependencies": {
  "@pandacss/dev": "${url('@pandacss/dev')}"
}
\`\`\`

Checksums: \`SHA256SUMS\`, and \`manifest.json\` (sha512 integrity, as pnpm records it). See FORK.md on the \`solid-v2\` branch.
`,
)

console.log(`Packed ${manifest.length} packages for ${version} into ${out}`)
