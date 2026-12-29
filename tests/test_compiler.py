#!/usr/bin/env python3
"""
Verification tests for FreeXP Python DB compiler and generated WoW: Forever Lua data files.
Can be run with `pytest tests/test_compiler.py` or `python3 tests/test_compiler.py`.
"""

import json
import os
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = REPO_ROOT / "FreeXP" / "Data"
COMPILER_SCRIPT = REPO_ROOT / "tools" / "compile_db.py"

EXPECTED_DATA_FILES = [
    "QuestieBridge.lua",
    "HubsDB.lua",
    "TravelData.lua",
    "DungeonGoalsDB.lua",
    "GrindSpotsDB.lua",
]

FOREVER_ZONES = [
    "Zephras Isle",
    "The Riverglades",
    "Shen'dralas",
    "Mount Hyjal",
]

FOREVER_DUNGEONS = [
    "Hall of Thanes",
    "Ruins of Lordaeron",
    "Excavation Site",
    "City of Dalaran",
    "The Drowned City",
    "Krol'dok Stronghold",
    "Alcaz Island Prison",
    "Blackmaw Hold",
    "Shaper's Terrace",
]


def _dump_lua_data_as_json() -> dict:
    """Loads all generated FreeXP/Data/*.lua files and test fixture in Lua 5.1 and exports JSON."""
    lua_script = r"""
local ns = { Data = {} }
local files = {
    "FreeXP/Data/HubsDB.lua",
    "FreeXP/Data/TravelData.lua",
    "FreeXP/Data/DungeonGoalsDB.lua",
    "FreeXP/Data/GrindSpotsDB.lua",
}
for _, f in ipairs(files) do
    local chunk, err = loadfile(f)
    assert(chunk, "Load error in " .. f .. ": " .. tostring(err))
    chunk("FreeXP", ns)
end
local qchunk, qerr = loadfile("tests/questiedb_fixture.lua")
assert(qchunk, "Load error in tests/questiedb_fixture.lua: " .. tostring(qerr))
ns.Data.Quests = qchunk()

-- Minimal JSON encoder for Lua 5.1
local function escape_str(s)
    s = tostring(s)
    s = s:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("\t", "\\t")
    return '"' .. s .. '"'
end

local function is_array(t)
    local max = 0
    local count = 0
    for k, _ in pairs(t) do
        if type(k) ~= "number" or k <= 0 or math.floor(k) ~= k then
            return false
        end
        if k > max then max = k end
        count = count + 1
    end
    return count > 0 and max == count
end

local function encode(val)
    local tv = type(val)
    if tv == "nil" then
        return "null"
    elseif tv == "boolean" then
        return val and "true" or "false"
    elseif tv == "number" then
        if val ~= val or val == math.huge or val == -math.huge then return "0" end
        return tostring(val)
    elseif tv == "string" then
        return escape_str(val)
    elseif tv == "table" then
        if next(val) == nil then
            return "[]"
        end
        if is_array(val) then
            local parts = {}
            for i = 1, #val do
                parts[i] = encode(val[i])
            end
            return "[" .. table.concat(parts, ",") .. "]"
        else
            local parts = {}
            for k, v in pairs(val) do
                table.insert(parts, escape_str(k) .. ":" .. encode(v))
            end
            return "{" .. table.concat(parts, ",") .. "}"
        end
    else
        return "null"
    end
end

io.write(encode(ns.Data))
"""
    res = subprocess.run(
        ["lua", "-e", lua_script],
        cwd=str(REPO_ROOT),
        capture_output=True,
        text=True,
        check=True,
    )
    return json.loads(res.stdout)


def test_compiler_runs_cleanly():
    assert COMPILER_SCRIPT.exists(), f"Missing compiler script: {COMPILER_SCRIPT}"
    res = subprocess.run(
        [sys.executable, str(COMPILER_SCRIPT)],
        cwd=str(REPO_ROOT),
        capture_output=True,
        text=True,
    )
    assert res.returncode == 0, f"compile_db.py failed:\nSTDOUT:\n{res.stdout}\nSTDERR:\n{res.stderr}"


def test_generated_lua_syntax():
    for fname in EXPECTED_DATA_FILES:
        fpath = DATA_DIR / fname
        assert fpath.exists(), f"Missing generated data file: {fpath}"
        res = subprocess.run(
            ["luac", "-p", str(fpath)],
            capture_output=True,
            text=True,
        )
        assert res.returncode == 0, f"Lua syntax error in {fname}: {res.stderr}"


