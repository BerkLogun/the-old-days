"""preview.py: same view for both images, deterministic, colours where the features are."""

import sys
from pathlib import Path

import numpy as np
import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from fixtures.validate import build  # noqa: E402
from mapgen import preview, validate  # noqa: E402


@pytest.fixture(scope="module")
def data(tmp_path_factory):
	root = tmp_path_factory.mktemp("preview")
	p = build.build_all(root)
	return validate.MapData("synthetic", p["processed"], p["meshes"], p["out"], cfg=p["cfg"], project_root=p["project"])


def _px(view, x, y):
	cx, cy = view.px(x, y)
	return int(round(float(cx))), int(round(float(cy)))


def test_write_previews(data, tmp_path):
	files = preview.write_previews(data, tmp_path)
	assert sorted(files) == ["compare", "generated", "source"]
	from PIL import Image
	src, gen, cmp_ = (Image.open(files[k]) for k in ("source", "generated", "compare"))
	assert src.size == gen.size
	assert cmp_.width > 2 * src.width and cmp_.height > src.height


def test_previews_are_deterministic(data):
	view = preview.make_view(data)
	a = preview.render_source(data, view).tobytes()
	b = preview.render_source(data, view).tobytes()
	assert a == b
	assert preview.render_generated(data, view).tobytes() == preview.render_generated(data, view).tobytes()


def test_view_covers_area_plus_margin_north_up(data):
	view = preview.make_view(data)
	x0, y0, x1, y1 = data.area.bounds
	assert view.x0 == x0 - 40 and view.y1 == y1 + 40
	# north is up: a point further north has a smaller row
	assert view.px(0, 50)[1] < view.px(0, 0)[1]


def test_features_land_on_the_same_pixels(data):
	"""Building way/30 (-60..-35, -5..15, from levels) and the main road (y = -20) in both images."""
	view = preview.make_view(data)
	src = np.asarray(preview.render_source(data, view))
	gen = np.asarray(preview.render_generated(data, view))
	bx, by = _px(view, -47.5, 5.0)
	assert tuple(src[by, bx]) == preview.HEIGHT_COLOURS["levels"]
	r, g, b = (int(c) for c in gen[by, bx])
	assert r > g + 20 and r > b + 20          # lit roof colour (reddish)
	rx, ry = _px(view, 10.0, -20.0)   # off the chunk grid line x = 0
	assert tuple(src[ry, rx]) == preview.ROAD_COLOURS["secondary"]
	r, g, b = (int(c) for c in gen[ry, rx])
	assert max(r, g, b) < 120 and abs(r - b) < 25   # asphalt: dark grey
	# park (green) south of the road
	gx, gy = _px(view, -60.0, -45.0)
	r, g, b = (int(c) for c in gen[gy, gx])
	assert g > r and g > b


def test_source_only_and_meshes_only(tmp_path):
	root = tmp_path / "r"
	p = build.build_all(root)
	only_src = validate.MapData("synthetic", p["processed"], tmp_path / "none", tmp_path / "out", cfg=p["cfg"])
	files = preview.write_previews(only_src, tmp_path)
	assert sorted(files) == ["source"]
	only_mesh = validate.MapData("synthetic", tmp_path / "none", p["meshes"], tmp_path / "out", cfg=p["cfg"])
	files = preview.write_previews(only_mesh, tmp_path / "b")
	assert sorted(files) == ["generated"]
