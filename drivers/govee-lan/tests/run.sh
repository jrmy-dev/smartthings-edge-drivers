#!/bin/sh
# Runs the Lua tests in Docker (no Lua needed on the host): the unit tests, the UDP smoke test
# against a fake light, then the relay client against a fake relay.
# Usage: ST_LUA_LIBS=<path to lua_libs-api_vXX> drivers/govee-lan/tests/run.sh
set -eu
: "${ST_LUA_LIBS:?set ST_LUA_LIBS to the SmartThings Lua libs directory}"
repo=$(cd "$(dirname "$0")/../../.." && pwd)
MSYS_NO_PATHCONV=1 docker run --rm \
  -v "$repo:/repo" -v "$ST_LUA_LIBS:/libs:ro" -e ST_LUA_LIBS=/libs \
  alpine:3.20 sh -c 'apk add -q lua5.3 lua5.3-socket && cd /repo/drivers/govee-lan \
    && lua5.3 -e "assert(loadfile([[src/init.lua]]))" \
    && lua5.3 tests/run.lua \
    && lua5.3 tests/lan_smoke.lua send 14003 \
    && lua5.3 tests/relay_smoke.lua ok 14031 \
    && lua5.3 tests/relay_smoke.lua codes 14032 \
    && lua5.3 tests/relay_smoke.lua unauthorized 14033 \
    && lua5.3 tests/relay_smoke.lua down 14034 \
    && lua5.3 tests/relay_smoke.lua garbage 14035 \
    && lua5.3 tests/relay_smoke.lua encode 14036 \
    && lua5.3 tests/relay_smoke.lua invalid 14037 \
    && lua5.3 tests/relay_smoke.lua hang 14038'
