// Shared helpers for the solid-v2 fork release (see FORK.md).
import { existsSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

export const root = new URL('../../', import.meta.url).pathname

// Not shipped by the fork: compiler-wasm needs wasm-pack artifacts and only
// serves the browser playground; nothing in @pandacss/dev's tree depends on it.
export const skipped = new Set(['@pandacss/compiler-wasm'])

export const readJson = (file) => JSON.parse(readFileSync(file, 'utf8'))
export const writeJson = (file, data) => writeFileSync(file, JSON.stringify(data, null, 2) + '\n')

/** Publishable JS packages under packages/*. */
export function jsPackages() {
  const dir = join(root, 'packages')
  return readdirSync(dir)
    .map((name) => join(dir, name))
    .filter((pkgDir) => existsSync(join(pkgDir, 'package.json')))
    .map((pkgDir) => ({ dir: pkgDir, file: join(pkgDir, 'package.json'), json: readJson(join(pkgDir, 'package.json')) }))
    .filter(({ json }) => !json.private && json.name?.startsWith('@pandacss/') && !skipped.has(json.name))
}

/** Native platform packages under packages/compiler/npm/* (wasi excluded). */
export function platformPackages() {
  const dir = join(root, 'packages/compiler/npm')
  return readdirSync(dir)
    .filter((name) => name !== 'wasm32-wasi')
    .map((name) => join(dir, name))
    .filter((pkgDir) => existsSync(join(pkgDir, 'package.json')))
    .map((pkgDir) => ({ dir: pkgDir, file: join(pkgDir, 'package.json'), json: readJson(join(pkgDir, 'package.json')) }))
}

/** File name `npm pack` would give a package, e.g. pandacss-dev-2.6.0-solidv2.1.tgz */
export const tarballName = (name, version) => `${name.replace(/^@/, '').replace('/', '-')}-${version}.tgz`

export const releaseTag = (version) => `v${version}`

export const releaseUrl = (repo, version, name) =>
  `https://github.com/${repo}/releases/download/${releaseTag(version)}/${tarballName(name, version)}`
