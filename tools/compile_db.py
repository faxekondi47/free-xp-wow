#!/usr/bin/env python3
"""
FreeXP Offline Database Compiler for World of Warcraft: Forever (Patch 1.60.1).

Compiles curated JSON sources in tools/sources/ (and optional QuestieDB Forever
Lua/JSON imports) into validated, pre-indexed Lua tables in FreeXP/Data/.

Validations performed before emitting Lua:
  - Strict DAG check (no prerequisite cycles, no dangling prereq quest IDs)
  - Valid UiMapIDs against tools/sources/maps.json
  - Valid coordinates (0 <= x, y <= 100)
  - Valid hub, travel node, and dungeon goal cross-references
  - Valid enum values matching the FreeXP Lua schema contract
  - Lua syntax verification (via luac if available + built-in structural checker)
"""

from __future__ import annotations

import argparse
import json
import math
import re
import shutil
import subprocess
import sys
from collections import defaultdict
from pathlib import Path
from typing import Any


ROOT_DIR = Path(__file__).resolve().parent.parent
SOURCES_DIR = ROOT_DIR / "tools" / "sources"
OUTPUT_DIR = ROOT_DIR / "FreeXP" / "Data"

VALID_FACTIONS = {"A", "H", "B"}
VALID_CONTINENTS = {"EK", "Kalimdor", "Zephras"}
VALID_NODE_TYPES = {"fp", "boat", "zeppelin", "skyboat", "inn", "portal"}
VALID_EDGE_MODES = {"fp", "boat", "zeppelin", "skyboat", "walk"}
VALID_OBJ_TYPES = {"kill", "collect", "interact", "explore"}
VALID_GOAL_CATEGORIES = {"dungeon", "milestone", "class"}


class ValidationError(Exception):
    pass


def lua_escape(value: str) -> str:
    escaped = (
        value.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\n", "\\n")
        .replace("\r", "")
        .replace("\t", "\\t")
    )
    return f'"{escaped}"'


LUA_KEYWORDS = {
    "and", "break", "do", "else", "elseif", "end", "false", "for",
    "function", "if", "in", "local", "nil", "not", "or", "repeat",
    "return", "then", "true", "until", "while",
}


def lua_val(value: Any, indent: int = 0) -> str:
    if value is None:
        return "nil"
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, int):
        return str(value)
    if isinstance(value, float):
        if math.isfinite(value):
            formatted = f"{value:.2f}".rstrip("0").rstrip(".")
            return formatted if formatted else "0"
        raise ValidationError(f"Non-finite float encountered: {value}")
    if isinstance(value, str):
        return lua_escape(value)
    if isinstance(value, list):
        if not value:
            return "{}"
        if all(isinstance(v, (int, float, str, bool)) for v in value):
            return "{ " + ", ".join(lua_val(v) for v in value) + " }"
        pad = "  " * (indent + 1)
        close_pad = "  " * indent
        items = [f"{pad}{lua_val(v, indent + 1)}," for v in value]
        return "{\n" + "\n".join(items) + f"\n{close_pad}}}"
    if isinstance(value, dict):
        if not value:
            return "{}"
        pad = "  " * (indent + 1)
        close_pad = "  " * indent
        lines = []
        for k, v in value.items():
            if v is None:
                continue
            kstr = str(k)
            if isinstance(k, int):
                key_str = f"[{k}]"
            elif re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", kstr) and kstr not in LUA_KEYWORDS:
                key_str = kstr
            else:
                key_str = f"[{lua_escape(kstr)}]"
            lines.append(f"{pad}{key_str} = {lua_val(v, indent + 1)},")
        return "{\n" + "\n".join(lines) + f"\n{close_pad}}}"
    raise ValidationError(f"Unsupported type for Lua serialization: {type(value)}")


