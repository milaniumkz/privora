#!/usr/bin/env bash
set -euo pipefail
umask 077
release="${1:?release directory expected}"
[[ "$release" =~ ^/opt/mclub/releases/[0-9a-f]{40}-[0-9]+-[0-9]+$ ]]
test ! -L /opt/mclub
test ! -L /opt/mclub/releases
test ! -L /opt/mclub/.env

tar -xzf "$release/mclub.tar.gz" -C "$release"
cd "$release/mclub/deploy"
if [[ -f "$release/production.env" ]]; then
  install -m 600 "$release/production.env" /opt/mclub/.env
  rm -- "$release/production.env"
elif [[ ! -e /opt/mclub/.env ]]; then
  for port in {18180..18189}; do
    if [[ -z "$(ss -Hln "sport = :$port")" ]]; then
      break
    fi
  done
  [[ -z "$(ss -Hln "sport = :$port")" ]]
  {
    printf 'NODE_ENV=production\nMCLUB_STAFF_LOGIN_DISABLED=1\nMCLUB_HTTP_PORT=%s\n' "$port"
    for name in PGPASSWORD MCLUB_EMAIL_CODE_KEY MCLUB_QR_KEY MCLUB_WHATSAPP_KEY MCLUB_PHONE_CODE_KEY MCLUB_KASPI_POS_KEY; do
      printf '%s=%s\n' "$name" "$(openssl rand -hex 32)"
    done
  } > /opt/mclub/.env
  touch /opt/mclub/seed-pilot
fi
install -m 600 /opt/mclub/.env .env
docker compose -p mclub config --quiet
docker compose -p mclub build api
docker compose -p mclub up -d --no-build --wait --wait-timeout 180

if [[ -f /opt/mclub/seed-pilot ]]; then
  if grep -qx 'MCLUB_STAFF_LOGIN_DISABLED=1' .env; then
    docker compose -p mclub exec -T postgres psql -U mclub -d mclub -v ON_ERROR_STOP=1 < ../server/sql/kaspi-pilot.sql
  fi
  rm -- /opt/mclub/seed-pilot
fi

address="$(docker compose -p mclub port api 8180)"
[[ "$address" =~ ^127\.0\.0\.1:([0-9]{1,5})$ ]]
port="${BASH_REMATCH[1]}"
curl --noproxy '*' -fsS "http://127.0.0.1:$port/health" | grep -Fx '{"status":"ok"}'
curl --noproxy '*' -fsS "http://127.0.0.1:$port/console/" -o /dev/null

command -v nginx >/dev/null
command -v certbot >/dev/null
test -d /etc/nginx/sites-available
test -d /etc/nginx/sites-enabled
app=mclub.89.126.192.185.sslip.io
admin=mclub-admin.89.126.192.185.sslip.io
target=/etc/nginx/sites-available/mclub-dedicated
link=/etc/nginx/sites-enabled/mclub-dedicated
acme=/opt/mclub/acme
if [[ -e "$target" || -L "$target" ]]; then
  [[ -f "$target" && ! -L "$target" ]]
  grep -qx '# Managed by M Club deployment' "$target"
else
  [[ ! -e "$link" && ! -L "$link" ]]
  if nginx -T 2>/dev/null | awk -v first="$app" -v second="$admin" '
    /server_name/ {gsub(/;/,""); for (i=1;i<=NF;i++) if ($i==first || $i==second) found=1}
    END {exit !found}
  '; then
    echo 'A requested hostname already has an existing nginx rule'
    exit 1
  fi
fi
if [[ -L "$link" ]]; then
  [[ "$(readlink -f "$link")" == "$target" ]]
else
  [[ ! -e "$link" ]]
fi

install -d -m 755 "$acme"
chmod 711 /opt/mclub
write_nginx() {
  local source="$1" previous="$release/mclub-nginx.previous" new_link=0
  if [[ -f "$target" ]]; then cp -- "$target" "$previous"; else rm -f -- "$previous"; fi
  install -m 644 "$source" "$target"
  if [[ ! -L "$link" ]]; then
    ln -s "$target" "$link"
    new_link=1
  fi
  if ! nginx -t || ! systemctl reload nginx; then
    if [[ "$new_link" == 1 ]]; then rm -- "$link"; fi
    if [[ -f "$previous" ]]; then
      install -m 644 "$previous" "$target"
    else
      rm -- "$target"
    fi
    nginx -t && systemctl reload nginx
    return 1
  fi
}

http_config="$release/mclub-http.conf"
cat > "$http_config" <<NGINX
# Managed by M Club deployment
server {
  listen 80;
  server_name $app $admin;
  location ^~ /.well-known/acme-challenge/ { root $acme; }
  location / { return 301 https://\$host\$request_uri; }
}
NGINX

for host in "$app" "$admin"; do
  if [[ ! -f "/etc/letsencrypt/live/$host/fullchain.pem" ]]; then
    if [[ ! -e "$target" ]]; then write_nginx "$http_config"; fi
    certbot certonly --webroot -w "$acme" --non-interactive --agree-tos --keep-until-expiring --cert-name "$host" -d "$host"
  fi
done

https_config="$release/mclub-https.conf"
cat "$http_config" > "$https_config"
cat >> "$https_config" <<NGINX
server {
  listen 443 ssl;
  server_name $app;
  ssl_certificate /etc/letsencrypt/live/$app/fullchain.pem;
  ssl_certificate_key /etc/letsencrypt/live/$app/privkey.pem;
  location = /console { return 302 https://$admin/; }
  location ^~ /console/ { return 302 https://$admin/; }
  client_max_body_size 13m;
  location ^~ /v1/admin/ { return 404; }
  location / {
    proxy_set_header Host \$host;
    proxy_set_header X-Forwarded-Proto https;
    proxy_pass http://127.0.0.1:$port;
  }
}
server {
  listen 443 ssl;
  server_name $admin;
  ssl_certificate /etc/letsencrypt/live/$admin/fullchain.pem;
  ssl_certificate_key /etc/letsencrypt/live/$admin/privkey.pem;
  client_max_body_size 13m;
  location = / { return 302 /console/; }
  location ~ ^/(console/|v1/|health$) {
    proxy_set_header Host \$host;
    proxy_set_header X-Forwarded-Proto https;
    proxy_pass http://127.0.0.1:$port;
  }
  location / { return 404; }
}
NGINX
write_nginx "$https_config"
curl --noproxy '*' --retry 7 --retry-all-errors --retry-delay 2 --max-time 8 --resolve "$app:443:127.0.0.1" -fsS "https://$app/health" | grep -Fx '{"status":"ok"}'
curl --noproxy '*' --retry 7 --retry-all-errors --retry-delay 2 --max-time 8 --resolve "$admin:443:127.0.0.1" -fsS "https://$admin/console/" -o /dev/null
if grep -qx 'MCLUB_STAFF_LOGIN_DISABLED=1' .env; then
  echo 'Published in catalog-only mode; staff login is disabled pending SMTP configuration'
fi
