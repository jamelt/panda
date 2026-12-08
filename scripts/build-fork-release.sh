#!/usr/bin/env bash
# Build, pack and publish this fork's solid-v2 release of Panda from a Mac, in one go.
# See FORK.md. Usage:
#
#   scripts/build-fork-release.sh [--ref solid-v2] [--version 2.6.0-solidv2.N]
#                         [--targets darwin-arm64,linux-arm64-musl,linux-x64-gnu]
#                         [--prebuilt <dir>] [--native-only <dir>] [--dry-run]
#
# - Builds in a detached worktree of --ref (default solid-v2, which must match the
#   fork's pushed branch), so this checkout is never touched.
# - On an arm64 Mac: darwin-arm64 with native cargo; the linux targets in arm64 Docker
#   containers (x64 cross-compiled). On x86_64 Linux: linux-x64-gnu natively and
#   linux-arm64-musl cross-compiled with cargo-zigbuild, both in Docker; darwin-arm64
#   must come from --prebuilt.
# - --native-only <dir> builds only the native binaries for --targets, copies them to
#   <dir> and stops. --prebuilt <dir> uses compiler.<target>.node files from <dir>
#   instead of building those targets. So: build darwin-arm64 on a Mac with
#   --native-only, then the rest, and the release, on Linux with --prebuilt.
# - FORK_JOBS caps the cores cargo and docker use (default: all). Source paths are remapped
#   so the native binaries carry no local paths, and the packed files are checked for them.
# - Publishes a GitHub Release `v<version>` on the fork as a pre-release, installs it
#   from its URLs in a scratch project, runs `panda codegen` with solid-v2, and only then
#   marks it a full release. --dry-run stops after packing.
set -euo pipefail

FORK_REPO=${FORK_REPO:-jamelt/panda}
FORK_URL=${FORK_URL:-https://github.com/$FORK_REPO.git}
WORK=${FORK_BUILD_DIR:-/tmp/panda-fork-build}
CACHE=${FORK_CACHE:-$HOME/.cache/panda-fork}
CARGO_BIN=${FORK_CARGO:-$(command -v cargo || true)}
CARGO_HOME_DIR=${CARGO_HOME:-$HOME/.cargo}
RUST_IMAGE_TAG=${FORK_RUST_IMAGE_TAG:-1.93}

ref=solid-v2
version=""
targets=darwin-arm64,linux-arm64-musl,linux-x64-gnu
dry_run=""
prebuilt=""
native_only=""
while [ $# -gt 0 ]; do
  case "$1" in
    --ref) ref=$2; shift 2 ;;
    --version) version=$2; shift 2 ;;
    --targets) targets=$2; shift 2 ;;
    --dry-run) dry_run=1; shift ;;
    --prebuilt) prebuilt=$(cd "$2" && pwd); shift 2 ;;
    --native-only) native_only=$(mkdir -p "$2" && cd "$2" && pwd); shift 2 ;;
    -h | --help) sed -n '2,26p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

say() { printf '\n== %s\n' "$*"; }
repo=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
sha=$(git -C "$repo" rev-parse --verify "$ref^{commit}")

if [ -z "$dry_run" ] && [ -z "$native_only" ]; then
  remote_sha=$(git ls-remote "$FORK_URL" "refs/heads/solid-v2" | cut -f1)
  if [ "$sha" != "$remote_sha" ]; then
    echo "$ref is $sha but $FORK_REPO solid-v2 is ${remote_sha:-missing}: push first (or use --dry-run)" >&2
    exit 1
  fi
fi

# --- worktree -------------------------------------------------------------------------
say "worktree $WORK at ${sha:0:12}"
mkdir -p "$(dirname "$WORK")" "$CACHE"
if git -C "$WORK" rev-parse --git-dir >/dev/null 2>&1; then
  git -C "$WORK" checkout -q --detach --force "$sha"
  git -C "$WORK" clean -q -fdx -e node_modules
else
  rm -rf "$WORK"
  git -C "$repo" worktree prune
  git -C "$repo" worktree add -q --detach "$WORK" "$sha"
