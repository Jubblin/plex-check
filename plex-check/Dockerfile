FROM alpine:3@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf
# upgrade: pick up fixed zlib/openssl that the base image has not shipped yet
# hadolint ignore=DL3017,DL3018
RUN apk upgrade --no-cache \
 && apk add --no-cache curl jq \
 && adduser -D -u 10001 plex \
 && mkdir /prom && chown plex /prom   # named volumes inherit this owner on first use
COPY plex-check.sh /plex-check.sh
USER 10001
ENTRYPOINT ["/plex-check.sh"]
