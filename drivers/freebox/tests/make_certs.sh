#!/bin/sh
# Makes throwaway certificates for the fake box in <dir>, at test time, so that no private key
# lives in the repository. Shaped like a real Freebox's: a root, an intermediate, and a leaf
# without key identifiers that names mafreebox.freebox.fr and the box's own fbxos.fr domain in
# its subjectAltName, served with the intermediate. Also a leaf for another name under the same
# root, and a leaf under another root.
set -eu
d=$1
cd "$d"
key() { openssl ecparam -name prime256v1 -genkey -noout -out "$1.key"; }
root() {
  key "$1"
  openssl req -x509 -new -key "$1.key" -subj "/O=Test/CN=$1" -days 2 -out "$1.pem" \
    -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign 2>/dev/null
}
# sign <name> <subject> <issuer> <extensions>
sign() {
  key "$1"
  openssl req -new -key "$1.key" -subj "$2" -out "$1.csr" 2>/dev/null
  printf '%s\n' "$4" > "$1.ext"
  openssl x509 -req -in "$1.csr" -CA "$3.pem" -CAkey "$3.key" -CAcreateserial -days 2 \
    -extfile "$1.ext" -out "$1.pem" 2>/dev/null
}
LEAF='basicConstraints=critical,CA:FALSE
subjectKeyIdentifier=none
authorityKeyIdentifier=none
extendedKeyUsage=serverAuth'
root root
root other-root
sign intermediate "/O=Test/CN=intermediate" root 'basicConstraints=critical,CA:TRUE
keyUsage=critical,keyCertSign'
sign box-leaf "/CN=example.fbxos.fr" intermediate "$LEAF
subjectAltName=DNS:example.fbxos.fr,DNS:mafreebox.freebox.fr,DNS:mafreebox6.freebox.fr"
cat box-leaf.pem intermediate.pem > box.pem
cp box-leaf.key box.key
sign other-leaf "/CN=other.example" intermediate "$LEAF
subjectAltName=DNS:other.example"
cat other-leaf.pem intermediate.pem > other-box.pem
cp other-leaf.key other-box.key
sign foreign-box "/CN=example.fbxos.fr" other-root "$LEAF
subjectAltName=DNS:mafreebox.freebox.fr"
