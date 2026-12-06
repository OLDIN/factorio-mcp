"""Factorio 2.1 blueprint string encoder and basic layout templates."""

from __future__ import annotations

import base64
import json
import zlib
from typing import Any

# Factorio 2.1 version integer (2.0/2.1 compatible blueprint format)
FACTORIO_2_VERSION = 562949955911681

# Factorio 2.0/2.1 16-way direction values
DIR_MAP: dict[str, int] = {
    "north": 0,
    "n": 0,
    "east": 4,
    "e": 4,
    "south": 8,
    "s": 8,
    "west": 12,
    "w": 12,
}


def normalize_direction(direction: str | int | None) -> int:
    if direction is None:
        return 0
    if isinstance(direction, int):
        return direction % 16
    key = direction.strip().lower()
    if key not in DIR_MAP:
        raise ValueError(f"Unknown direction {direction!r}; use north/east/south/west or 0..15")
    return DIR_MAP[key]


def encode_blueprint(label: str, entities: list[dict[str, Any]], icon: str | None = None) -> str:
    """Validate and encode a list of Factorio entities into a '0eNq...' blueprint string."""
    if not entities:
        raise ValueError("entities list must not be empty")

    seen_coords: dict[tuple[float, float], str] = {}
    numbered: list[dict[str, Any]] = []
    for idx, raw in enumerate(entities, start=1):
        name = raw.get("name")
        if not isinstance(name, str) or not name.strip():
            raise ValueError(f"Entity #{idx} is missing a valid 'name'")
        pos = raw.get("position")
        if isinstance(pos, dict) and "x" in pos and "y" in pos:
            x, y = float(pos["x"]), float(pos["y"])
        elif "x" in raw and "y" in raw:
            x, y = float(raw["x"]), float(raw["y"])
        else:
            raise ValueError(f"Entity #{idx} ({name}) is missing x/y coordinates")

        coord = (round(x, 2), round(y, 2))
        if coord in seen_coords:
            raise ValueError(
                f"Coordinate collision at {coord}: '{name}' overlaps '{seen_coords[coord]}'"
            )
        seen_coords[coord] = name

        ent: dict[str, Any] = {
            "entity_number": idx,
            "name": name.strip(),
            "position": {"x": coord[0], "y": coord[1]},
        }
        if "direction" in raw and raw["direction"] is not None:
            d = normalize_direction(raw["direction"])
            if d != 0:
                ent["direction"] = d
        if raw.get("recipe"):
            ent["recipe"] = str(raw["recipe"]).strip()
        if raw.get("type"):
            ent["type"] = str(raw["type"]).strip()
        numbered.append(ent)

    icon_name = icon or numbered[0]["name"]
    payload = {
        "blueprint": {
            "item": "blueprint",
            "version": FACTORIO_2_VERSION,
            "label": label,
            "icons": [{"signal": {"name": icon_name}, "index": 1}],
            "entities": numbered,
        }
    }
    raw_json = json.dumps(payload, separators=(",", ":"), ensure_ascii=True).encode("utf-8")
    compressed = zlib.compress(raw_json, level=9)
    bp_str = "0" + base64.b64encode(compressed).decode("ascii")

    # Roundtrip sanity check
    decoded = json.loads(zlib.decompress(base64.b64decode(bp_str[1:])).decode("utf-8"))
    if len(decoded["blueprint"]["entities"]) != len(numbered):
        raise RuntimeError("Blueprint roundtrip verification failed")
    return bp_str


def build_smelting_column(
    pairs: int = 12,
    furnace: str = "steel-furnace",
    belt: str = "transport-belt",
    inserter: str = "inserter",
    pole: str = "medium-electric-pole",
) -> tuple[str, list[dict[str, Any]]]:
    """Generate a tileable smelting column (N pairs of furnaces, center output belt, outer input belts)."""
    pairs = max(1, min(pairs, 24))
    ents: list[dict[str, Any]] = []
    for i in range(pairs):
        y = i * 2
        # Left & right input belts (southbound = 8)
        ents.append({"name": belt, "x": -4.5, "y": y + 0.5, "direction": "south"})
        ents.append({"name": belt, "x": -4.5, "y": y + 1.5, "direction": "south"})
        ents.append({"name": belt, "x": 4.5, "y": y + 0.5, "direction": "south"})
        ents.append({"name": belt, "x": 4.5, "y": y + 1.5, "direction": "south"})
        # Input inserters (left picks west -> drops east=4; right picks east -> drops west=12)
        ents.append({"name": inserter, "x": -3.5, "y": y + 0.5, "direction": "west"})
        ents.append({"name": inserter, "x": 3.5, "y": y + 0.5, "direction": "east"})
        # 2x2 Furnaces centered at (-2, y+1) and (2, y+1)
        ents.append({"name": furnace, "x": -2.0, "y": y + 1.0})
        ents.append({"name": furnace, "x": 2.0, "y": y + 1.0})
        # Output inserters onto center belt (x=0.5)
        ents.append({"name": inserter, "x": -0.5, "y": y + 0.5, "direction": "west"})
        ents.append({"name": inserter, "x": 0.5, "y": y + 0.5, "direction": "east"})
        # Center output belt (northbound = 0)
        ents.append({"name": belt, "x": 0.0, "y": y + 0.5, "direction": "north"})
        ents.append({"name": belt, "x": 0.0, "y": y + 1.5, "direction": "north"})
        # Power poles every 3 pairs along outer gaps
        if i % 3 == 0:
            ents.append({"name": pole, "x": -3.5, "y": y + 1.5})
            ents.append({"name": pole, "x": 3.5, "y": y + 1.5})
    label = f"AI Smelting ({pairs * 2}x {furnace})"
    return encode_blueprint(label, ents, icon=furnace), ents


