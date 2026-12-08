#!/usr/bin/env bash
# Usage: scripts/fork-release/verify.sh <@pandacss/dev tarball URL> <scratch dir>
# FORK_VERIFY_PNPM picks the pnpm (default: pnpm@11.8.0).
# Installs the fork into an empty project by URL, runs
# `panda codegen` with jsxFramework 'solid-v2', and fails unless the generated
# jsx/ files import only from solid-js and @solidjs/web (plus relative paths).
set -euo pipefail
url=$1
dir=$2

rm -rf "$dir"
mkdir -p "$dir/src"
cd "$dir"

cat > package.json <<JSON
{
  "name": "panda-solid-v2-verify",
  "private": true,
  "type": "module",
  "packageManager": "${FORK_VERIFY_PNPM:-pnpm@11.8.0}",
  "devDependencies": {
    "@pandacss/dev": "$url"
  }
}
JSON

# The panda CLI's file watcher has a native install script that pnpm 11+ only runs when allowed.
cat > pnpm-workspace.yaml <<'YAML'
allowBuilds:
  '@parcel/watcher': true
YAML

cat > panda.config.ts <<'TS'
import { defineConfig } from '@pandacss/dev'

export default defineConfig({
  preflight: false,
  jsxFramework: 'solid-v2',
  include: ['./src/**/*.tsx'],
  outdir: 'styled-system',
})
TS

echo 'export const App = () => null' > src/app.tsx

pnpm install
echo "pnpm $(pnpm --version)"
echo "panda $(pnpm exec panda --version)"
pnpm exec panda codegen

echo '--- non-relative imports in styled-system/jsx ---'
specifiers=$(grep -rhoE "(from|import)[[:space:]]*['\"][^'\"]+['\"]" styled-system/jsx \
  | sed -E "s/.*['\"]([^'\"]+)['\"]/\1/" | grep -v '^\.' | sort | uniq -c)
echo "$specifiers"

bad=$(echo "$specifiers" | awk '{print $2}' | grep -vxE 'solid-js|@solidjs/web' || true)
if [ -n "$bad" ]; then
  echo "FAIL: unexpected imports: $bad" >&2
  exit 1
fi
if ! echo "$specifiers" | grep -qw 'solid-js'; then
  echo 'FAIL: jsx/ does not import solid-js at all; was solid-v2 codegen used?' >&2
  exit 1
fi
echo 'OK: jsx/ imports only from solid-js and @solidjs/web'
