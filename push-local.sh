#!/usr/bin/env bash

set -euo pipefail

LOCAL_BUILD_LABEL='com.webdevops.local-build=true'
GHCR_NAMESPACE='ghcr.io/weakbit'
DRY_RUN=0

usage() {
    echo "Usage: $0 [--dry-run]" >&2
}

if [ "$#" -gt 1 ] || { [ "$#" -eq 1 ] && [ "$1" != '--dry-run' ]; }; then
    usage
    exit 2
fi

if [ "$#" -eq 1 ]; then
    DRY_RUN=1
fi

image_rows=$(docker image ls \
    --filter "label=$LOCAL_BUILD_LABEL" \
    --filter 'reference=webdevops/*' \
    --format '{{.ID}} {{.Repository}} {{.Tag}}') || {
    echo 'Failed to list labeled local images' >&2
    exit 1
}

if [ -z "$image_rows" ]; then
    echo 'No labeled webdevops images found.'
    exit 0
fi

declare -A IMAGE_ID_BY_SOURCE_REF=()

while read -r image_id repository tag; do
    [ -n "$image_id" ] || continue
    [ "$tag" != '<none>' ] || continue
    [ "$tag" != 'latest' ] || continue
    [[ "$repository" == webdevops/* ]] || continue

    source_ref="$repository:$tag"
    IMAGE_ID_BY_SOURCE_REF[$source_ref]=$image_id
done <<< "$image_rows"

if [ "${#IMAGE_ID_BY_SOURCE_REF[@]}" -eq 0 ]; then
    echo 'No eligible tagged labeled webdevops images found (latest is excluded).'
    exit 0
fi

mapfile -t source_refs < <(printf '%s\n' "${!IMAGE_ID_BY_SOURCE_REF[@]}" | sort)
for source_ref in "${source_refs[@]}"; do
    image_id=${IMAGE_ID_BY_SOURCE_REF[$source_ref]}
    target_ref="$GHCR_NAMESPACE/$source_ref"

    printf '%s -> %s\n' "$source_ref" "$target_ref"
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '  docker image tag %q %q\n' "$image_id" "$target_ref"
        printf '  docker image push %q\n' "$target_ref"
        continue
    fi

    docker image tag "$image_id" "$target_ref"
    docker image push "$target_ref"
done
