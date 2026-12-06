from __future__ import annotations
import base64, json, zlib
import pytest
from factorio_mcp.blueprints import build_boiler_steam_block, build_green_circuit_direct, build_smelting_column, encode_blueprint
from factorio_mcp.commands import ALLOWED_SUBS
from factorio_mcp.tools import extended

def test_extended_subcommands_whitelisted():
    assert {"evolution", "find_patches", "power_headroom", "circuits", "fluids", "bottleneck", "exec_summary"} <= ALLOWED_SUBS

def test_extended_tool_specs_registered():
    names = {s.name for s in extended.specs(None)}  # type: ignore[arg-type]
    assert names == {"evolution_status", "find_resource_patches", "power_headroom", "inspect_circuits", "inspect_fluid_networks", "trace_bottleneck", "base_executive_summary", "build_blueprint"}

def test_blueprint_templates_roundtrip():
    for bp, ents in (build_smelting_column(4), build_boiler_steam_block(2), build_green_circuit_direct(1)):
        data = json.loads(zlib.decompress(base64.b64decode(bp[1:])).decode("utf-8"))
        assert len(data["blueprint"]["entities"]) == len(ents)

def test_blueprint_rejects_overlap():
    with pytest.raises(ValueError, match="collision"):
        encode_blueprint("Overlap", [{"name": "pumpjack", "x": 0, "y": 0}, {"name": "pipe", "x": 0, "y": 0}])
