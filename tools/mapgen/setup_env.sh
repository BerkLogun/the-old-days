#!/usr/bin/env bash
# Creates tools/mapgen/.venv with the pinned geospatial libraries (needs uv or python3.12 + pip).
set -eu
cd "$(dirname "$0")"
if command -v uv >/dev/null; then
	uv venv --python 3.12 .venv
	uv pip install --python .venv/bin/python -r requirements.txt
else
	python3 -m venv .venv
	.venv/bin/pip install -r requirements.txt
fi
echo "Ready: tools/mapgen/.venv/bin/python tools/mapgen/map_generator.py --help"
