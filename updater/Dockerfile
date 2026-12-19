# Plain Alpine with only what the script uses. The official Docker image also holds add-ons it never calls.
FROM alpine:3.25

RUN apk upgrade --no-cache && apk add --no-cache bash jq curl docker-cli docker-cli-compose

COPY update.sh /app/update.sh
RUN chmod +x /app/update.sh

WORKDIR /app

ENTRYPOINT ["/app/update.sh"]
