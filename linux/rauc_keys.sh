#!/bin/bash
# Makes the RAUC development signing key and its certificate, once:
#   linux/keys/development.key.pem                        the private key (not in git: keys/ is ignored)
#   linux/br2-tz100/board/tz100_psu/rauc/keyring.pem      the self-signed certificate, the keyring RAUC on the card
#                                                         checks bundles against (in git, built into the image)
# A card accepts only bundles signed with the key of the certificate in its root filesystem; a new key means
# images built with the new certificate. For production, sign with a key kept off this machine (RAUC_KEY).
set -e
here="$(cd "$(dirname "$0")" && pwd)"
key="$here/keys/development.key.pem"
cert="$here/br2-tz100/board/tz100_psu/rauc/keyring.pem"
[ -e "$key" ] && { echo "$key exists: not replaced" >&2; exit 1; }
mkdir -p "$here/keys" "$(dirname "$cert")"
chmod 700 "$here/keys"
openssl req -x509 -newkey rsa:4096 -nodes -sha256 -days 36500 -keyout "$key" -out "$cert" \
    -subj "/O=tz100_ac_psu/CN=Tz100 card development update key"
chmod 600 "$key"
echo "key: $key"
echo "certificate: $cert"
