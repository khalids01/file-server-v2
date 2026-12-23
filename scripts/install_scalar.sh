#!/usr/bin/env bash
set -euo pipefail
version=1.88.0
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
output="$root/priv/static/scalar/$version"
[[ -f "$output/standalone.esm.js" ]] && exit 0
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
curl --fail --silent --show-error --location --max-time 120 "https://registry.npmjs.org/@scalar/api-reference/-/api-reference-$version.tgz" -o "$scratch/package.tgz"
expected='YCsuG/t1H2oHbbngjCa+cv1bXCMc4EHewQOEhrTSLnu7G4bZ3ZCaSCwbbwh0leqK2aE6NbNyF1fU8H3vwouPCg=='
actual=$(openssl dgst -sha512 -binary "$scratch/package.tgz" | openssl base64 -A)
[[ "$actual" == "$expected" ]] || { echo 'Scalar package integrity verification failed' >&2; exit 1; }
mkdir -p "$output"
tar -xzf "$scratch/package.tgz" --strip-components=3 -C "$output" package/dist/browser