fi
cd "$WORK"

if [ -z "$version" ]; then
  tags=$(gh release list -R "$FORK_REPO" --limit 500 --json tagName -q '.[].tagName' | grep '^v[0-9]' || true)
  # shellcheck disable=SC2086 # one tag per word
  version=$(node scripts/fork-release/next-version.mjs $tags)
fi
if gh release view "v$version" -R "$FORK_REPO" >/dev/null 2>&1; then
  echo "release v$version already exists on $FORK_REPO" >&2
  exit 1
fi
say "building $version from ${sha:0:12} for $targets"

# --- build settings -------------------------------------------------------------------
host="$(uname -s)-$(uname -m)"
jobs=${FORK_JOBS:-$(getconf _NPROCESSORS_ONLN)}
export CARGO_BUILD_JOBS=$jobs
docker_cpus=$(docker info --format '{{.NCPU}}' 2>/dev/null || echo "$jobs")
[ "$docker_cpus" -gt "$jobs" ] && docker_cpus=$jobs
say "on $host, using $jobs cores ($docker_cpus in docker)"

# Install without lifecycle scripts (some dev-only deps fail to build them), and keep pnpm
# from re-running a scripted install before each `pnpm exec`/`pnpm run`.
export pnpm_config_verify_deps_before_run=false npm_config_verify_deps_before_run=false
pnpm install --frozen-lockfile --ignore-scripts
node scripts/fork-release/set-version.mjs "$version"

# napi refuses to stage packages unless every configured target was built: configure only
# the ones this run ships (in the build worktree only).
node -e '
  const fs = require("fs"), file = "packages/compiler/package.json", pkg = JSON.parse(fs.readFileSync(file, "utf8"))
  const triples = { "darwin-arm64": "aarch64-apple-darwin", "linux-arm64-musl": "aarch64-unknown-linux-musl", "linux-x64-gnu": "x86_64-unknown-linux-gnu" }
  pkg.napi.targets = process.argv[1].split(",").map((t) => triples[t] ?? (() => { throw new Error("unsupported target " + t) })())
  fs.writeFileSync(file, JSON.stringify(pkg, null, 2) + "\n")' "$targets"

artifacts=packages/compiler/artifacts
docker_volumes=(-v panda-fork-cargo-registry:/usr/local/cargo/registry -v panda-fork-cargo-git:/usr/local/cargo/git)
rustflags='-C debuginfo=line-tables-only'
node_dir=$(dirname "$(dirname "$(command -v node)")")
cross_image="panda-fork-cross:$RUST_IMAGE_TAG"

# x86_64 Linux: one image with the x64 and arm64-musl targets, zig and cargo-zigbuild.
linux_x64_image() {
  docker image inspect "$cross_image" >/dev/null 2>&1 && return 0
  say "building $cross_image"
  docker build -q -t "$cross_image" - <<DOCKERFILE
FROM rust:$RUST_IMAGE_TAG-bookworm
RUN rustup target add aarch64-unknown-linux-musl \
 && curl -sSfL https://ziglang.org/download/0.13.0/zig-linux-x86_64-0.13.0.tar.xz | tar xJ -C /opt \
 && ln -s /opt/zig-linux-x86_64-0.13.0/zig /usr/local/bin/zig \
 && cargo install --locked cargo-zigbuild
DOCKERFILE
}
# Runs a shell script in the x86_64 Linux build image, with the worktree at /src and node on PATH.
in_linux_x64() {
  docker run --rm --cpus "$docker_cpus" "${docker_volumes[@]}" -v "$1:/target" \
    -v "$WORK:/src" -v "$node_dir:/opt/node:ro" -e PATH="/opt/node/bin:/usr/local/cargo/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
    -e CARGO_BUILD_JOBS="$docker_cpus" -e RUSTFLAGS="$2" -e OWNER="$(id -u):$(id -g)" \
    -w /src "$cross_image" sh -euc "export RUSTUP_TOOLCHAIN=\$(rustup default | cut -d' ' -f1); $3"
}

