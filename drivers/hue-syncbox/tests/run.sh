#!/bin/sh
# Runs the Lua tests in Docker (no Lua needed on the host): the unit tests, then the HTTPS client
# against a fake box, over real TLS with throwaway certificates made for the run.
# Usage: ST_LUA_LIBS=<path to lua_libs-api_vXX> drivers/hue-syncbox/tests/run.sh
set -eu
: "${ST_LUA_LIBS:?set ST_LUA_LIBS to the SmartThings Lua libs directory}"
repo=$(cd "$(dirname "$0")/../../.." && pwd)
MSYS_NO_PATHCONV=1 docker run --rm \
  -v "$repo:/repo" -v "$ST_LUA_LIBS:/libs:ro" -e ST_LUA_LIBS=/libs \
  alpine:3.20 sh -c 'apk add -q lua5.3 lua5.3-socket lua5.3-sec openssl && cd /repo/drivers/hue-syncbox \
    && lua5.3 -e "assert(loadfile([[src/init.lua]]))" \
    && lua5.3 tests/run.lua \
    && certs=$(mktemp -d) && sh tests/make_certs.sh "$certs" \
    && port=14100 \
    && for mode in ok unauthorized chunked badchunk wrongroot wrongcn hang pair pairdrop pairtimeout paircancel refused; do \
         port=$((port + 1)); \
         lua5.3 tests/fake_box.lua "$mode" "$port" "$certs" & \
         lua5.3 tests/client_smoke.lua "$mode" "$port" "$certs" || exit 1; \
         kill $! 2>/dev/null || true; \
       done \
    && lua5.3 tests/client_smoke.lua down 14199 "$certs"'
