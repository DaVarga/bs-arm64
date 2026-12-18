#!/bin/bash
# Run build.sh inside the Proton SDK image of the selected pin set: PROTONSDK_IMAGE from
# versions.env, or from proton/<tag>.env with BS_ARM64_PROTON=<tag> (the same selection build.sh
# makes). The image is pinned by digest. Needs rootful Docker (user in the docker group) on an
# aarch64 Linux host (the images are arm64), run from a regular clone (not a git worktree).
#
# Usage: ./sdk-build.sh [build.sh arguments]   e.g. ./sdk-build.sh, ./sdk-build.sh package
set -euo pipefail

ROOT=$(cd "$(dirname "$0")" && pwd)
source "$ROOT/versions.env"
if [ -n "${BS_ARM64_PROTON:-}" ] && [ "$BS_ARM64_PROTON" != "$PROTON_TAG" ]; then
    pins=$ROOT/proton/$BS_ARM64_PROTON.env
    [ -f "$pins" ] || { echo "no pins for $BS_ARM64_PROTON: $pins missing" >&2; exit 1; }
    grep -q '^PROTONSDK_IMAGE=' "$pins" ||
        { echo "$pins must set PROTONSDK_IMAGE (its Proton version's SDK image)" >&2; exit 1; }
    source "$pins"
fi
image=$PROTONSDK_IMAGE
if ! [[ $image =~ @sha256:[0-9a-f]{64}$ ]]; then
    echo "PROTONSDK_IMAGE must be pinned by digest (…@sha256:<64 hex>): $image" >&2
    exit 1
fi

tty=()
[ -t 0 ] && [ -t 1 ] && tty=(-it)

docker pull --quiet "$image" >/dev/null
# The checkout is mounted at the same path, so paths in build output stay the same. Runs as the
# calling user. ccache is off so that no object compiled outside this build, or in another image,
# can end up in the output.
exec docker run --rm --pull=never --init "${tty[@]}" \
    --user "$(id -u):$(id -g)" \
    --mount "type=bind,src=$ROOT,dst=$ROOT" -w "$ROOT" \
    -e HOME=/tmp -e CCACHE_DISABLE=1 -e TINI_KILL_PROCESS_GROUP=1 \
    -e BS_ARM64_SDK_IMAGE="$image" \
    -e BS_ARM64_PROTON -e BS_ARM64_VERSION -e BS_ARM64_REPO_URL -e STEAM_API_CFLAGS -e SOURCE_DATE_EPOCH \
    -e HTTP_PROXY -e HTTPS_PROXY -e NO_PROXY -e http_proxy -e https_proxy -e no_proxy \
    --entrypoint /bin/bash \
    "$image" ./build.sh "$@"
