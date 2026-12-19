# Minimal helper image for host binaries this Mac doesn't have:
#   dos2unix/unix2dos  (Aztec 4.3 source normalisation)
#   xz                 (src/fetch/native_upx)
# No wget: downloads go through fetch_get (src/fetch/_archive), which uses the platform's
# own curl.  Alpine's base image still ships busybox wget, which lacks the real -U/-O
# semantics, so an in-container wget must not be relied on.
# Only these packages -- keep it that way.
#
# Build (daemon must be running; the user starts it):
#   docker build -t host-tools <repo>/tools
#   docker build -t host-tools --build-arg ALPINE_VERSION=3.22 <repo>/tools
#
# Base tag is pinned so rebuilds are reproducible and the size stays predictable.
# Bump it (and re-run verify.sh) rather than switching back to :latest.
ARG ALPINE_VERSION=3.20
FROM alpine:${ALPINE_VERSION}
RUN apk add --no-cache dos2unix xz