def check_coord(map_id: Any, x: Any, y: Any, valid_maps: set[int], ctx: str) -> None:
    if not isinstance(map_id, int) or map_id not in valid_maps:
        raise ValidationError(f"{ctx}: invalid mapId {map_id!r}")
    for axis_name, val in (("x", x), ("y", y)):
        if not isinstance(val, (int, float)) or not (0.0 <= float(val) <= 100.0):
            raise ValidationError(f"{ctx}: {axis_name}={val!r} out of bounds [0, 100]")


def load_json(path: Path) -> Any:
    with path.open("r", encoding="utf-8") as fh:
        return json.load(fh)


def ingest_questiedb_json(path: Path, existing_quests: dict[int, dict[str, Any]], hubs: dict[str, dict[str, Any]], valid_maps: set[int]) -> int:
    """
    Optional importer for QuestieDB Forever JSON exports.
    Curated quests always take precedence; imported quests are normalized to the
    FreeXP schema and assigned to the nearest level-appropriate hub on the same map.
    """
    raw = load_json(path)
    entries = raw.values() if isinstance(raw, dict) else raw
    added = 0
    for q in entries:
        qid = q.get("id")
        if not isinstance(qid, int) or qid in existing_quests:
            continue
        zone_map_id = q.get("zoneMapId")
        if zone_map_id not in valid_maps:
            continue
        hub_id = q.get("hubId")
        if hub_id not in hubs:
            matching_hubs = [h for h in hubs.values() if h["zoneMapId"] == zone_map_id]
            if not matching_hubs:
                continue
            hub_id = matching_hubs[0]["id"]
        q["hubId"] = hub_id
        q.setdefault("prereqs", [])
        q.setdefault("isDungeon", False)
        q.setdefault("isElite", False)
        q.setdefault("isGroup", False)
        q.setdefault("isHardcoreRisky", False)
        q.setdefault("faction", "B")
        existing_quests[qid] = q
        added += 1
    return added


def ingest_questiedb_lua(lua_path: Path) -> dict[int, dict[str, Any]]:
    """
    Lightweight parser for QuestieDB/data/Forever/foreverQuestDB.lua entries
    extracting quest ID, name, minLevel, level, and prereq lists when present.
    """
    text = lua_path.read_text(encoding="utf-8", errors="replace")
    parsed: dict[int, dict[str, Any]] = {}
    # Match lines like: [1234] = {"Quest Name", ...}
    pattern = re.compile(r"^\s*\[(\d+)\]\s*=\s*\{\s*\"((?:[^\"\\]|\\.)*)\"", re.MULTILINE)
    for match in pattern.finditer(text):
        qid = int(match.group(1))
        name = match.group(2).replace('\\"', '"')
        parsed[qid] = {"id": qid, "name": name}
    return parsed


def validate_dag(quests: dict[int, dict[str, Any]]) -> dict[int, int]:
    """
    Validates that quest prerequisites form a strict DAG with no cycles and no
    missing prerequisite IDs. Returns a map of questId -> topological depth.
    """
    state: dict[int, int] = {}  # 0=unvisited, 1=visiting, 2=visited
    depth: dict[int, int] = {}

    def dfs(qid: int, stack: list[int]) -> int:
        st = state.get(qid, 0)
        if st == 1:
            cycle_start = stack.index(qid)
            cycle_path = " -> ".join(str(x) for x in stack[cycle_start:] + [qid])
            raise ValidationError(f"Prerequisite cycle detected: {cycle_path}")
        if st == 2:
            return depth[qid]

        state[qid] = 1
        stack.append(qid)
        max_parent_depth = -1
        for pre in quests[qid].get("prereqs", []):
            if pre not in quests:
                raise ValidationError(
                    f"Quest {qid} ({quests[qid]['name']}) references missing prereq {pre}"
                )
            d = dfs(pre, stack)
            if d > max_parent_depth:
                max_parent_depth = d
        stack.pop()
        state[qid] = 2
        depth[qid] = max_parent_depth + 1
        return depth[qid]

    for qid in sorted(quests.keys()):
        if state.get(qid, 0) == 0:
            dfs(qid, [])
    return depth


