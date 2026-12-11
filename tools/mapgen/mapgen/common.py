"""Shared helpers for the map generator: paths, logging, JSON, atomic output, seeds.

Everything here is part of the contract between the pipeline stages (see
docs/mapgen/DESIGN.md). Keep it small and dependency-free (stdlib + numpy).
"""

from __future__ import annotations

import contextlib
import datetime as _dt
import hashlib
import json
import logging
import os
import shutil
import tempfile
from pathlib import Path
from typing import Any, Iterator

# tools/mapgen/
TOOL_ROOT = Path(__file__).resolve().parent.parent
# The Godot project root (res://).
PROJECT_ROOT = TOOL_ROOT.parent.parent
CACHE_DIR = TOOL_ROOT / "cache"          # downloaded source data, per source (gitignored)
WORK_DIR = TOOL_ROOT / "work"            # per-map intermediate stages (gitignored)
OUTPUT_ROOT = PROJECT_ROOT / "generated_maps"  # what Godot imports (res://generated_maps/<map_id>/)

GENERATOR_NAME = "olddays-mapgen"
GENERATOR_VERSION = "0.1.0"
# Sent to OSM/Overpass and other public services. Generic on purpose: no user data.
USER_AGENT = "olddays-mapgen/0.1 (+https://wiki.openstreetmap.org/wiki/Overpass_API)"

# Game materials the generator may assign. Every name must exist as
# res://assets/materials/<name>.tres (model_post_import.gd swaps by name).
MATERIALS = {
	"M_MapTerrain": "bare ground / dry grass between features (retro_world)",
	"M_MapAsphalt": "road surface (retro_world)",
	"M_MapSidewalk": "sidewalk pavers, pedestrian areas (retro_world)",
	"M_MapCurb": "kerb faces (retro_world)",
	"M_MapPath": "footways / park paths (retro_world)",
	"M_MapGrass": "parks, grass, gardens (retro_world)",
	"M_MapPlaza": "plazas, parking, hard public spaces (retro_world)",
	"M_MapRoof": "flat roofs (retro_world)",
	"M_MapFacade": "building walls, facade atlas with authored UVs (retro_model)",
	"M_MapTree": "tree trunk + canopy atlas (retro_model)",
	"M_MapFacadeFar": "far building LOD walls, storey bands per plaster colour (retro_model, geometry/lod.py)",
}

log = logging.getLogger("mapgen")


def setup_logging(verbose: bool = False) -> None:
	logging.basicConfig(
		level=logging.DEBUG if verbose else logging.INFO,
		format="%(asctime)s %(levelname).1s [%(name)s] %(message)s",
		datefmt="%H:%M:%S",
	)


def utc_now() -> str:
	"""ISO-8601 UTC timestamp, second precision."""
	return _dt.datetime.now(_dt.timezone.utc).replace(microsecond=0).isoformat()


def map_work_dir(map_id: str) -> Path:
	return WORK_DIR / map_id


def map_output_dir(map_id: str) -> Path:
	return OUTPUT_ROOT / map_id


def res_path(path: Path) -> str:
	"""res:// path for a file inside the Godot project."""
	return "res://" + Path(path).resolve().relative_to(PROJECT_ROOT).as_posix()


def write_json(path: Path, data: Any, *, indent: int | None = 1) -> None:
	"""Deterministic JSON (sorted keys) written atomically."""
	path = Path(path)
	path.parent.mkdir(parents=True, exist_ok=True)
	text = json.dumps(data, indent=indent, sort_keys=True, ensure_ascii=False, allow_nan=False)
	tmp = path.with_name(path.name + ".tmp")
	tmp.write_text(text + "\n", encoding="utf-8")
	os.replace(tmp, path)


def read_json(path: Path) -> Any:
	return json.loads(Path(path).read_text(encoding="utf-8"))


def file_sha256(path: Path) -> str:
	h = hashlib.sha256()
	with open(path, "rb") as f:
		for block in iter(lambda: f.read(1 << 20), b""):
			h.update(block)
	return h.hexdigest()


def stable_seed(*parts: Any) -> int:
	"""Deterministic 32-bit seed from any printable parts (never use hash())."""
	digest = hashlib.sha256("\x1f".join(str(p) for p in parts).encode("utf-8")).digest()
	return int.from_bytes(digest[:4], "little")


@contextlib.contextmanager
def atomic_dir(final: Path) -> Iterator[Path]:
	"""Build a directory in a temporary sibling and swap it in only on success.

	with atomic_dir(out) as tmp:
		... write everything into tmp ...
	If the block raises, `final` is untouched and the temporary is removed.
	On success the previous `final` (if any) is replaced in one rename.
	"""
	final = Path(final)
	final.parent.mkdir(parents=True, exist_ok=True)
	tmp = Path(tempfile.mkdtemp(prefix="." + final.name + ".tmp-", dir=final.parent))
	try:
		yield tmp
	except BaseException:
		shutil.rmtree(tmp, ignore_errors=True)
		raise
	old = None
	if final.exists():
		old = final.with_name("." + final.name + ".old-" + str(os.getpid()))
		os.replace(final, old)
	os.replace(tmp, final)
	if old is not None:
		shutil.rmtree(old, ignore_errors=True)


class StageError(RuntimeError):
	"""A stage could not complete; the message says why (shown without a traceback)."""
