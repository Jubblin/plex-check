FROM alpine:3@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e
# upgrade: pick up fixed zlib/openssl that the base image has not shipped yet
# hadolint ignore=DL3017,DL3018
RUN apk upgrade --no-cache \
 && apk add --no-cache curl jq \
 && adduser -D -u 10001 plex \
 && mkdir /prom && chown plex /prom   # named volumes inherit this owner on first use
COPY plex-check.sh /plex-check.sh
USER 10001
ENTRYPOINT ["/plex-check.sh"]