for target in ${targets//,/ }; do
  if [ -n "$prebuilt" ] && [ -f "$prebuilt/compiler.$target.node" ]; then
    say "$target (prebuilt)"
    cp "$prebuilt/compiler.$target.node" "$artifacts/"
    continue
  fi
  case "$target@$host" in
    darwin-arm64@Darwin-arm64)
      say "darwin-arm64 (native cargo)"
      # Remap local paths (cargo registry, worktree) and set a relative install name, so the
      # binary does not record where it was built.
      (cd packages/compiler && PATH="$(dirname "$CARGO_BIN"):$PATH" CARGO_TARGET_DIR="$CACHE/target-darwin" \
        RUSTFLAGS="--remap-path-prefix=$CARGO_HOME_DIR=/cargo --remap-path-prefix=$WORK=/src --remap-path-prefix=$CACHE=/build -C link-arg=-Wl,-install_name,@rpath/compiler.darwin-arm64.node" \
        pnpm exec napi build --platform --release --manifest-path crate/Cargo.toml --output-dir . \
        --js binding.cjs --dts native.d.ts)
      mv packages/compiler/compiler.darwin-arm64.node "$artifacts/"
      ;;
    linux-arm64-musl@Darwin-arm64)
      say "linux-arm64-musl (docker rust:$RUST_IMAGE_TAG-alpine)"
      docker run --rm --platform linux/arm64 --cpus "$docker_cpus" "${docker_volumes[@]}" \
        -v panda-fork-target-musl:/target -v "$WORK:/src:ro" -v "$WORK/$artifacts:/out" \
        -e CARGO_BUILD_JOBS="$docker_cpus" -e RUSTFLAGS="$rustflags -C target-feature=-crt-static" \
        -w /src "rust:$RUST_IMAGE_TAG-alpine" sh -euc '
          export RUSTUP_TOOLCHAIN=$(rustup default | cut -d" " -f1)
          apk add --no-cache musl-dev >/dev/null
          cargo build --release --locked -p compiler_napi --target-dir /target
          cp /target/release/libcompiler_napi.so /out/compiler.linux-arm64-musl.node'
      ;;
    linux-x64-gnu@Darwin-arm64)
      say "linux-x64-gnu (docker rust:$RUST_IMAGE_TAG-bookworm, cross from arm64)"
      docker run --rm --platform linux/arm64 --cpus "$docker_cpus" "${docker_volumes[@]}" \
        -v panda-fork-target-x64-gnu:/target -v "$WORK:/src:ro" -v "$WORK/$artifacts:/out" \
        -e CARGO_BUILD_JOBS="$docker_cpus" -e RUSTFLAGS="$rustflags" \
        -e CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER=x86_64-linux-gnu-gcc \
        -w /src "rust:$RUST_IMAGE_TAG-bookworm" sh -euc '
          export RUSTUP_TOOLCHAIN=$(rustup default | cut -d" " -f1)
          apt-get update -qq && apt-get install -y -qq gcc-x86-64-linux-gnu libc6-dev-amd64-cross >/dev/null
          rustup target add x86_64-unknown-linux-gnu >/dev/null
          cargo build --release --locked -p compiler_napi --target x86_64-unknown-linux-gnu --target-dir /target
          cp /target/x86_64-unknown-linux-gnu/release/libcompiler_napi.so /out/compiler.linux-x64-gnu.node'
      ;;
    linux-x64-gnu@Linux-x86_64)
      say "linux-x64-gnu (napi build in docker rust:$RUST_IMAGE_TAG-bookworm)"
      linux_x64_image
      in_linux_x64 panda-fork-target-x64-gnu "$rustflags" "
        cd packages/compiler
        CARGO_TARGET_DIR=/target node_modules/.bin/napi build --platform --release --target x86_64-unknown-linux-gnu \
          --manifest-path crate/Cargo.toml --output-dir . --js binding.cjs --dts native.d.ts
        mv compiler.linux-x64-gnu.node artifacts/
        chown \$OWNER binding.cjs native.d.ts artifacts/compiler.linux-x64-gnu.node"
      ;;
    linux-arm64-musl@Linux-x86_64)
      say "linux-arm64-musl (cargo-zigbuild in docker rust:$RUST_IMAGE_TAG-bookworm)"
      linux_x64_image
      in_linux_x64 panda-fork-target-musl-zig "$rustflags -C target-feature=-crt-static" "
        cargo zigbuild --release --locked -p compiler_napi --target aarch64-unknown-linux-musl --target-dir /target
        cp /target/aarch64-unknown-linux-musl/release/libcompiler_napi.so $artifacts/compiler.linux-arm64-musl.node
        chown \$OWNER $artifacts/compiler.linux-arm64-musl.node"
      ;;
    *) echo "cannot build $target on $host: pass it with --prebuilt" >&2; exit 2 ;;
  esac
