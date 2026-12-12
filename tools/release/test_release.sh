#!/usr/bin/env bash
# Tests the release scripts with a throwaway key and small fake packages: no
# Godot export, no real key, no network, a few seconds.
#
#   tools/release/test_release.sh
#
# Covers make_manifest.sh -> verify_release.sh, the ways a release must fail
# to verify, and publish.sh (--local for real; the SSH path with stand-in
# ssh/scp/curl commands that work on a local directory). Everything happens
# in a temporary directory.
set -eu
cd "$(dirname "$0")"
TOOLS="$PWD"
TMP="$(mktemp -d)"
TMP="$(cd "$TMP" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT
PASSED=0

pass() { PASSED=$((PASSED + 1)); echo "ok   $1"; }
fail() { echo "FAIL $1"; [ ! -f "$TMP/out" ] || sed 's/^/     | /' "$TMP/out"; exit 1; }
# name, text the output must contain, command...: the command must FAIL.
expect_fail() {
	local name="$1" want="$2"
	shift 2
	if "$@" >"$TMP/out" 2>&1; then fail "$name (succeeded, should have failed)"; fi
	grep -q -- "$want" "$TMP/out" || fail "$name (failed, but not with \"$want\")"
	pass "$name"
}
expect_ok() {
	local name="$1"
	shift
	"$@" >"$TMP/out" 2>&1 || fail "$name"
	pass "$name"
}

# A throwaway key pair; the real key and the launcher's public key stay out of it.
openssl genrsa -out "$TMP/key.pem" 3072 2>/dev/null
openssl rsa -in "$TMP/key.pem" -pubout -out "$TMP/pub.pem" 2>/dev/null
export OLDDAYS_SIGNING_KEY="$TMP/key.pem" OLDDAYS_PUBLIC_KEY="$TMP/pub.pem"
unset OLDDAYS_KEY_DIR OLDDAYS_PROTOCOL_VERSION OLDDAYS_UPDATE_SSH OLDDAYS_UPDATE_PATH OLDDAYS_UPDATE_URL

# A fake release <dir>/stable of <version>; the package bytes depend on <seed>.
make_release() { # dir, version, seed, extra make_manifest arguments...
	local dir="$1/stable" version="$2" seed="$3"
	shift 3
	mkdir -p "$dir/packages"
	for key in windows-x86_64 macos-arm64 linux-x86_64; do
		{ echo "fake $key $version $seed"; head -c 3000 /dev/zero; } >"$dir/packages/TheOldDays-$version-$key.zip"
	done
	"$TOOLS/make_manifest.sh" --dir "$dir" --version "$version" --protocol 7 "$@"
}
# Changes the manifest with a line of Python (m is the manifest) and signs it again.
edit_manifest() { # channel dir, python statement
	python3 - "$1/manifest.json" "$2" <<'EOF'
import json, sys
m = json.load(open(sys.argv[1], encoding="utf-8"))
exec(sys.argv[2])
json.dump(m, open(sys.argv[1], "w", encoding="utf-8"), indent=2, ensure_ascii=False)
EOF
	openssl dgst -sha256 -sign "$TMP/key.pem" -out "$1/manifest.json.sig" "$1/manifest.json"
}
# A fresh copy of the good release to break.
copy() { rm -rf "$TMP/bad"; mkdir "$TMP/bad"; cp -R "$TMP/good/stable" "$TMP/bad/stable"; echo "$TMP/bad/stable"; }
verify() { "$TOOLS/verify_release.sh" "$@"; }

echo "== manifest generation and verification"
NOTES=$'Line one with "quotes" and a \\ backslash.\nSecond line: ğüşiöç.'
expect_ok "make_manifest.sh writes a release that verifies" \
	make_release "$TMP/good" 9.9.9 a --notes "$NOTES" --mandatory --min-game-version 9.0.0 \
	--launcher-url https://example.invalid/launcher