def verify_lua_syntax(path: Path) -> None:
    """Verify Lua syntax via luac -p when available, plus balanced-delimiter check."""
    content = path.read_text(encoding="utf-8")

    # Built-in lexical balance check (strings, comments, braces, parens)
    brace_depth = 0
    paren_depth = 0
    bracket_depth = 0
    in_string = False
    escape = False
    i = 0
    n = len(content)
    while i < n:
        ch = content[i]
        if in_string:
            if escape:
                escape = False
            elif ch == "\\":
                escape = True
            elif ch == '"':
                in_string = False
            elif ch == "\n":
                raise ValidationError(f"{path.name}: unterminated string literal")
        else:
            if ch == "-" and i + 1 < n and content[i + 1] == "-":
                nl = content.find("\n", i)
                i = n if nl == -1 else nl
            elif ch == '"':
                in_string = True
            elif ch == "{":
                brace_depth += 1
            elif ch == "}":
                brace_depth -= 1
            elif ch == "(":
                paren_depth += 1
            elif ch == ")":
                paren_depth -= 1
            elif ch == "[":
                bracket_depth += 1
            elif ch == "]":
                bracket_depth -= 1
            if brace_depth < 0 or paren_depth < 0 or bracket_depth < 0:
                raise ValidationError(f"{path.name}: unmatched closing delimiter at offset {i}")
        i += 1

    if in_string or brace_depth != 0 or paren_depth != 0 or bracket_depth != 0:
        raise ValidationError(
            f"{path.name}: unbalanced delimiters (string={in_string}, {{}}={brace_depth}, ()={paren_depth}, []={bracket_depth})"
        )

    luac = shutil.which("luac") or shutil.which("luac5.1") or shutil.which("luac5.4")
    if luac:
        proc = subprocess.run([luac, "-p", str(path)], capture_output=True, text=True)
        if proc.returncode != 0:
            raise ValidationError(f"{path.name}: luac syntax error:\n{proc.stderr}")


