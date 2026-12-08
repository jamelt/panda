# Panda with the `solid-v2` JSX framework

This fork publishes Panda 2.6.0 plus upstream PR [chakra-ui/panda#4126](https://github.com/chakra-ui/panda/pull/4126)
(`jsxFramework: 'solid-v2'`, JSX for Solid 2) as installable release tarballs. It does so until upstream ships a
release that includes it. The PR was merged into upstream `main` on 2026-12-08.

## The branch

`solid-v2` is the upstream tag `@pandacss/dev@2.6.0`, plus:

- the PR's two commits, cherry-picked with `-x` from `3971505a`:
  - `feat(codegen): add solid-v2 jsx framework`
  - `fix(codegen): make solid-v2 slot contexts work with SSR and transform`
- `scripts/build-fork-release.sh` and `scripts/fork-release/`, which build, pack, verify and publish a release;
- this file.

The PR is cherry-picked, not merged, because its branch is based on later upstream `main`.

## Releases

Each release `v2.6.0-solidv2.N` has one tarball per `@pandacss/*` package, plus `SHA256SUMS` and `manifest.json` (sha256
and sha512 integrity).

- **Tarballs are self-contained.** pnpm 11 and later refuse tarball-URL dependencies below the top level
  (`blockExoticSubdeps`). So each tarball bundles the `@pandacss/*` packages it needs as `bundleDependencies`, including
  the native compiler. Its third-party dependencies install from npm as usual.
- **Native compiler:** darwin-arm64, linux-arm64-musl and linux-x64-gnu (glibc 2.36 or later).
- **Not shipped:** `@pandacss/compiler-wasm` and the wasi build.
- **Use only full releases.** A pre-release is one the script has not finished verifying.

## Installing

```json
"devDependencies": {
  "@pandacss/dev": "https://github.com/jamelt/panda/releases/download/v2.6.0-solidv2.2/pandacss-dev-2.6.0-solidv2.2.tgz"
}
```

```ts
// panda.config.ts
export default defineConfig({ jsxFramework: 'solid-v2' /* … */ })
```

Other packages use the same URL pattern at the same version, for example `pandacss-preset-base-2.6.0-solidv2.2.tgz`.

With pnpm 11 or later, allow the CLI's file watcher to build:

```yaml
# pnpm-workspace.yaml
allowBuilds:
  '@parcel/watcher': true
```

pnpm records no integrity hash for URL tarballs, so check the download:

```bash
gh release download v2.6.0-solidv2.2 -R jamelt/panda -p 'pandacss-dev-*' -p SHA256SUMS
shasum -a 256 -c --ignore-missing SHA256SUMS
```

A published release's assets are never replaced; a fix ships as a new release.

## Rebuilding

The darwin binary has to be built on a Mac. The rest builds fastest on x86_64 Linux:

```bash
# on an arm64 Mac
scripts/build-fork-release.sh --version 2.6.0-solidv2.N --targets darwin-arm64 --native-only /tmp/darwin
# copy /tmp/darwin to the Linux machine, then there:
scripts/build-fork-release.sh --version 2.6.0-solidv2.N --prebuilt /tmp/darwin
```

On a Mac alone, `scripts/build-fork-release.sh` builds everything, with the Linux targets in arm64 Docker containers.
`--dry-run` stops after packing.

The script refuses to start if local `solid-v2` differs from the pushed branch. Then:

1. In a detached worktree, it builds the native compiler, or takes a `--prebuilt` binary:
   - darwin-arm64: local cargo on a Mac;
   - linux-x64-gnu: `napi build` in Docker (`rust:1.93-bookworm`) on x86_64 Linux;
   - linux-arm64-musl: cross-compiled with cargo-zigbuild on x86_64 Linux, or built in `rust:1.93-alpine` on an arm64
     Mac.
2. It builds the package JS and packs the self-contained tarballs.
3. It checks that no packed file contains the builder's home directory. Source paths in the binaries are remapped.
4. It publishes the release as a pre-release. On the build machine, it installs `@pandacss/dev` from its URL into an empty project and runs
   `panda codegen` with `solid-v2`. It checks that the generated `jsx/` imports only `solid-js` and `@solidjs/web`.
5. Only then does it mark the release latest.

`FORK_JOBS` caps the cores cargo and Docker use. `FORK_BUILD_DIR`, `FORK_CACHE` and `FORK_CARGO` override the defaults.

## Following upstream

- **New upstream release:** merge the release tag into `solid-v2`, run the Rust tests, push, and rebuild. The next
  version is picked from the existing `v<version>-solidv2.N` tags.
- **New PR commits:** cherry-pick them with `-x`.

## Retiring

When upstream publishes a `@pandacss/dev` release that includes `solid-v2`, switch to it from npm and archive this
fork.
