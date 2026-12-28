#!/bin/sh
set -eu
umask 077

ZT_HOME=/var/lib/zerotier-one
CONFIG=/app/config
DIST=/app/dist
UI=/app/ztncui/src

mkdir -p "$ZT_HOME" "$CONFIG" "$DIST" /app/ztncui

read_port() {
    file=$1
    fallback=$2
    if [ ! -s "$file" ]; then
        printf '%s\n' "$fallback" > "$file"
    fi
    value=$(cat "$file")
    case "$value" in
        ''|*[!0-9]*) echo "Invalid port in $file" >&2; exit 1 ;;
    esac
    if [ "${#value}" -gt 5 ] || [ "$value" -lt 1 ] || [ "$value" -gt 65535 ]; then
        echo "Invalid port in $file" >&2
        exit 1
    fi
    printf '%s' "$value"
}

ZT_PORT=$(read_port "$CONFIG/zerotier-one.port" "${ZT_PORT:-9994}")
API_PORT=$(read_port "$CONFIG/ztncui.port" "${API_PORT:-3443}")
FILE_SERVER_PORT=$(read_port "$CONFIG/file_server.port" "${FILE_SERVER_PORT:-3000}")
export FILE_SERVER_PORT

if [ ! -s "$ZT_HOME/authtoken.secret" ]; then
    openssl rand -hex 32 > "$ZT_HOME/authtoken.secret"
fi
chmod 600 "$ZT_HOME/authtoken.secret"

if [ ! -s "$ZT_HOME/identity.secret" ] && [ ! -s "$ZT_HOME/identity.public" ]; then
    if [ -e "$DIST/planet" ] || [ -d "$ZT_HOME/controller.d" ] ||
        [ -e "$ZT_HOME/previous.c25519" ] || [ -e "$ZT_HOME/current.c25519" ]; then
        echo 'Existing network data has no identity; restore identity files from backup.' >&2
        exit 1
    fi
    (cd "$ZT_HOME" && /usr/sbin/zerotier-idtool generate identity.secret identity.public)
elif [ ! -s "$ZT_HOME/identity.secret" ] || [ ! -s "$ZT_HOME/identity.public" ]; then
    echo 'Incomplete ZeroTier identity; restore both identity files from backup.' >&2
    exit 1
fi
chmod 600 "$ZT_HOME/identity.secret"

if [ -s "$DIST/planet" ] && { [ ! -s "$ZT_HOME/previous.c25519" ] || [ ! -s "$ZT_HOME/current.c25519" ]; }; then
    echo 'Existing planet has no World signing keys; restore them from backup.' >&2
    exit 1
fi

if [ ! -s "$DIST/planet" ] || ! find "$DIST" -maxdepth 1 -name '*.moon' -size +0c | grep -q .; then
    IP_ADDR4=${IP_ADDR4:-$(cat "$CONFIG/ip_addr4" 2>/dev/null || true)}
    IP_ADDR6=${IP_ADDR6:-$(cat "$CONFIG/ip_addr6" 2>/dev/null || true)}
    IP_ADDR4=${IP_ADDR4:-$(curl -4fsS --max-time 10 https://ipv4.icanhazip.com/ 2>/dev/null || true)}
    IP_ADDR6=${IP_ADDR6:-$(curl -6fsS --max-time 10 https://ipv6.icanhazip.com/ 2>/dev/null || true)}
    if [ -z "$IP_ADDR4" ] && [ -z "$IP_ADDR6" ]; then
        echo 'Set IP_ADDR4 or IP_ADDR6 to a reachable public address.' >&2
        exit 1
    fi
    printf '%s\n' "$IP_ADDR4" > "$CONFIG/ip_addr4"
    printf '%s\n' "$IP_ADDR6" > "$CONFIG/ip_addr6"

    (cd "$ZT_HOME" && /usr/sbin/zerotier-idtool initmoon identity.public > moon.json)
    endpoints=$(jq -cn --arg ip4 "$IP_ADDR4" --arg ip6 "$IP_ADDR6" --arg port "$ZT_PORT" \
        '[($ip4, $ip6) | select(length > 0) | . + "/" + $port]')
    (cd "$ZT_HOME" && jq --argjson endpoints "$endpoints" \
        '.roots[0].stableEndpoints = $endpoints' moon.json > moon.tmp && mv moon.tmp moon.json)
    (cd "$ZT_HOME" && /usr/sbin/zerotier-idtool genmoon moon.json)
    mkdir -p "$ZT_HOME/moons.d"
    cp "$ZT_HOME"/*.moon "$ZT_HOME/moons.d/"
    (cd "$ZT_HOME" && /usr/local/bin/mkworld > /dev/null)
    [ -s "$ZT_HOME/world.bin" ] || { echo 'planet generation failed' >&2; exit 1; }
    find "$ZT_HOME" -maxdepth 1 -name '*.moon' -size +0c | grep -q . || {
        echo 'moon generation failed' >&2; exit 1;
    }
    cp "$ZT_HOME"/*.moon "$DIST/"
    mv "$ZT_HOME/world.bin" "$DIST/planet"
fi

for key in "$ZT_HOME/previous.c25519" "$ZT_HOME/current.c25519"; do
    [ ! -f "$key" ] || chmod 600 "$key"
done

if [ ! -f "$UI/package.json" ] || [ ! -f "$UI/bin/www" ] || [ ! -d "$UI/node_modules" ]; then
    cp -R /bak/ztncui/. /app/ztncui/
fi
[ -f "$UI/package.json" ] && [ -f "$UI/bin/www" ] && [ -d "$UI/node_modules" ] || {
    echo 'ztncui files are incomplete' >&2; exit 1;
}
if ! node -e "require('$UI/node_modules/argon2')" >/dev/null 2>&1; then
    cp -R /bak/ztncui/src/node_modules/. "$UI/node_modules/"
    node -e "require('$UI/node_modules/argon2')"
fi

{
    printf 'HTTP_PORT=%s\n' "$API_PORT"
    printf 'NODE_ENV=production\n'
    printf 'HTTP_ALL_INTERFACES=true\n'
    printf 'ZT_ADDR=localhost:%s\n' "$ZT_PORT"
    printf 'ZT_TOKEN=%s\n' "$(cat "$ZT_HOME/authtoken.secret")"
} > "$UI/.env.tmp"
chmod 600 "$UI/.env.tmp"
mv "$UI/.env.tmp" "$UI/.env"

node /app/init_credentials.js

/usr/sbin/zerotier-one "-p$ZT_PORT" -d
node /app/http_server.js &
cd "$UI"
exec npm start
