#!/usr/bin/env bash
# Checks a release the way a launcher will, before it is published (step 3;
# publish.sh runs it too). Uses only the PUBLIC key compiled into the
# launcher (launcher/core/release_key.gd), so it also catches a release
# signed with the wrong private key.
#
#   tools/release/verify_release.sh <channel dir>     e.g. build/release/0.6.0/publish/stable
#
# Checks: manifest.json.sig over the exact bytes of manifest.json; the
# manifest against schema 1 (fields, types, N.N.N versions, platform keys,
# sha256 format, channel = the directory's name); each package's signature
# over its canonical text; each package file's size and SHA-256. A package
# with an absolute https URL is looked up as packages/<file name>.
# Exits non-zero with a message on the first failure.
# OLDDAYS_PUBLIC_KEY=<pem file> replaces the launcher's key (tests only).
set -eu
. "$(dirname "$0")/common.sh"
cd "$OLDPWD"

[ $# -eq 1 ] || die "usage: verify_release.sh <channel dir>"
[ -f "$1/manifest.json" ] || die "no manifest.json in $1"
[ -f "$1/manifest.json.sig" ] || die "no manifest.json.sig in $1"
DIR="$(cd "$1" && pwd)"
fail() { die "$DIR: $*"; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
PUB="${OLDDAYS_PUBLIC_KEY:-}"
if [ -z "$PUB" ]; then
	PUB="$WORK/public.pem"
	sed -n '/-----BEGIN PUBLIC KEY-----/,/-----END PUBLIC KEY-----/p' \
		"$ROOT/launcher/core/release_key.gd" >"$PUB"
	[ -s "$PUB" ] || die "no public key in launcher/core/release_key.gd"
else
	echo "NOTE: verifying against $PUB, not the launcher's key"
fi

# A signature must be exactly as long as the key (384 bytes for RSA-3072):
# openssl tolerates trailing bytes, the launcher (mbedTLS) does not.
SIG_BYTES=$(($(openssl rsa -pubin -in "$PUB" -noout -modulus | sed 's/^Modulus=//' | tr -d '\n' | wc -c) / 2))
check_signature() { # signature file, signed file
	[ "$(size_of "$1")" = "$SIG_BYTES" ] && openssl dgst -sha256 -verify "$PUB" -signature "$1" "$2" >/dev/null 2>&1
}

# 1. The manifest signature, before anything in the manifest is read.
[ "$(size_of "$DIR/manifest.json")" -le 1048576 ] || fail "manifest.json is over 1 MiB"
check_signature "$DIR/manifest.json.sig" "$DIR/manifest.json" || fail "manifest.json.sig does not match manifest.json"

# 2. Schema. Prints one tab-separated line per package for step 3.
CHANNEL="$(basename "$DIR")" python3 - "$DIR/manifest.json" >"$WORK/packages.tsv" <<'EOF' || fail "manifest.json is not a valid schema 1 manifest"
import json, os, re, sys

def bad(msg):
	sys.exit("ERROR: manifest.json: " + msg)

def field(obj, name, kind, where=""):
	if name not in obj:
		bad("missing field %s%s" % (where, name))
	value = obj[name]
	# bool is an int in Python; never accept one for the other.
	if type(value) is not kind:
		bad("%s%s must be %s" % (where, name, kind.__name__))
	return value

SEMVER = re.compile(r"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$")
def semver(obj, name):
	value = field(obj, name, str)
	if not SEMVER.match(value):
		bad("%s is \"%s\", not N.N.N" % (name, value))
	return tuple(int(n) for n in value.split("."))

try:
	with open(sys.argv[1], encoding="utf-8") as f:
		m = json.load(f)
except ValueError as err:
	bad("not valid UTF-8 JSON (%s)" % err)
if type(m) is not dict:
	bad("not a JSON object")
if field(m, "schema_version", int) != 1:
	bad("schema_version must be 1")
if field(m, "game_id", str) != "the-old-days":
	bad("game_id must be the-old-days")
channel = field(m, "channel", str)
if channel not in ("stable", "beta", "dev"):
	bad("unknown channel \"%s\"" % channel)
if channel != os.environ["CHANNEL"]:
	bad("channel is \"%s\" but the directory is \"%s\"" % (channel, os.environ["CHANNEL"]))
version = semver(m, "version")
if not re.match(r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$", field(m, "release_date", str)):
	bad("release_date must look like 2026-12-10T00:00:00Z")
field(m, "release_notes", str)
field(m, "mandatory", bool)
semver(m, "min_launcher_version")
if semver(m, "min_game_version") > version:
	bad("min_game_version is above version: nobody could ever play")
if field(m, "network_protocol_version", int) < 1:
	bad("network_protocol_version must be 1 or more")
if "launcher_url" in m and not field(m, "launcher_url", str).startswith("https://"):
	bad("launcher_url must be https://")
packages = field(m, "packages", dict)
if not packages:
	bad("packages is empty")
for key, p in packages.items():
	where = "packages.%s." % key
	if key not in ("windows-x86_64", "macos-arm64", "linux-x86_64"):
		bad("unknown platform key \"%s\"" % key)
	if type(p) is not dict:
		bad("packages.%s must be an object" % key)
	if "%s-%s" % (field(p, "platform", str, where), field(p, "arch", str, where)) != key:
		bad(where + "platform/arch do not match the key")
	url = field(p, "url", str, where)
	if not re.match(r"^(https://[\w.-]+(:\d+)?/)?[\w.-]+(/[\w.-]+)*$", url) or ".." in url:
		bad(where + "url must be a plain relative path or an https:// URL")
	size = field(p, "size", int, where)
	if not 0 < size <= 2 << 30:
		bad(where + "size must be 1 .. 2 GiB")
	sha = field(p, "sha256", str, where)
	if not re.match(r"^[0-9a-f]{64}$", sha):
		bad(where + "sha256 must be 64 lowercase hex digits")
	sig = field(p, "signature", str, where)
	if not re.match(r"^[A-Za-z0-9+/]+={0,2}$", sig):
		bad(where + "signature must be base64")
	print("\t".join([key, p["platform"], p["arch"], url, str(size), sha, sig,
			m["channel"], m["version"]]))
EOF

# 3. Each package: signature over the canonical text, then the file itself.
while IFS=$'\t' read -r key platform arch url size sha sig channel version; do
	printf 'olddays-package-v1\nthe-old-days\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n' \
		"$channel" "$platform" "$arch" "$version" "$url" "$size" "$sha" >"$WORK/canonical.txt"
	echo "$sig" | openssl base64 -d -A >"$WORK/package.sig" 2>/dev/null || true
	check_signature "$WORK/package.sig" "$WORK/canonical.txt" || fail "$key: bad package signature"
	case "$url" in
	https://*) file="$DIR/packages/$(basename "$url")" ;;
	*) file="$DIR/$url" ;;
	esac
	[ -f "$file" ] || fail "$key: $url is not a file in the release ($file)"
	[ "$(size_of "$file")" = "$size" ] || fail "$key: $file is $(size_of "$file") bytes, manifest says $size"
	[ "$(sha256_of "$file")" = "$sha" ] || fail "$key: sha256 of $file does not match the manifest"
	echo "  ok $key: $(basename "$file"), $size bytes"
	VERSION="$version"
done <"$WORK/packages.tsv"
echo "Release OK: $DIR (version $VERSION)"
