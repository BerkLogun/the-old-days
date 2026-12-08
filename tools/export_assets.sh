#!/usr/bin/env bash
# Exports Blender sources to the game: validates each .blend, writes its .glb under
# assets/models/, then lets Godot import the results.
#
#   tools/export_assets.sh                          every .blend under assets/source/blender
#   tools/export_assets.sh path/to/Asset.blend ...  just these
#
# Set BLENDER / GODOT to use other binaries. See docs/ASSET_PIPELINE.md.
set -eu

BLENDER="${BLENDER:-$(command -v blender || echo /Applications/Blender.app/Contents/MacOS/Blender)}"
GODOT="${GODOT:-/Applications/Godot.app/Contents/MacOS/Godot}"
cd "$(dirname "$0")/.."

if [ $# -gt 0 ]; then
	files=("$@")
else
	files=()
	while IFS= read -r f; do files+=("$f"); done < <(find assets/source/blender -name '*.blend' | sort)
fi

failed=0
for blend in "${files[@]}"; do
	if log=$("$BLENDER" -b "$blend" --python-exit-code 1 --python assets/source/scripts/export_all.py 2>&1); then
		ok=1
	else
		ok=0
		failed=1
	fi
	echo "$log" | grep -E "^(  - |Exported|Not exported|[A-Za-z]+_[A-Za-z0-9_]+: [0-9]+ triangles|Error|Traceback)" || true
	[ "$ok" -eq 1 ] || echo "$log" | grep -A20 "Traceback" || true
done

echo "Importing into Godot..."
"$GODOT" --headless --path . --import >/dev/null 2>&1 || true
[ "$failed" -eq 0 ] || { echo "Some assets were not exported."; exit 1; }
echo "Done."
