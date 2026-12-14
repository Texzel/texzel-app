#!/usr/bin/env bash
# Makes the test certificates for the key check tests: a test CA and three leaf certificates for 127.0.0.1.
#   a        a valid leaf
#   b        a valid leaf with another key (the impostor)
#   expired  the key of leaf "a" again, in a certificate that ended in 2020
# Each leaf has a `.pin` file: base64url(SHA-256(SubjectPublicKeyInfo)) without padding, made with openssl alone, so the Dart code is checked against
# an independent computation. Run it from this folder: `bash make_fixtures.sh`. The files are test data only; the keys protect nothing.
set -euo pipefail
cd "$(dirname "$0")"

openssl ecparam -name prime256v1 -genkey -noout -out ca.key
openssl req -x509 -new -key ca.key -sha256 -days 36500 -subj "/CN=Texzel test CA" -out ca.pem \
  -addext "basicConstraints=critical,CA:TRUE,pathlen:0"

leaf() { # name, key file, extra x509 options
  local name="$1" key="$2"
  shift 2
  openssl req -new -key "$key" -subj "/CN=$name" -out "$name.csr"
  printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\nbasicConstraints=CA:FALSE\n' > "$name.ext"
  openssl x509 -req -in "$name.csr" -CA ca.pem -CAkey ca.key -CAcreateserial -sha256 -extfile "$name.ext" "$@" -out "$name.pem"
  openssl pkey -in "$key" -pubout -outform der | openssl dgst -sha256 -binary | openssl base64 -A | tr '+/' '-_' | tr -d '=' > "$name.pin"
  rm -f "$name.csr" "$name.ext"
}

openssl ecparam -name prime256v1 -genkey -noout -out a.key
openssl ecparam -name prime256v1 -genkey -noout -out b.key
leaf a a.key -days 36500
leaf b b.key -days 36500
cp a.key expired.key
leaf expired expired.key -not_before 20200101000000Z -not_after 20200102000000Z

rm -f ca.srl ca.key
ls
