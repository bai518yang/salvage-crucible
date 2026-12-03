"""Regenerate the #17 sacrifice container RootTemplate (5c100006).

v1 cloned the vanilla camp-supply sack (CONT_GEN_CampSupplySack) and kept its
IsSupply() filter — but the result was not a drag-target container in game
(same failure the crucible bag hit in P1a/P1b).
v2 cloned the proven backpack and added `ContainerContentFilterCondition "IsSupply()"`,
but in game the item was **not recognized as a container at all** (no expand arrow,
nothing can be dragged in).  The filter is the only difference vs the working
crucible bag, so v3 dropped it: the template is now byte-for-byte the same shape as
the bag, only identity/stats/name differ.  "Camp supplies only" is enforced by the
script instead (non-supply items are returned to the player on use).

v4 (this) clones the **vanilla camp-supply sack** again (it has the "drag supplies
straight onto it" behaviour), but points its `Stats` at our own entry so the display
name/description stay ours.  The IsSupply filter is still dropped (script enforces
it); ContainerAutoAddOnPickup is dropped so it behaves like a normal container.

Input : an LSJ dump of the vanilla Shared root templates (--from <lsj>,
        or $SC_SHARED_LSJ, or dist/.work/shared_merged.lsj)
Output: Public/SalvageCrucible/RootTemplates/5c100006-0000-4000-8000-000000000006.lsf

This is a one-shot generator: it is not part of the normal rebuild, because it
needs a vanilla game dump plus LSLib (bg3loc.exe, not vendored).
"""
import copy
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

import paths  # noqa: E402

TMP = os.path.join(paths.WORK, "gluttony")
SRC = os.environ.get("SC_SHARED_LSJ") or os.path.join(TMP, "shared_merged.lsj")
OUT_LSJ = os.path.join(TMP, "gluttony_v2.lsj")
OUT_LSF = os.path.join(paths.ROOTTPL,
                       "5c100006-0000-4000-8000-000000000006.lsf")
BG3LOC = paths.lsllib()

SRC_UUID = "efcb70b7-868b-4214-968a-e23f6ad586bc"   # CONT_GEN_CampSupplySack
NEW_UUID = "5c100006-0000-4000-8000-000000000006"
NEW_NAME = "SCR_CONT_GluttonySack"
NEW_STATS = "SCR_OBJ_GluttonySack"
NAME_HANDLE = "h5c1a0000000000000000000000000239"
DESC_HANDLE = "h5c1a000000000000000000000000023a"
FILTER = "IsSupply()"


def ts(handle):
    return {"type": "TranslatedString", "version": 1, "handle": handle}


def main():
    if not os.path.isfile(SRC):
        raise SystemExit("vanilla root-template dump not found: %s\n"
                         "Pass --from <shared_merged.lsj> or set $SC_SHARED_LSJ."
                         % paths.rel(SRC))
    if not BG3LOC:
        raise SystemExit("LSLib (bg3loc.exe) not found; %s" % paths.lsllib_hint())
    os.makedirs(TMP, exist_ok=True)
    d = json.load(open(SRC, encoding="utf-8"))
    nodes = d["save"]["regions"]["Templates"]["GameObjects"]
    src = None
    for n in nodes:
        if (n.get("MapKey") or {}).get("value") == SRC_UUID:
            src = n
            break
    if src is None:
        raise SystemExit("camp supply sack template not found")

    node = copy.deepcopy(src)
    node["MapKey"] = {"type": "FixedString", "value": NEW_UUID}
    node["Name"] = {"type": "LSString", "value": NEW_NAME}
    node["Stats"] = {"type": "FixedString", "value": NEW_STATS}
    node["DisplayName"] = ts(NAME_HANDLE)
    node["Description"] = ts(DESC_HANDLE)
    node["TechnicalDescription"] = ts(DESC_HANDLE)
    node["TreasureOnDestroy"] = {"type": "bool", "value": False}
    # normal container behaviour + hard supply-only filter (vanilla sack behaviour)
    node.pop("ContainerAutoAddOnPickup", None)
    node["ContainerContentFilterCondition"] = {"type": "LSString", "value": FILTER}

    print("filter kept:", (node.get("ContainerContentFilterCondition") or {}).get("value"))
    res = {"save": {"header": {"time": 0, "version": "4.0.9.0"},
                    "regions": {"Templates": {"GameObjects": [node]}}}}
    json.dump(res, open(OUT_LSJ, "w", encoding="utf-8"), ensure_ascii=False, indent=1)

    r = subprocess.run([BG3LOC, "lsj2lsf", OUT_LSJ, OUT_LSF], capture_output=True, text=True)
    print("lsj2lsf rc=", r.returncode, (r.stderr or "").strip()[:200])
    if r.returncode != 0:
        raise SystemExit("convert failed")

    chk = os.path.join(TMP, "gluttony_v1_chk.lsj")
    subprocess.run([BG3LOC, "lsf2lsj", OUT_LSF, chk], capture_output=True, text=True)
    v = json.load(open(chk, encoding="utf-8"))
    g = v["save"]["regions"]["Templates"]["GameObjects"]
    n2 = g[0] if isinstance(g, list) else list(g.values())[0]
    got_filter = (n2.get("ContainerContentFilterCondition") or {}).get("value")
    print("verify: mapkey  =", (n2.get("MapKey") or {}).get("value"))
    print("verify: name    =", (n2.get("Name") or {}).get("value"))
    print("verify: stats   =", (n2.get("Stats") or {}).get("value"))
    print("verify: display =", (n2.get("DisplayName") or {}).get("handle"))
    print("verify: filter  =", got_filter, "(expect IsSupply())")
    invtype = (n2.get("InventoryType") or {}).get("value")
    print("verify: invtype =", invtype, "(sack clone: may be absent)")
    ok = ((n2.get("MapKey") or {}).get("value") == NEW_UUID
          and (n2.get("Stats") or {}).get("value") == NEW_STATS
          and got_filter == FILTER
          and (invtype is None or invtype == 11))
    print("OK" if ok else "FAILED", "size:", os.path.getsize(OUT_LSF))
    if not ok:
        sys.exit(1)


if __name__ == "__main__":
    for i, a in enumerate(sys.argv[1:]):
        if a == "--from" and i + 2 < len(sys.argv):
            SRC = os.path.abspath(sys.argv[i + 2])
    main()