def test_no_prerequisite_cycles_and_valid_refs():
    data = _dump_lua_data_as_json()
    quests = data.get("Quests", {})
    hubs = data.get("Hubs", {})
    assert len(quests) > 0, "QuestsDB is empty"
    assert len(hubs) > 0, "HubsDB is empty"

    # Normalize quest IDs to int
    qmap = {int(k): v for k, v in quests.items()}

    # Validate prereqs exist & check for cycles via 3-color DFS
    WHITE, GRAY, BLACK = 0, 1, 2
    color = {qid: WHITE for qid in qmap}

    def dfs(qid, path):
        color[qid] = GRAY
        q = qmap[qid]
        prereqs = q.get("prereqs") or []
        for pre in prereqs:
            pre_id = int(pre)
            assert pre_id in qmap, f"Quest {qid} ({q.get('name')}) references missing prereq {pre_id}"
            if color[pre_id] == GRAY:
                raise AssertionError(f"Prerequisite cycle detected: {path + [pre_id]}")
            if color[pre_id] == WHITE:
                dfs(pre_id, path + [pre_id])
        color[qid] = BLACK

    for qid in qmap:
        if color[qid] == WHITE:
            dfs(qid, [qid])

    # Validate coordinates (0-100) and hub references
    for qid, q in qmap.items():
        hub_id = q.get("hubId")
        if hub_id:
            assert hub_id in hubs, f"Quest {qid} references unknown hubId '{hub_id}'"
        for loc_key in ("pickup", "turnin"):
            loc = q.get(loc_key)
            if isinstance(loc, dict):
                x, y = loc.get("x", 0), loc.get("y", 0)
                assert 0 <= x <= 100 and 0 <= y <= 100, f"Quest {qid} {loc_key} coords out of bounds: ({x}, {y})"
        for obj in (q.get("objectives") or []):
            if isinstance(obj, dict) and "x" in obj and "y" in obj:
                x, y = obj["x"], obj["y"]
                assert 0 <= x <= 100 and 0 <= y <= 100, f"Quest {qid} objective coords out of bounds: ({x}, {y})"


def test_full_1_to_60_coverage_both_factions():
    data = _dump_lua_data_as_json()
    quests = data.get("Quests", {})
    hubs = data.get("Hubs", {})

    for faction_code, faction_name in [("A", "Alliance"), ("H", "Horde")]:
        # Check every 5-level bracket from 1 to 60 has hubs & quests
        for low in range(1, 60, 5):
            high = low + 4
            matching_hubs = [
                h for h in hubs.values()
                if h.get("faction") in (faction_code, "B")
                and h.get("minLevel", 99) <= high
                and h.get("maxLevel", 0) >= low
            ]
            assert len(matching_hubs) > 0, f"No hubs for {faction_name} in level bracket {low}-{high}"

            matching_quests = [
                q for q in quests.values()
                if q.get("faction") in (faction_code, "B")
                and q.get("minLevel", q.get("level", 99)) <= high
                and q.get("level", 0) >= low - 2
            ]
            assert len(matching_quests) > 0, f"No quests for {faction_name} in level bracket {low}-{high}"