def write_lua_file(path: Path, header_comment: str, body: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    full_text = (
        f"-- {header_comment}\n"
        "-- AUTO-GENERATED by tools/compile_db.py — DO NOT EDIT MANUALLY.\n"
        "local _, ns = ...\n"
        "ns.Data = ns.Data or {}\n\n"
        f"{body}\n"
    )
    path.write_text(full_text, encoding="utf-8")
    verify_lua_syntax(path)


def compile_database(questiedb_json: Path | None = None, questiedb_lua: Path | None = None) -> None:
    maps_raw = load_json(SOURCES_DIR / "maps.json")
    valid_maps: set[int] = {int(k) for k in maps_raw.keys()}

    travel_raw = load_json(SOURCES_DIR / "travel.json")
    hubs_raw = load_json(SOURCES_DIR / "hubs.json")
    goals_raw = load_json(SOURCES_DIR / "dungeon_goals.json")
    grind_raw = load_json(SOURCES_DIR / "grind_spots.json")

    # 1. Validate TravelData
    nodes_by_id: dict[str, dict[str, Any]] = {}
    for node in travel_raw["nodes"]:
        nid = node["id"]
        if nid in nodes_by_id:
            raise ValidationError(f"Duplicate travel node id: {nid}")
        if node["type"] not in VALID_NODE_TYPES:
            raise ValidationError(f"Travel node {nid}: invalid type {node['type']!r}")
        if node["faction"] not in VALID_FACTIONS:
            raise ValidationError(f"Travel node {nid}: invalid faction {node['faction']!r}")
        check_coord(node["mapId"], node["x"], node["y"], valid_maps, f"Travel node {nid}")
        nodes_by_id[nid] = node

    edges: list[dict[str, Any]] = []
    for idx, edge in enumerate(travel_raw["edges"]):
        if edge["from"] not in nodes_by_id:
            raise ValidationError(f"Travel edge #{idx}: unknown 'from' node {edge['from']!r}")
        if edge["to"] not in nodes_by_id:
            raise ValidationError(f"Travel edge #{idx}: unknown 'to' node {edge['to']!r}")
        if edge["mode"] not in VALID_EDGE_MODES:
            raise ValidationError(f"Travel edge #{idx}: invalid mode {edge['mode']!r}")
        if edge["faction"] not in VALID_FACTIONS:
            raise ValidationError(f"Travel edge #{idx}: invalid faction {edge['faction']!r}")
        if not isinstance(edge["timeSec"], (int, float)) or edge["timeSec"] <= 0:
            raise ValidationError(f"Travel edge #{idx}: invalid timeSec {edge['timeSec']!r}")
        if not isinstance(edge["requiresFP"], bool):
            raise ValidationError(f"Travel edge #{idx}: requiresFP must be bool")
        edges.append(edge)

    # 2. Validate Hubs
    hubs_by_id: dict[str, dict[str, Any]] = {}
    for hub in hubs_raw:
        hid = hub["id"]
        if hid in hubs_by_id:
            raise ValidationError(f"Duplicate hub id: {hid}")
        if hub["continent"] not in VALID_CONTINENTS:
            raise ValidationError(f"Hub {hid}: invalid continent {hub['continent']!r}")
        if hub["faction"] not in VALID_FACTIONS:
            raise ValidationError(f"Hub {hid}: invalid faction {hub['faction']!r}")
        check_coord(hub["zoneMapId"], hub["x"], hub["y"], valid_maps, f"Hub {hid}")
        if "fpNodeId" in hub and hub["fpNodeId"] is not None:
            if hub["fpNodeId"] not in nodes_by_id:
                raise ValidationError(f"Hub {hid}: unknown fpNodeId {hub['fpNodeId']!r}")
        if "innNodeId" in hub and hub["innNodeId"] is not None:
            if hub["innNodeId"] not in nodes_by_id:
                raise ValidationError(f"Hub {hid}: unknown innNodeId {hub['innNodeId']!r}")
        hub["questIds"] = []
        hubs_by_id[hid] = hub

    # 3. Validate DungeonGoals
    goals_by_key: dict[str, dict[str, Any]] = {}
    for goal in goals_raw:
        gkey = goal["key"]
        if gkey in goals_by_key:
            raise ValidationError(f"Duplicate dungeon goal key: {gkey}")
        if goal["category"] not in VALID_GOAL_CATEGORIES:
            raise ValidationError(f"Goal {gkey}: invalid category {goal['category']!r}")
        if goal["faction"] not in VALID_FACTIONS:
            raise ValidationError(f"Goal {gkey}: invalid faction {goal['faction']!r}")
        check_coord(goal["mapId"], goal["x"], goal["y"], valid_maps, f"Goal {gkey}")
        goal["questIds"] = []
        goals_by_key[gkey] = goal

    # 4. Load & Validate Quests
    quests_by_id: dict[int, dict[str, Any]] = {}
    for qfile in sorted(SOURCES_DIR.glob("quests_*.json")):
        for q in load_json(qfile):
            qid = q["id"]
            if qid in quests_by_id:
                raise ValidationError(f"Duplicate quest id {qid} in {qfile.name}")
            quests_by_id[qid] = q

    imported_count = 0
    if questiedb_json and questiedb_json.exists():
        imported_count += ingest_questiedb_json(questiedb_json, quests_by_id, hubs_by_id, valid_maps)

    if questiedb_lua and questiedb_lua.exists():
        lua_index = ingest_questiedb_lua(questiedb_lua)
        print(f"[QuestieDB Lua] Indexed {len(lua_index)} Forever quest names from {questiedb_lua.name}")

    for qid, q in sorted(quests_by_id.items()):
        ctx = f"Quest {qid} ({q.get('name', '?')})"
        if q["faction"] not in VALID_FACTIONS:
            raise ValidationError(f"{ctx}: invalid faction {q['faction']!r}")
        if q["hubId"] not in hubs_by_id:
            raise ValidationError(f"{ctx}: unknown hubId {q['hubId']!r}")
        if q["zoneMapId"] not in valid_maps:
            raise ValidationError(f"{ctx}: invalid zoneMapId {q['zoneMapId']!r}")
        if q.get("dungeon") is not None and q["dungeon"] not in goals_by_key:
            raise ValidationError(f"{ctx}: unknown dungeon goalKey {q['dungeon']!r}")
        if not isinstance(q["xp"], int) or q["xp"] < 0:
            raise ValidationError(f"{ctx}: invalid xp {q['xp']!r}")
        for bfield in ("isDungeon", "isElite", "isGroup", "isHardcoreRisky"):
            if not isinstance(q[bfield], bool):
                raise ValidationError(f"{ctx}: {bfield} must be bool")
        check_coord(q["pickup"]["mapId"], q["pickup"]["x"], q["pickup"]["y"], valid_maps, f"{ctx} pickup")
        check_coord(q["turnin"]["mapId"], q["turnin"]["x"], q["turnin"]["y"], valid_maps, f"{ctx} turnin")
        for oidx, obj in enumerate(q.get("objectives", [])):
            if obj["type"] not in VALID_OBJ_TYPES:
                raise ValidationError(f"{ctx} obj#{oidx}: invalid type {obj['type']!r}")
            check_coord(obj["mapId"], obj["x"], obj["y"], valid_maps, f"{ctx} obj#{oidx}")

    # Strict DAG validation
    topo_depth = validate_dag(quests_by_id)

    # Populate hub.questIds and goal.questIds deterministically
    hub_quests: dict[str, list[int]] = defaultdict(list)
    goal_quests: dict[str, list[int]] = defaultdict(list)
    for qid, q in quests_by_id.items():
        hub_quests[q["hubId"]].append(qid)
        if q.get("dungeon"):
            goal_quests[q["dungeon"]].append(qid)

    for hid, hub in hubs_by_id.items():
        hub["questIds"] = sorted(
            hub_quests[hid],
            key=lambda qid: (topo_depth[qid], quests_by_id[qid]["minLevel"], quests_by_id[qid]["level"], qid),
        )

    for gkey, goal in goals_by_key.items():
        qids = goal_quests[gkey]
        if goal.get("category") == "dungeon":
            # Only include leaf target quests (actual dungeon quests or standalone
            # prep/attunement quests like Mallet of Zul'Farrak). Non-dungeon quests
            # that are prerequisites of another quest in this dungeon are resolved
            # dynamically by GoalResolver only if the target quest is not yet active
            # or completed.
            referenced_prereqs: set[int] = set()
            for qid in qids:
                referenced_prereqs.update(quests_by_id[qid].get("prereqs") or [])
            qids = [
                qid for qid in qids
                if quests_by_id[qid].get("isDungeon") or qid not in referenced_prereqs
            ]
        goal["questIds"] = sorted(
            qids,
            key=lambda qid: (topo_depth[qid], quests_by_id[qid]["minLevel"], quests_by_id[qid]["level"], qid),
        )

    # 5. Validate GrindSpots
    seen_grind_ids: set[str] = set()
    for gs in grind_raw:
        gid = gs["id"]
        if gid in seen_grind_ids:
            raise ValidationError(f"Duplicate grind spot id: {gid}")
        seen_grind_ids.add(gid)
        if gs["faction"] not in VALID_FACTIONS:
            raise ValidationError(f"GrindSpot {gid}: invalid faction {gs['faction']!r}")
        if not isinstance(gs["isHardcoreSafe"], bool):
            raise ValidationError(f"GrindSpot {gid}: isHardcoreSafe must be bool")
        check_coord(gs["mapId"], gs["x"], gs["y"], valid_maps, f"GrindSpot {gid}")

    # 6. Emit Lua files matching exact schema contract
    # Quests are sourced live from QuestieDB at runtime via FreeXP/Data/QuestieBridge.lua.
    # Emit the validated quest dataset only as a headless test fixture under tests/.
    legacy_quests_db = OUTPUT_DIR / "QuestsDB.lua"
    if legacy_quests_db.exists():
        legacy_quests_db.unlink()

    fixture_path = ROOT_DIR / "tests" / "questiedb_fixture.lua"
    fixture_lines = [
        "-- Headless QuestieDB test fixture (used only by tests/wow_api_mock.lua)",
        "-- AUTO-GENERATED by tools/compile_db.py — DO NOT EDIT MANUALLY.",
        "return {",
    ]
    for qid in sorted(quests_by_id.keys()):
        q = quests_by_id[qid]
        ordered_q: dict[str, Any] = {
            "id": q["id"],
            "name": q["name"],
            "level": q["level"],
            "minLevel": q["minLevel"],
            "faction": q["faction"],
            "races": q.get("races"),
            "classes": q.get("classes"),
            "xp": q["xp"],
            "isDungeon": q["isDungeon"],
            "isElite": q["isElite"],
            "isGroup": q["isGroup"],
            "isHardcoreRisky": q["isHardcoreRisky"],
            "dungeon": q.get("dungeon"),
            "hubId": q["hubId"],
            "zoneMapId": q["zoneMapId"],
            "prereqs": q.get("prereqs", []),
            "pickup": q["pickup"],
            "turnin": q["turnin"],
            "objectives": q.get("objectives", []),
            "itemUse": q.get("itemUse"),
            "activeItemId": q.get("activeItemId"),
            "completionItemId": q.get("completionItemId"),
        }
        fixture_lines.append(f"  [{qid}] = {lua_val(ordered_q, 1)},")
    fixture_lines.append("}")
    fixture_path.parent.mkdir(parents=True, exist_ok=True)
    fixture_path.write_text("\n".join(fixture_lines) + "\n", encoding="utf-8")
    verify_lua_syntax(fixture_path)

    hubs_lines = ["ns.Data.Hubs = {"]
    for hid in sorted(hubs_by_id.keys()):
        h = hubs_by_id[hid]
        ordered_h: dict[str, Any] = {
            "id": h["id"],
            "name": h["name"],
            "zone": h["zone"],
            "zoneMapId": h["zoneMapId"],
            "continent": h["continent"],
            "faction": h["faction"],
            "minLevel": h["minLevel"],
            "maxLevel": h["maxLevel"],
            "x": h["x"],
            "y": h["y"],
            "isPvPZone": h["isPvPZone"],
            "fpNodeId": h.get("fpNodeId"),
            "innNodeId": h.get("innNodeId"),
            "questIds": [],
        }
        hubs_lines.append(f"  [{lua_escape(hid)}] = {lua_val(ordered_h, 1)},")
    hubs_lines.append("}")
    write_lua_file(OUTPUT_DIR / "HubsDB.lua", "FreeXP Leveling Hubs Database (WoW: Forever 1.60.1)", "\n".join(hubs_lines))

    travel_nodes_lines = ["ns.Data.Travel = {", "  nodes = {"]
    for nid in sorted(nodes_by_id.keys()):
        n = nodes_by_id[nid]
        ordered_n = {
            "id": n["id"],
            "name": n["name"],
            "type": n["type"],
            "mapId": n["mapId"],
            "x": n["x"],
            "y": n["y"],
            "faction": n["faction"],
        }
        travel_nodes_lines.append(f"    [{lua_escape(nid)}] = {lua_val(ordered_n, 2)},")
    travel_nodes_lines.append("  },")
    travel_nodes_lines.append("  edges = {")
    for edge in edges:
        ordered_e = {
            "from": edge["from"],
            "to": edge["to"],
            "timeSec": edge["timeSec"],
            "mode": edge["mode"],
            "faction": edge["faction"],
            "requiresFP": edge["requiresFP"],
        }
        travel_nodes_lines.append(f"    {lua_val(ordered_e, 2)},")
    travel_nodes_lines.append("  },")
    travel_nodes_lines.append("}")
    write_lua_file(OUTPUT_DIR / "TravelData.lua", "FreeXP Travel Graph Database (WoW: Forever 1.60.1)", "\n".join(travel_nodes_lines))

    goals_lines = ["ns.Data.DungeonGoals = {"]
    for gkey in sorted(goals_by_key.keys()):
        g = goals_by_key[gkey]
        ordered_g = {
            "key": g["key"],
            "name": g["name"],
            "category": g["category"],
            "minLevel": g["minLevel"],
            "maxLevel": g["maxLevel"],
            "targetLevel": g["targetLevel"],
            "faction": g["faction"],
            "zone": g["zone"],
            "mapId": g["mapId"],
            "x": g["x"],
            "y": g["y"],
            "questIds": g["questIds"],
            "description": g["description"],
        }
        goals_lines.append(f"  [{lua_escape(gkey)}] = {lua_val(ordered_g, 1)},")
    goals_lines.append("}")
    write_lua_file(OUTPUT_DIR / "DungeonGoalsDB.lua", "FreeXP Dungeon & Milestone Goals Database (WoW: Forever 1.60.1)", "\n".join(goals_lines))

    grind_lines = ["ns.Data.GrindSpots = {"]
    for gs in sorted(grind_raw, key=lambda x: (x["minLevel"], x["mobLevel"], x["id"])):
        ordered_gs = {
            "id": gs["id"],
            "name": gs["name"],
            "zone": gs["zone"],
            "mapId": gs["mapId"],
            "x": gs["x"],
            "y": gs["y"],
            "minLevel": gs["minLevel"],
            "maxLevel": gs["maxLevel"],
            "mobLevel": gs["mobLevel"],
            "faction": gs["faction"],
            "xpPerHourBase": gs["xpPerHourBase"],
            "isHardcoreSafe": gs["isHardcoreSafe"],
            "notes": gs["notes"],
        }
        grind_lines.append(f"  {lua_val(ordered_gs, 1)},")
    grind_lines.append("}")
    write_lua_file(OUTPUT_DIR / "GrindSpotsDB.lua", "FreeXP Grind Spots Database (WoW: Forever 1.60.1)", "\n".join(grind_lines))

    print(
        f"Compiled FreeXP databases successfully:\n"
        f"  Quests:       {len(quests_by_id)} (DAG validated, {imported_count} imported)\n"
        f"  Hubs:         {len(hubs_by_id)}\n"
        f"  Travel Nodes: {len(nodes_by_id)}, Edges: {len(edges)}\n"
        f"  Goals:        {len(goals_by_key)}\n"
        f"  Grind Spots:  {len(grind_raw)}\n"
        f"  Output dir:   {OUTPUT_DIR}"
    )


def main() -> int:
    parser = argparse.ArgumentParser(description="Compile FreeXP WoW: Forever Lua databases.")
    parser.add_argument("--questiedb-json", type=Path, default=None, help="Optional QuestieDB Forever JSON file to merge.")
    parser.add_argument("--questiedb-lua", type=Path, default=None, help="Optional QuestieDB foreverQuestDB.lua to index.")
    args = parser.parse_args()
    try:
        compile_database(questiedb_json=args.questiedb_json, questiedb_lua=args.questiedb_lua)
        return 0
    except ValidationError as exc:
        print(f"VALIDATION ERROR: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
