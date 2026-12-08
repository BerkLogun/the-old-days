#!/usr/bin/env bash
# Builds the dedicated server's container image (linux/arm64) from the
# export, on this machine; the VPS only pulls it.
#
#   tools/build_server_image.sh          # export, build, tag olddays-server:<version>
#   tools/build_server_image.sh --push   # and push to $IMAGE (GitHub Container Registry)
#
# IMAGE defaults to ghcr.io/berklogun/olddays-server. Pushing needs
# `docker login ghcr.io` with a token that has write:packages.
# Set SKIP_EXPORT=1 to use the existing build/server export.
set -eu
cd "$(dirname "$0")/.."
IMAGE="${IMAGE:-ghcr.io/berklogun/olddays-server}"
VERSION=$(sed -n 's/^config\/version="\(.*\)"/\1/p' project.godot)
[ -n "$VERSION" ] || { echo "No config/version in project.godot"; exit 1; }

[ "${SKIP_EXPORT:-0}" = 1 ] || tools/export_server.sh

STAGE=build/image
rm -rf "$STAGE"; mkdir -p "$STAGE"
cp build/server/olddays-server.arm64 docker/server/Dockerfile docker/server/entrypoint.sh "$STAGE"/

TAGS=(-t "$IMAGE:$VERSION" -t "$IMAGE:latest")
if [ "${1:-}" = --push ]; then
	docker buildx build --platform linux/arm64 "${TAGS[@]}" --push "$STAGE"
else
	# Also the short local name the container test uses.
	docker buildx build --platform linux/arm64 "${TAGS[@]}" -t "olddays-server:$VERSION" --load "$STAGE"
fi
echo "Image: $IMAGE:$VERSION ($(git rev-parse --short HEAD))"