def test_forever_zones_dungeons_zf_and_sleeping_bag():
    data = _dump_lua_data_as_json()
    hubs = data.get("Hubs", {})
    dungeons = data.get("DungeonGoals", {})
    quests = data.get("Quests", {})
    grind_spots = data.get("GrindSpots", [])
    travel = data.get("Travel", {})

    assert len(grind_spots) > 0, "GrindSpotsDB is empty"
    assert len(travel.get("nodes", {})) > 0, "TravelData.nodes is empty"
    assert len(travel.get("edges", [])) > 0, "TravelData.edges is empty"

    # 1. Verify all 4 new WoW: Forever zones appear in Hubs
    hub_zones = {str(h.get("zone", "")).lower() for h in hubs.values()}
    hub_names = {str(h.get("name", "")).lower() for h in hubs.values()}
    all_zone_text = hub_zones | hub_names
    for z in FOREVER_ZONES:
        zl = z.lower()
        found = any(zl in text for text in all_zone_text)
        assert found, f"Missing WoW: Forever zone '{z}' in HubsDB"

    # 2. Verify all 9 new WoW: Forever dungeons appear in DungeonGoals
    dg_names = [str(d.get("name", "")).lower() for d in dungeons.values()]
    for dname in FOREVER_DUNGEONS:
        dl = dname.lower()
        found = any(dl in name for name in dg_names)
        assert found, f"Missing WoW: Forever dungeon '{dname}' in DungeonGoalsDB"

    # 3. Verify Zul'Farrak goal & pre-quest chain exist
    assert "ZF" in dungeons, "Missing 'ZF' key in DungeonGoalsDB"
    zf = dungeons["ZF"]
    zf_qids = zf.get("questIds") or []
    assert len(zf_qids) >= 5, f"Expected at least 5 Zul'Farrak quests, found {len(zf_qids)}"
    # Verify at least one ZF quest has prerequisites (multi-step chain)
    has_prereq = False
    for qid in zf_qids:
        q = quests.get(str(qid))
        assert q is not None, f"ZF references missing questId {qid}"
        if q.get("prereqs") and len(q["prereqs"]) > 0:
            has_prereq = True
    assert has_prereq, "Expected Zul'Farrak quests to have prerequisite chains"
    for bad_qid in (1106, 1108, 1137):
        assert bad_qid not in zf_qids, f"ZF goal should not include non-ZF Badlands quest {bad_qid}"
    gahzrilla = quests.get("2770")
    assert gahzrilla is not None and not (gahzrilla.get("prereqs") or []), (
        "Gahz'rilla (2770) should not require the Martek the Exiled / News for Fizzle chain"
    )
    # Verify no dungeon goal's questIds includes a non-dungeon quest that is a prereq of another quest in the same goal
    for gkey, goal in dungeons.items():
        if goal.get("category") != "dungeon":
            continue
        gqids = goal.get("questIds") or []
        prereqs_in_goal = set()
        for qid in gqids:
            prereqs_in_goal.update((quests.get(str(qid)) or {}).get("prereqs") or [])
        for qid in gqids:
            q = quests.get(str(qid)) or {}
            assert q.get("isDungeon") or qid not in prereqs_in_goal, (
                f"Dungeon goal '{gkey}' includes non-dungeon prereq {qid} in questIds"
            )
        gfac = goal.get("faction", "B")
        if gfac in ("A", "B"):
            a_qs = [qid for qid in gqids if (quests.get(str(qid)) or {}).get("faction") in ("A", "B")]
            assert len(a_qs) > 0, f"Dungeon goal '{gkey}' (faction={gfac}) has no Alliance-eligible quests"
        if gfac in ("H", "B"):
            h_qs = [qid for qid in gqids if (quests.get(str(qid)) or {}).get("faction") in ("H", "B")]
            assert len(h_qs) > 0, f"Dungeon goal '{gkey}' (faction={gfac}) has no Horde-eligible quests"
    assert 96770 in zf_qids and (quests.get("96770") or {}).get("faction") == "A", "Missing Alliance ZF quest 96770 (The Witch Doctor's Head)"
    assert 96775 in zf_qids and (quests.get("96775") or {}).get("faction") == "H", "Missing Horde ZF quest 96775 (Zum'rah's Head)"
    assert 2991 in zf_qids and (quests.get("2991") or {}).get("faction") == "A", "Nekrum's Medallion (2991) must be Alliance"
    assert 2936 in zf_qids and (quests.get("2936") or {}).get("faction") == "H", "The Spider God (2936) must be Horde"

    # 4. Verify Cozy Sleeping Bag milestone exists
    has_bag = any(
        "sleeping bag" in str(d.get("name", "")).lower() or "SLEEPING_BAG" in str(k).upper()
        for k, d in dungeons.items()
    )
    assert has_bag, "Missing Cozy Sleeping Bag milestone in DungeonGoalsDB"


if __name__ == "__main__":
    tests = [
        test_compiler_runs_cleanly,
        test_generated_lua_syntax,
        test_no_prerequisite_cycles_and_valid_refs,
        test_full_1_to_60_coverage_both_factions,
        test_forever_zones_dungeons_zf_and_sleeping_bag,
    ]
    failed = 0
    for fn in tests:
        try:
            fn()
            print(f"[PASS] {fn.__name__}")
        except Exception as e:
            failed += 1
            print(f"[FAIL] {fn.__name__}: {e}")
    sys.exit(1 if failed else 0)
