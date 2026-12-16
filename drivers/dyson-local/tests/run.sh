#!/bin/sh
# Runs the Lua tests in Docker (no Lua needed on the host): the unit tests, then the connection
# smoke test against a fake broker (about 25 s).
# Usage: ST_LUA_LIBS=<path to lua_libs-api_vXX> drivers/dyson-local/tests/run.sh
set -eu
: "${ST_LUA_LIBS:?set ST_LUA_LIBS to the SmartThings Lua libs directory}"
repo=$(cd "$(dirname "$0")/../../.." && pwd)
MSYS_NO_PATHCONV=1 docker run --rm \
  -v "$repo:/repo" -v "$ST_LUA_LIBS:/libs:ro" -e ST_LUA_LIBS=/libs \
  alpine:3.20 sh -c 'apk add -q lua5.3 lua5.3-socket && cd /repo/drivers/dyson-local \
    && lua5.3 tests/run.lua \
    && lua5.3 tests/connection_smoke.lua ok 18831 \
    && lua5.3 tests/connection_smoke.lua badpw 18832 \
    && lua5.3 tests/connection_smoke.lua silent 18833 \
    && lua5.3 tests/connection_smoke.lua drop 18834'
