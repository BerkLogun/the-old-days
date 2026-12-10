#!/usr/bin/env bash
# Creates the release signing key (once) and embeds its public half in the
# launcher.
#
#   tools/release/keygen.sh
#
# Private key: ~/.olddays-release/signing_key.pem (RSA-3072, mode 600). It
# never goes in the repo. Back it up somewhere safe: launchers already handed
# out only trust this key, so losing it means every player needs a new
# launcher. Refuses to overwrite an existing key.
set -eu

KEY_DIR="${OLDDAYS_KEY_DIR:-$HOME/.olddays-release}"
KEY="$KEY_DIR/signing_key.pem"
OUT="$(cd "$(dirname "$0")/../.." && pwd)/launcher/core/release_key.gd"

if [ -e "$KEY" ]; then
	echo "Key already exists: $KEY (not overwriting)"
else
	mkdir -p "$KEY_DIR"
	chmod 700 "$KEY_DIR"
	(umask 077 && openssl genrsa -out "$KEY" 3072 2>/dev/null)
	echo "Created $KEY"
fi

{
	echo "## The release signing key's public half. Written by tools/release/keygen.sh."
	echo "## Everything the launcher installs must be signed by the matching private key."
	echo 'const PEM := """'
	openssl rsa -in "$KEY" -pubout 2>/dev/null
	echo '"""'
} >"$OUT"
echo "Wrote $OUT"
