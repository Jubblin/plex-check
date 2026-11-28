FROM alpine:3
RUN apk add --no-cache curl jq
COPY plex-check.sh /plex-check.sh
ENTRYPOINT ["/plex-check.sh"]
