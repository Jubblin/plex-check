FROM alpine:3@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc
# upgrade: pick up fixed zlib/openssl that the base image has not shipped yet
# hadolint ignore=DL3017,DL3018
RUN apk upgrade --no-cache \
 && apk add --no-cache curl jq \
 && adduser -D -u 10001 plex \
 && mkdir /prom && chown plex /prom   # named volumes inherit this owner on first use
COPY plex-check.sh /plex-check.sh
USER 10001
ENTRYPOINT ["/plex-check.sh"]