GOOD="$TMP/good/stable"
NOTES="$NOTES" python3 - "$GOOD/manifest.json" >"$TMP/out" 2>&1 <<'EOF' || fail "manifest content"
import json, os, re, sys
m = json.load(open(sys.argv[1], encoding="utf-8"))
p = m.pop("packages")
assert re.match(r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$", m.pop("release_date")), "release_date"
assert m == {"schema_version": 1, "game_id": "the-old-days", "channel": "stable", "version": "9.9.9",
		"release_notes": os.environ["NOTES"], "mandatory": True, "min_launcher_version": "1.0.0",
		"min_game_version": "9.0.0", "network_protocol_version": 7,
		"launcher_url": "https://example.invalid/launcher"}, m
assert sorted(p) == ["linux-x86_64", "macos-arm64", "windows-x86_64"], p
w = p["windows-x86_64"]
assert (w["platform"], w["arch"], w["url"]) == ("windows", "x86_64", "packages/TheOldDays-9.9.9-windows-x86_64.zip"), w
assert w["size"] == os.path.getsize(os.path.join(os.path.dirname(sys.argv[1]), w["url"])), w
EOF
pass "manifest has every contract field with the right values"
[ "$(wc -c <"$GOOD/manifest.json.sig" | tr -d ' ')" = 384 ] || fail "manifest.json.sig is not a raw RSA-3072 signature"
pass "manifest.json.sig is 384 raw bytes"
expect_ok "verify_release.sh accepts it again" verify "$GOOD"
expect_ok "a manifest with one platform verifies" eval \
	'd=$(copy) && rm "$d"/packages/*windows* "$d"/manifest.json* && "$TOOLS/make_manifest.sh" --dir "$d" --version 9.9.9 --protocol 7'
(unset OLDDAYS_PUBLIC_KEY; expect_fail "the launcher's real public key rejects the throwaway key" \
	"manifest.json.sig does not match" verify "$GOOD")
PASSED=$((PASSED + 1))
expect_fail "make_manifest.sh refuses a version that is not N.N.N" "not a version" \
	"$TOOLS/make_manifest.sh" --dir "$GOOD" --version 9.9 --protocol 7
expect_fail "make_manifest.sh fails without a signing key" "no signing key" \
	env OLDDAYS_SIGNING_KEY="$TMP/missing.pem" "$TOOLS/make_manifest.sh" --dir "$GOOD" --version 9.9.9 --protocol 7

echo "== releases that must not verify"
d=$(copy); sed -i '' 's/"mandatory": true/"mandatory": false/' "$d/manifest.json"
expect_fail "tampered manifest" "manifest.json.sig does not match" verify "$d"
d=$(copy); printf 'x' >>"$d/manifest.json.sig"
expect_fail "tampered manifest signature" "manifest.json.sig does not match" verify "$d"
d=$(copy); rm "$d/manifest.json.sig"
expect_fail "missing manifest signature" "no manifest.json.sig" verify "$d"
d=$(copy); printf 'FAKE' | dd of="$d/packages/TheOldDays-9.9.9-macos-arm64.zip" conv=notrunc 2>/dev/null
expect_fail "tampered package (same size)" "macos-arm64: sha256 of" verify "$d"
d=$(copy); printf 'x' >>"$d/packages/TheOldDays-9.9.9-windows-x86_64.zip"
expect_fail "package of the wrong size" "windows-x86_64: .* bytes, manifest says" verify "$d"
d=$(copy); rm "$d/packages/TheOldDays-9.9.9-windows-x86_64.zip"
expect_fail "missing package file" "is not a file in the release" verify "$d"
d=$(copy); edit_manifest "$d" 'p = m["packages"]; p["windows-x86_64"]["signature"] = p["macos-arm64"]["signature"]'
expect_fail "package signature from another package" "windows-x86_64: bad package signature" verify "$d"
d=$(copy); edit_manifest "$d" 'm["packages"]["macos-arm64"]["size"] += 1'
expect_fail "signed size changed in the manifest" "macos-arm64: bad package signature" verify "$d"
d=$(copy); edit_manifest "$d" 'm["packages"]["macos-arm64"]["signature"] = "AAAA"'
expect_fail "garbage package signature" "macos-arm64: bad package signature" verify "$d"
d=$(copy); edit_manifest "$d" 'del m["min_game_version"]'
expect_fail "missing field" "missing field min_game_version" verify "$d"
d=$(copy); edit_manifest "$d" 'del m["packages"]["macos-arm64"]["sha256"]'
expect_fail "missing package field" "missing field packages.macos-arm64.sha256" verify "$d"
d=$(copy); edit_manifest "$d" 'm["version"] = "9.9"'
expect_fail "version that is not N.N.N" "version is \"9.9\", not N.N.N" verify "$d"
d=$(copy); edit_manifest "$d" 'm["schema_version"] = 2'
expect_fail "schema_version 2" "schema_version must be 1" verify "$d"
d=$(copy); edit_manifest "$d" 'm["mandatory"] = "no"'
expect_fail "wrong type" "mandatory must be bool" verify "$d"
d=$(copy); edit_manifest "$d" 'm["packages"]["linux-arm64"] = m["packages"].pop("macos-arm64")'
expect_fail "unknown platform key" "unknown platform key" verify "$d"
d=$(copy); edit_manifest "$d" 'm["packages"]["macos-arm64"]["sha256"] = "ABC"'
expect_fail "sha256 in the wrong format" "sha256 must be 64 lowercase hex" verify "$d"
d=$(copy); edit_manifest "$d" 'm["packages"]["macos-arm64"]["url"] = "../stable/packages/TheOldDays-9.9.9-macos-arm64.zip"'
expect_fail "package URL with .." "url must be a plain relative path" verify "$d"
d=$(copy); edit_manifest "$d" 'm["min_game_version"] = "10.0.0"'
expect_fail "min_game_version above version" "min_game_version is above version" verify "$d"
d=$(copy); mv "$d" "$TMP/bad/beta"
expect_fail "manifest in another channel's directory" "channel is \"stable\" but the directory is \"beta\"" verify "$TMP/bad/beta"

echo "== publish.sh --local"
SRV="$TMP/srv"
d=$(copy); printf 'x' >>"$d/packages/TheOldDays-9.9.9-windows-x86_64.zip"
expect_fail "a release that does not verify is not published" "nothing was published" \
	"$TOOLS/publish.sh" --local "$SRV" "$d"
[ -z "$(ls -A "$SRV")" ] || fail "the failed publish left files behind"
pass "and it left the target empty"
expect_ok "first publish" "$TOOLS/publish.sh" --local "$SRV" "$GOOD"
diff -r "$GOOD" "$SRV/stable" >"$TMP/out" 2>&1 || fail "published tree differs from the release"
[ "$(cd "$SRV" && find . -type f | sort | tr '\n' ' ')" = "./stable/manifest.json ./stable/manifest.json.sig ./stable/packages/TheOldDays-9.9.9-linux-x86_64.zip ./stable/packages/TheOldDays-9.9.9-macos-arm64.zip ./stable/packages/TheOldDays-9.9.9-windows-x86_64.zip " ] ||
	fail "unexpected files in the target (temporary files left?)"
pass "published tree equals the release, no temporary files"
expect_ok "the published tree verifies" verify "$SRV/stable"
expect_ok "publishing the same release again is a no-op" "$TOOLS/publish.sh" --local "$SRV" "$GOOD"
grep -q "already published, identical" "$TMP/out" || fail "identical packages were uploaded again"
pass "identical packages are skipped"

make_release "$TMP/other" 9.9.9 b >/dev/null   # same version, different package bytes
expect_fail "a published package cannot be replaced" "packages are immutable" \
	"$TOOLS/publish.sh" --local "$SRV" "$TMP/other/stable"
diff -r "$GOOD" "$SRV/stable" >"$TMP/out" 2>&1 || fail "the refused publish changed the target"
pass "and the refused publish changed nothing"

make_release "$TMP/old" 9.9.8 a >/dev/null
expect_fail "an older version is refused" "newer than 9.9.8" "$TOOLS/publish.sh" --local "$SRV" "$TMP/old/stable"
make_release "$TMP/new" 9.10.0 a >/dev/null
expect_ok "a newer version is published (9.10.0 > 9.9.9)" "$TOOLS/publish.sh" --local "$SRV" "$TMP/new/stable"
cmp -s "$TMP/new/stable/manifest.json" "$SRV/stable/manifest.json" || fail "manifest was not replaced"
[ -f "$SRV/stable/packages/TheOldDays-9.9.9-macos-arm64.zip" ] || fail "the previous version's package is gone"
pass "the manifest is replaced and old packages stay"
expect_ok "rollback: the previous release with --allow-older" \
	"$TOOLS/publish.sh" --local "$SRV" --allow-older "$GOOD"
cmp -s "$GOOD/manifest.json" "$SRV/stable/manifest.json" || fail "rollback did not restore the manifest"
pass "rollback restored the previous manifest"

echo "== publish.sh over SSH (stand-in ssh, scp and curl; no host is contacted)"
BIN="$TMP/bin" LOG="$TMP/ssh.log" REMOTE="$TMP/remote"
mkdir -p "$BIN" "$REMOTE"
cat >"$BIN/ssh" <<EOF
#!/bin/sh
# ssh <host> <command>: run the command here.
echo "ssh \$2" >>"$LOG"
exec sh -c "\$2"
EOF
cat >"$BIN/scp" <<EOF
#!/bin/sh
# scp -q <file> <host>:<path>
echo "scp \$3" >>"$LOG"
exec cp "\$2" "\${3#*:}"
EOF
cat >"$BIN/curl" <<EOF
#!/bin/sh
# curl -fsS [-r 0-99] -o <out> https://updates.test/<path>: read from the "remote" directory.
range=""
[ "\$2" != -r ] || { range=1; shift 2; }   # leaves: x -o <out> <url>
echo "curl \$4" >>"$LOG"
src="$REMOTE/\${4#https://updates.test/}"
[ -f "\$src" ] || exit 22
if [ -n "\$range" ]; then head -c 100 "\$src" >"\$3"; else cp "\$src" "\$3"; fi
EOF
chmod +x "$BIN"/*
remote_publish() {
	PATH="$BIN:$PATH" OLDDAYS_UPDATE_SSH=nobody@updates.test OLDDAYS_UPDATE_PATH="$REMOTE" \
		OLDDAYS_UPDATE_URL=https://updates.test "$TOOLS/publish.sh" "$@"
}
expect_ok "publish over the stand-in SSH" remote_publish "$GOOD"
diff -r "$GOOD" "$REMOTE/stable" >"$TMP/out" 2>&1 || fail "published tree differs from the release"
pass "published tree equals the release"
# Upload order, from the log of ssh/scp/curl calls.
line() { grep -n -- "$1" "$LOG" | "${2:-head}" -1 | cut -d: -f1; }
[ "$(line 'mv .*/packages/' tail)" -lt "$(line 'scp .*manifest.json.sig.new')" ] || fail "manifest uploaded before the packages were in place"
[ "$(line 'scp .*manifest.json.sig.new')" -lt "$(line 'ssh .*mv .*manifest.json.sig.new')" ] || fail "manifest renamed before its upload"
grep -q 'mv [^&]*manifest.json.sig.new [^&]*manifest.json.sig && mv [^&]*manifest.json.new [^&]*manifest.json$' "$LOG" ||
	fail "signature and manifest are not renamed in one command, signature first"
[ "$(line 'ssh .*mv .*manifest.json.new')" -lt "$(line 'curl ')" ] || fail "read back before the manifest was renamed"
[ "$(grep -c '^curl ' "$LOG")" = 5 ] || fail "expected 5 read-back requests (manifest, signature, 3 packages)"
pass "order: packages, then signature + manifest renamed together, then read back"
expect_fail "over SSH too, a published package cannot be replaced" "packages are immutable" remote_publish "$TMP/other/stable"
expect_fail "a plain http update URL is refused" "is not https://" \
	env PATH="$BIN:$PATH" OLDDAYS_UPDATE_SSH=nobody@updates.test OLDDAYS_UPDATE_PATH="$REMOTE" \
	OLDDAYS_UPDATE_URL=http://updates.test "$TOOLS/publish.sh" "$GOOD"
expect_fail "without OLDDAYS_UPDATE_SSH there is no default host" "OLDDAYS_UPDATE_SSH" "$TOOLS/publish.sh" "$GOOD"

echo "All $PASSED release tests passed."