def build_boiler_steam_block(
    boilers: int = 4,
    belt: str = "transport-belt",
    inserter: str = "burner-inserter",
    pole: str = "small-electric-pole",
) -> tuple[str, list[dict[str, Any]]]:
    """Generate an exact 1:2 Boiler-to-Steam-Engine power block (1.8 MW per boiler)."""
    boilers = max(1, min(boilers, 20))
    ents: list[dict[str, Any]] = []
    for i in range(boilers):
        y = i * 3
        # Coal belt along x=-3.5 (southbound)
        for dy in (0.5, 1.5, 2.5):
            ents.append({"name": belt, "x": -3.5, "y": y + dy, "direction": "south"})
        # Inserter feeding boiler (picks from west -> drops east)
        ents.append({"name": inserter, "x": -2.5, "y": y + 1.5, "direction": "west"})
        # Boiler (2x3 rotated east=4 so steam exits east) centered at (-0.5, y+1.5)
        ents.append({"name": "boiler", "x": -0.5, "y": y + 1.5, "direction": "east"})
        # Two Steam Engines in line east of boiler (each 5x3 horizontal east=4)
        ents.append({"name": "steam-engine", "x": 3.0, "y": y + 1.5, "direction": "east"})
        ents.append({"name": "steam-engine", "x": 8.0, "y": y + 1.5, "direction": "east"})
        # Electric pole every 2 boilers
        if i % 2 == 0:
            ents.append({"name": pole, "x": 0.5, "y": y + 0.5})
            ents.append({"name": pole, "x": 5.5, "y": y + 0.5})
    mw = round(boilers * 1.8, 1)
    label = f"AI Power 1:2 ({boilers}B/{boilers * 2}SE - {mw} MW)"
    return encode_blueprint(label, ents, icon="steam-engine"), ents


def build_green_circuit_direct(
    blocks: int = 2,
    assembler: str = "assembling-machine-2",
    belt: str = "transport-belt",
    pole: str = "medium-electric-pole",
) -> tuple[str, list[dict[str, Any]]]:
    """Generate exact 3:2 direct-insertion Copper Cable -> Electronic Circuit blocks."""
    blocks = max(1, min(blocks, 8))
    ents: list[dict[str, Any]] = []
    for b in range(blocks):
        y0 = b * 10
        # 3 Copper Cable assemblers on left (x=-2.5), spaced 3 tiles vertically
        for k in range(3):
            yc = y0 + k * 3 + 1.5
            ents.append({"name": assembler, "x": -2.5, "y": yc, "recipe": "copper-cable"})
            # Copper input belt at x=-5.5 & inserter at x=-4.5
            ents.append({"name": "fast-inserter", "x": -4.5, "y": yc, "direction": "west"})
            for dy in (-1, 0, 1):
                ents.append({"name": belt, "x": -5.5, "y": yc + dy, "direction": "south"})
        # 2 Electronic Circuit assemblers on right (x=2.5), centered between cables
        for j, y_gc in enumerate((y0 + 2.5, y0 + 6.5)):
            ents.append({"name": assembler, "x": 2.5, "y": y_gc, "recipe": "electronic-circuit"})
            # Output inserter & belt at x=4.5 / x=5.5
            ents.append({"name": "fast-inserter", "x": 4.5, "y": y_gc, "direction": "west"})
        # Direct insertion cable -> circuit inserters at x=0.0
        for y_ins in (y0 + 1.5, y0 + 2.5, y0 + 4.5, y0 + 5.5, y0 + 7.5):
            ents.append({"name": "fast-inserter", "x": 0.0, "y": y_ins, "direction": "west"})
        # Iron input belt & circuit output belt along x=5.5 / x=6.5
        for dy in range(9):
            ents.append({"name": belt, "x": 5.5, "y": y0 + dy + 0.5, "direction": "south"})
        # Power poles
        ents.append({"name": pole, "x": 0.0, "y": y0 + 3.5})
        ents.append({"name": pole, "x": 0.0, "y": y0 + 8.5})
    label = f"AI Green Circuits 3:2 ({blocks} blocks)"
    return encode_blueprint(label, ents, icon="electronic-circuit"), ents
