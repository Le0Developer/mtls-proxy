# syntax=docker/dockerfile:1
FROM nginx:stable-alpine
RUN apk add --no-cache openssl

COPY <<'NGINX' /nginx.conf.template
worker_processes 1;
pid /tmp/nginx.pid;
error_log stderr warn;

events {
    worker_connections 512;
}

http {
    access_log /dev/stdout;
    server_tokens off;
    client_body_temp_path /tmp/body;
    proxy_temp_path /tmp/proxy;
    fastcgi_temp_path /tmp/fastcgi;
    uwsgi_temp_path /tmp/uwsgi;
    scgi_temp_path /tmp/scgi;

    upstream origin {
        server YOUR_ORIGIN_IP:YOUR_ORIGIN_PORT;
        keepalive 8;
    }

    server {
        listen 8080 default_server;

        location / {
            proxy_pass https://origin;
            proxy_http_version 1.1;
            proxy_set_header Connection "";

            proxy_ssl_name ORIGIN_ID;
            proxy_ssl_trusted_certificate /tmp/mtls/ca.crt;
            proxy_ssl_verify on;
            proxy_ssl_certificate /tmp/mtls/client.crt;
            proxy_ssl_certificate_key /tmp/mtls/client.key;

            proxy_set_header Host $http_host;
            proxy_set_header X-Original-Host "";
            proxy_set_header Forwarded "";
            proxy_set_header X-Real-IP "";
            proxy_set_header Upstream "";
            proxy_set_header Upstream-Token "";
        }
    }
}
NGINX

COPY <<'START' /start.sh
#!/bin/sh
set -eu
umask 077

case "${ORIGIN_IP:?}" in
    *[!0-9a-fA-F:.]*) echo "Expected an IPv4 or unbracketed IPv6 address" >&2; exit 1 ;;
    *:*) upstream="[$ORIGIN_IP]" ;;
    *.*) upstream="$ORIGIN_IP" ;;
    *) echo "Invalid ORIGIN_IP" >&2; exit 1 ;;
esac

port=${ORIGIN_PORT:-443}
case "$port" in
    *[!0-9]*|??????*|0*) echo "Invalid ORIGIN_PORT" >&2; exit 1 ;;
esac
if [ "$port" -gt 65535 ]; then
    echo "Invalid ORIGIN_PORT" >&2
    exit 1
fi

mkdir -p /tmp/mtls
cd /tmp/mtls
printf '%s' "${CA_CRT_BASE64:?}" | base64 -d > ca.crt
printf '%s' "${CLIENT_CRT_BASE64:?}" | base64 -d > client.crt
printf '%s' "${CLIENT_KEY_BASE64:?}" | base64 -d > client.key
unset CA_CRT_BASE64 CLIENT_CRT_BASE64 CLIENT_KEY_BASE64

subject=$(openssl x509 -in ca.crt -noout -subject -nameopt RFC2253)
origin_id=${subject##*serialNumber=}
case "$origin_id" in
    *[!0-9a-fA-F]*|"") echo "Invalid CA identifier" >&2; exit 1 ;;
esac

sed "s/YOUR_ORIGIN_IP/$upstream/; s/YOUR_ORIGIN_PORT/$port/; s/ORIGIN_ID/$origin_id/" \
    /nginx.conf.template > nginx.conf
exec nginx -e stderr -c /tmp/mtls/nginx.conf -g 'daemon off;'
START

USER nginx
EXPOSE 8080
ENTRYPOINT ["/bin/sh", "/start.sh"]
