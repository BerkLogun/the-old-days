# The Old Days dedicated server: the headless Linux ARM64 export in a small
# Debian image. Built on the developer's machine from an existing export
# (tools/build_server_image.sh), never on the VPS.
#
#   docker run -p 7777:7777/udp ghcr.io/<owner>/olddays-server:<version>
#
# Settings come from OLDDAYS_* environment variables (docs/DEDICATED_SERVER.md).
FROM debian:bookworm-slim

# No root inside: the server needs nothing but its UDP port.
RUN useradd --system --create-home --uid 10001 olddays

COPY --chmod=755 olddays-server.arm64 /srv/olddays-server
COPY --chmod=755 entrypoint.sh /srv/entrypoint.sh

ENV OLDDAYS_PORT=7777 \
    OLDDAYS_METRICS_INTERVAL=60 \
    OLDDAYS_STOP_FILE=/tmp/olddays.stop
EXPOSE 7777/udp
USER olddays
STOPSIGNAL SIGTERM
ENTRYPOINT ["/srv/entrypoint.sh"]
