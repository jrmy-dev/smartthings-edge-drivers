#!/bin/sh
# Makes throwaway RSA certificates in <dir> at test time, so that no private key lives in the
# repository: the fake TV's, the hub's, and another TV's for the pinning test.
set -eu
d=$1
cd "$d"
for name in tv hub other-tv; do
  openssl req -x509 -newkey rsa:2048 -nodes -keyout "$name.key" -out "$name.pem" -days 2 \
    -subj "/CN=atvremote\\/test\\/$name" 2>/dev/null
done
