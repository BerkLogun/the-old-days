# The Old Days update server: nginx serving the release files (manifest,
# signature, package zips) from a read-only volume. No game code, no state,
# no secrets: everything it serves is public and signed.
# docs/UPDATE_SERVER.md has the deployment; docs/UPDATE_SYSTEM.md the layout.
#
#   docker build -t olddays-updates docker/update-server
#   docker run -p 8080:8080 -v /srv/olddays-updates:/srv/updates:ro olddays-updates
#
# The unprivileged nginx image (multi-arch, has linux/arm64) runs as uid 101
# and listens on 8080; the proxy in front (Traefik on Coolify) does HTTPS.
FROM nginxinc/nginx-unprivileged:stable-alpine

COPY nginx.conf /etc/nginx/conf.d/default.conf

EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=3s --retries=3 \
    CMD wget -q -O /dev/null http://127.0.0.1:8080/healthz || exit 1
