#!/bin/sh
# Makes throwaway certificates for the fake box in <dir>, at test time, so that no private key
# lives in the repository: a test root, a box leaf signed by it (CN=TESTBOX0001, no SAN, as the
# real box's), a leaf of another box under the same root, and a leaf under another root.
set -eu
d=$1
cd "$d"
root() {
  openssl ecparam -name prime256v1 -genkey -noout -out "$1.key"
  openssl req -x509 -new -key "$1.key" -subj "/O=Test/CN=$1" -days 2 -out "$1.pem" \
    -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign 2>/dev/null
}
# leaf <name> <common name> <signing root>
leaf() {
  openssl ecparam -name prime256v1 -genkey -noout -out "$1.key"
  openssl req -new -key "$1.key" -subj "/O=Philips Hue/OU=HSB2/CN=$2" -out "$1.csr" 2>/dev/null
  openssl x509 -req -in "$1.csr" -CA "$3.pem" -CAkey "$3.key" -CAcreateserial -days 2 -out "$1.pem" 2>/dev/null
}
root root
root other-root
leaf box TESTBOX0001 root
leaf other-box TESTBOX9999 root
leaf foreign-box TESTBOX0001 other-root