done

if [ -n "$native_only" ]; then
  if leaks=$(grep -laF "$HOME" "$artifacts"/compiler.*.node); then
    echo "native binaries contain $HOME: $leaks" >&2
    exit 1
  fi
  cp "$artifacts"/compiler.*.node "$native_only/"
  say "native binaries in $native_only"
  ls -l "$native_only"
  exit 0
fi

if [ ! -f packages/compiler/binding.cjs ]; then
  # binding.cjs (the platform loader) comes from a napi build: darwin-arm64 on a Mac,
  # linux-x64-gnu on Linux.
  echo "binding.cjs missing: build darwin-arm64 (Mac) or linux-x64-gnu (Linux) here" >&2
  exit 1
fi

say "staging platform packages"
rm -f "$artifacts/compiler.wasm32-wasi.wasm" # tracked upstream; the fork does not ship wasi
(cd packages/compiler && pnpm exec napi create-npm-dirs --npm-dir npm >/dev/null &&
  pnpm exec napi artifacts --output-dir artifacts --npm-dir npm)
find packages/compiler/npm -name '*.node' | sort

say "building package JS"
pnpm --filter @pandacss/types build
pnpm --filter @pandacss/compiler-shared build
pnpm --filter @pandacss/config build
pnpm --filter @pandacss/compiler build:js
pnpm -r "--filter=./packages/**" "--filter=!@pandacss/types" "--filter=!@pandacss/compiler-shared" \
  "--filter=!@pandacss/config" "--filter=!@pandacss/compiler" "--filter=!@pandacss/compiler-wasm" build

out="$WORK/.fork-release/$version"
rm -rf "$out"
say "packing into $out"
FORK_BUILD_SHA=$sha node scripts/fork-release/pack.mjs "$FORK_REPO" "$out"
(cd "$out" && shasum -a 256 -c SHA256SUMS >/dev/null)

say "checking the packed files for local paths"
scan=$(mktemp -d)
for t in "$out"/*.tgz; do mkdir -p "$scan/$(basename "$t")" && tar xzf "$t" -C "$scan/$(basename "$t")"; done
if leaks=$(grep -rlaF "$HOME" "$scan"); then
  echo "packed files contain $HOME:" >&2
  echo "$leaks" | sed "s|$scan/||" >&2
  exit 1
fi
rm -rf "$scan"

if [ -n "$dry_run" ]; then
  say "dry run: not publishing. Tarballs: $out"
  exit 0
fi

say "publishing v$version (pre-release until verified)"
(cd "$out" && gh release create "v$version" -R "$FORK_REPO" --target "$sha" --prerelease \
  --title "Panda $version (solid-v2)" --notes-file release-notes.md \
  ./*.tgz SHA256SUMS manifest.json)

say "verifying install from the release URLs"
dev_url="https://github.com/$FORK_REPO/releases/download/v$version/pandacss-dev-$version.tgz"
bash scripts/fork-release/verify.sh "$dev_url" "/tmp/panda-fork-verify-$version"

gh release edit "v$version" -R "$FORK_REPO" --prerelease=false --latest >/dev/null
say "published and verified: v$version"
echo "\"@pandacss/dev\": \"$dev_url\""
