"""Extended read-only Factorio diagnostics, in-game GPS ping, and blueprint builder."""

from __future__ import annotations

from typing import Any

from ..blueprints import (
    build_boiler_steam_block,
    build_green_circuit_direct,
    build_smelting_column,
    encode_blueprint,
)
from ..bridge import ModBridge, normalize_lists, normalize_maps
from .common import call_mod, caller_args, point_args
from .registry import ToolSpec


def specs(bridge: ModBridge) -> list[ToolSpec]:
    async def evolution_status(
        gps: str | None = None,
        player: str | None = None,
    ) -> dict[str, Any]:
        args = {**caller_args(), **point_args(gps, player)}
        return await call_mod(bridge, "evolution", args)

    async def find_resource_patches(
        resource: str,
        gps: str | None = None,
        player: str | None = None,
        enemy_radius: float = 80.0,
        limit: int = 10,
    ) -> dict[str, Any]:
        args = {
            **caller_args(),
            **point_args(gps, player),
            "resource": resource,
            "enemy_radius": enemy_radius,
            "limit": limit,
        }
        result = await call_mod(bridge, "find_patches", args)
        return normalize_lists(result, ["patches"])


    async def power_headroom(
        gps: str | None = None,
        player: str | None = None,
    ) -> dict[str, Any]:
        args = {**caller_args(), **point_args(gps, player)}
        result = await call_mod(bridge, "power_headroom", args)
        normalize_maps(result, ["generators"])
        return normalize_lists(result, ["out_of_fuel_examples"])

    async def inspect_circuits(
        gps: str | None = None,
        player: str | None = None,
        radius: float = 32.0,
        limit: int = 20,
    ) -> dict[str, Any]:
        args = {**caller_args(), **point_args(gps, player), "radius": radius, "limit": limit}
        result = await call_mod(bridge, "circuits", args)
        return normalize_lists(result, ["networks", "connected_devices"])

    async def inspect_fluid_networks(
        gps: str | None = None,
        player: str | None = None,
        radius: float = 48.0,
        limit: int = 15,
    ) -> dict[str, Any]:
        args = {**caller_args(), **point_args(gps, player), "radius": radius, "limit": limit}
        result = await call_mod(bridge, "fluids", args)
        return normalize_lists(result, ["segments", "empty_storage_tanks"])

    async def trace_bottleneck(
        item: str,
        gps: str | None = None,
        player: str | None = None,
        limit: int = 10,
    ) -> dict[str, Any]:
        args = {**caller_args(), **point_args(gps, player), "item": item, "limit": limit}
        result = await call_mod(bridge, "bottleneck", args)
        normalize_maps(result, ["recipes", "status_counts"])
        return normalize_lists(result, ["problem_machines"])

    async def base_executive_summary(
        gps: str | None = None,
        player: str | None = None,
    ) -> dict[str, Any]:
        args = {**caller_args(), **point_args(gps, player)}
        return await call_mod(bridge, "exec_summary", args)



    async def build_blueprint(
        template: str = "custom",
        label: str = "AI Blueprint",
        entities: list[dict[str, Any]] | None = None,
        count: int = 4,
        tier: str | None = None,
        icon: str | None = None,
    ) -> dict[str, Any]:
        t = template.strip().lower()
        if t == "smelting_column":
            furnace = tier or "steel-furnace"
            bp, ents = build_smelting_column(pairs=count, furnace=furnace)
        elif t == "boiler_steam_1to2":
            bp, ents = build_boiler_steam_block(boilers=count)
        elif t == "green_circuit_direct":
            asm = tier or "assembling-machine-2"
            bp, ents = build_green_circuit_direct(blocks=count, assembler=asm)
        elif t == "custom":
            if not entities:
                raise ValueError("entities list is required when template='custom'")
            bp = encode_blueprint(label=label, entities=entities, icon=icon)
            ents = entities
        else:
            raise ValueError(
                f"Unknown template {template!r}. Use: smelting_column, boiler_steam_1to2, green_circuit_direct, or custom."
            )
        return {
            "template": t,
            "label": label,
            "entity_count": len(ents),
            "blueprint_string": bp,
            "usage": "Copy blueprint_string -> in Factorio press B -> Import string -> Ctrl+V",
        }

    return [
        ToolSpec(
            "evolution_status",
            "evolution",
            "Enemy evolution factor on a surface (total %, time/pollution/spawner breakdown, and biter tier hint).",
            evolution_status,
        ),
        ToolSpec(
            "find_resource_patches",
            "find_patches",
            "Find all explored patches of a resource across the whole surface (e.g. 'crude-oil', 'iron-ore'), "
            "sorted nearest first with [gps], distance, direction, yield/tiles, and nearby enemy count.",
            find_resource_patches,
        ),
        ToolSpec(
            "power_headroom",
            "power_headroom",
            "Total generator max capacity (kW), current output, headroom, utilization %, and boilers/reactors out of fuel.",
            power_headroom,
        ),
        ToolSpec(
            "inspect_circuits",
            "circuits",
            "Inspect active red/green circuit wire networks, live signals, and connected devices around a point.",
            inspect_circuits,
        ),
        ToolSpec(
            "inspect_fluid_networks",
            "fluids",
            "Inspect fluid segments around a point: fluid type, volume, capacity, fill %, temperature, and empty storage tanks.",
            inspect_fluid_networks,
        ),
        ToolSpec(
            "trace_bottleneck",
            "bottleneck",
            "Trace all machines producing a target item on the surface: status breakdown, 1m production vs consumption, "
            "and [gps] examples of starved/stalled machines with missing ingredients.",
            trace_bottleneck,
        ),
        ToolSpec(
            "base_executive_summary",
            "exec_summary",
            "One-shot executive briefing of the base: research progress, enemy evolution, power headroom, and top stalled machines.",
            base_executive_summary,
        ),
        ToolSpec(
            "build_blueprint",
            None,
            "Generate a validated, achievement-safe Factorio 2.1 Blueprint String (0eNq...) ready to import. "
            "Supports parametric templates ('smelting_column', 'boiler_steam_1to2', 'green_circuit_direct') or 'custom' entities.",
            build_blueprint,
        ),
    ]
