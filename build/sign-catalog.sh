#!/usr/bin/env bash
# Writes the signed app list that Silentwrap downloads: one line with the
# signature, then the catalog with the time it was published.
#
#   CATALOG_KEY=... build/sign-catalog.sh OUTPUT
set -euo pipefail

output=$1
root=$(dirname "$0")/..
: "${CATALOG_KEY:?Add the repository secret CATALOG_KEY first. See docs/rust.md.}"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
base64 --decode <<<"$CATALOG_KEY" >"$work/key.der"

# The last 32 bytes of this form are the key itself.
public=$(openssl pkey -inform DER -in "$work/key.der" -pubout -outform DER | tail -c 32 | base64)
if [[ $public != "$(tr -d '[:space:]' <"$root/catalog/public-key.txt")" ]]; then
    echo 'CATALOG_KEY and catalog/public-key.txt do not belong together.' >&2
    exit 1
fi

jq --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{schema, published: $now} + .' \
    "$root/catalog/catalog.json" >"$work/list.json"
openssl pkeyutl -sign -rawin -keyform DER -inkey "$work/key.der" -in "$work/list.json" -out "$work/signature"

mkdir -p "$(dirname "$output")"
{ base64 --wrap=0 "$work/signature"; echo; cat "$work/list.json"; } >"$output"
