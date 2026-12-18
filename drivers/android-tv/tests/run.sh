#!/bin/sh
# Runs the Lua tests in Docker (no Lua needed on the host): the unit tests, a 1024-bit key and
# certificate checked by openssl, then the client against a fake TV over real TLS with
# throwaway certificates made for the run.
# Usage: ST_LUA_LIBS=<path to lua_libs-api_vXX> drivers/android-tv/tests/run.sh
set -eu
: "${ST_LUA_LIBS:?set ST_LUA_LIBS to the SmartThings Lua libs directory}"
repo=$(cd "$(dirname "$0")/../../.." && pwd)
MSYS_NO_PATHCONV=1 docker run --rm \
  -v "$repo:/repo" -v "$ST_LUA_LIBS:/libs:ro" -e ST_LUA_LIBS=/libs \
  alpine:3.20 sh -c 'apk add -q lua5.3 lua5.3-socket lua5.3-sec openssl && cd /repo/drivers/android-tv \
    && lua5.3 -e "assert(loadfile([[src/init.lua]]))" \
    && lua5.3 tests/run.lua \
    && keys=$(mktemp -d) && lua5.3 tests/rsa_check.lua 1024 "$keys" \
    && openssl rsa -check -noout -in "$keys/key.pem" \
    && openssl verify -CAfile "$keys/cert.pem" "$keys/cert.pem" \
    && [ "$(openssl x509 -in "$keys/cert.pem" -noout -modulus)" = "$(openssl rsa -in "$keys/key.pem" -noout -modulus)" ] \
    && certs=$(mktemp -d) && sh tests/make_certs.sh "$certs" \
    && port=14200 \
    && for mode in pair pair402 remote mismatch; do \
         port=$((port + 1)); \
         lua5.3 tests/fake_tv.lua "$mode" "$port" "$certs" & \
         lua5.3 tests/client_smoke.lua "$mode" "$port" "$certs" || exit 1; \
         kill $! 2>/dev/null || true; \
       done \
    && lua5.3 tests/client_smoke.lua down 14299 "$certs" \
    && lua5.3 tests/client_smoke.lua wake 0 "$certs"'
