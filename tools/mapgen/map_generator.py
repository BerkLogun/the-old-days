#!/usr/bin/env python3
"""The Old Days real-world map generator.

	tools/mapgen/setup_env.sh                       # once: creates tools/mapgen/.venv
	tools/mapgen/.venv/bin/python tools/mapgen/map_generator.py build --config tools/mapgen/maps/buca_prototype.yaml

Commands (each takes --config):
	inspect    show the area, the cached inputs and what each stage has produced
	download   fetch OSM + DEM into tools/mapgen/cache/ (skipped when cached; --force refetches)
	process    clip, project, repair and normalise the cached data -> work/<map>/processed/
	generate   build 3D geometry, split into chunks       -> work/<map>/meshes/
	export     headless Blender -> GLB chunks + Godot scene -> generated_maps/<map>/ (atomic)
	validate   check the output, write report + previews  -> generated_maps/<map>/report.*
	build      all of the above in order (download uses the cache when present)
	clean      remove work/<map>/ (and --output / --cache too if asked)

Design and file formats: docs/mapgen/DESIGN.md. Usage: tools/mapgen/README.md.
"""

from __future__ import annotations

import argparse
import shutil
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from mapgen import common  # noqa: E402
from mapgen.common import StageError, log  # noqa: E402


def _stage(name: str, fn, *args, **kwargs):
	log.info("== %s ==", name)
	started = time.monotonic()
	result = fn(*args, **kwargs)
	log.info("== %s done in %.1f s ==", name, time.monotonic() - started)
	return result


def cmd_inspect(cfg, args) -> int:
	from mapgen import inspect_stage
	inspect_stage.run(cfg)
	return 0


def cmd_download(cfg, args) -> int:
	from mapgen import download
	_stage("download", download.run, cfg, force=args.force, offline=args.offline)
	return 0


def cmd_process(cfg, args) -> int:
	from mapgen import process
	_stage("process", process.run, cfg)
	return 0


def cmd_generate(cfg, args) -> int:
	from mapgen import generate
	_stage("generate", generate.run, cfg)
	return 0


def cmd_export(cfg, args) -> int:
	from mapgen import export
	_stage("export", export.run, cfg, godot_import=not args.no_godot_import)
	return 0


def cmd_validate(cfg, args) -> int:
	from mapgen import validate
	ok = _stage("validate", validate.run, cfg, godot=not args.no_godot)
	return 0 if ok else 1


def cmd_build(cfg, args) -> int:
	for step in (cmd_download, cmd_process, cmd_generate, cmd_export):
		code = step(cfg, args)
		if code:
			return code
	return cmd_validate(cfg, args)


def cmd_clean(cfg, args) -> int:
	targets = [common.map_work_dir(cfg.map_id)]
	if args.output:
		targets.append(common.map_output_dir(cfg.map_id))
	if args.cache:
		targets.append(common.CACHE_DIR)
	for t in targets:
		if t.exists():
			log.info("removing %s", t)
			shutil.rmtree(t)
	return 0


COMMANDS = {
	"inspect": cmd_inspect,
	"download": cmd_download,
	"process": cmd_process,
	"generate": cmd_generate,
	"export": cmd_export,
	"validate": cmd_validate,
	"build": cmd_build,
	"clean": cmd_clean,
}


def main(argv: list[str] | None = None) -> int:
	parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
	parser.add_argument("command", choices=COMMANDS)
	parser.add_argument("--config", required=True, help="map config YAML (tools/mapgen/maps/*.yaml)")
	parser.add_argument("-v", "--verbose", action="store_true")
	parser.add_argument("--force", action="store_true", help="download: refetch even when cached")
	parser.add_argument("--offline", action="store_true", help="download: never touch the network; fail if not cached")
	parser.add_argument("--no-godot-import", action="store_true", help="export: skip Godot's --import")
	parser.add_argument("--no-godot", action="store_true", help="validate: skip the headless Godot checks")
	parser.add_argument("--output", action="store_true", help="clean: also remove generated_maps/<map>/")
	parser.add_argument("--cache", action="store_true", help="clean: also remove the download cache (all maps)")
	args = parser.parse_args(argv)
	common.setup_logging(args.verbose)

	from mapgen import config as config_mod
	try:
		cfg = config_mod.load_config(Path(args.config))
		return COMMANDS[args.command](cfg, args)
	except StageError as e:
		log.error("%s", e)
		return 2


if __name__ == "__main__":
	sys.exit(main())
