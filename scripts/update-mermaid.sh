#!/usr/bin/env bash
# Copies a release of Mermaid, which draws diagram artifacts, into the app,
# after checking the package against the integrity the npm registry records.
# Keep the version the web app pins.
# Usage: scripts/update-mermaid.sh <version>
set -euo pipefail

version="${1:?usage: scripts/update-mermaid.sh <version>}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="$root/TinfoilChat/Resources/Mermaid"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

metadata="$(curl --fail --silent --show-error "https://registry.npmjs.org/mermaid/$version")"
tarball="$(jq -r '.dist.tarball' <<<"$metadata")"
integrity="$(jq -r '.dist.integrity' <<<"$metadata")"
if [[ "$integrity" != sha512-* ]]; then
  echo "the registry records no sha512 integrity for mermaid $version" >&2
  exit 1
fi

curl --fail --silent --show-error --output "$work/mermaid.tgz" "$tarball"
actual="sha512-$(openssl dgst -sha512 -binary "$work/mermaid.tgz" | openssl base64 -A)"
if [[ "$actual" != "$integrity" ]]; then
  echo "mermaid $version does not match the integrity the registry records" >&2
  exit 1
fi

tar -xzf "$work/mermaid.tgz" -C "$work" package/dist/mermaid.min.js package/LICENSE
mkdir -p "$out"
cp "$work/package/dist/mermaid.min.js" "$out/mermaid.min.js"
cp "$work/package/LICENSE" "$out/Mermaid-LICENSE.txt"
echo "Copied mermaid $version"
