#!/bin/sh
# Makes throwaway self-signed RSA certificates in <dir> at test time, so that no private key lives
# in the repository: the fake clock's, expired like the real one's, and another clock's for the
# pinning test.
set -eu
d=$1
cd "$d"
mkdir -p ca
: > ca/index.txt
cat > ca.cnf <<'CNF'
[ca]
default_ca = test
[test]
database = ca/index.txt
new_certs_dir = ca
serial = ca/serial
default_md = sha256
policy = any
[any]
commonName = supplied
CNF
for name in clock other-clock; do
  echo 01 > ca/serial
  openssl req -new -newkey rsa:2048 -nodes -keyout "$name.key" -out "$name.csr" -subj "/CN=lametric-test-$name" 2>/dev/null
  # Expired, as the real clock's certificate is: the driver must not care.
  openssl ca -batch -selfsign -config ca.cnf -keyfile "$name.key" -in "$name.csr" -out "$name.pem" \
    -startdate 20200101000000Z -enddate 20210101000000Z -notext 2>/dev/null
  : > ca/index.txt
done
