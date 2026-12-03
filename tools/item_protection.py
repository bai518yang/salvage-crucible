"""Write item-protection / quest-marker keys into the Salvage Crucible root templates.

Targets (one-shot, re-runnable; also re-affirms already-patched files):
  5c100001  SCR_CONT_CrucibleBag    bag        StoryItem + CanBePickpocketed + CanBeImprovisedWeapon
  5c100002  SCR_OBJ_Liquid          liquid     StoryItem + CanBePickpocketed + CanBeImprovisedWeapon
  5c100003  SCR_OBJ_ConcGold        conc       StoryItem + CanBePickpocketed
  5c100004  SCR_OBJ_ConcPurple      conc       StoryItem + CanBePickpocketed
  5c100005  SCR_OBJ_ConcBlue        conc       StoryItem + CanBePickpocketed
  5c100006  SCR_OBJ_GluttonySack    #17 sack    StoryItem only (quest frame; container we hand out)

Pipeline per template: lsf -> lsj (bg3loc.exe lsf2lsj) -> patch JSON -> lsj -> lsf
(bg3loc.exe lsj2lsf) -> read back (lsf2lsj) and verify:
  * exactly the same node count / MapKey / Name / Stats
  * every pre-existing key keeps its exact value
  * every key in the patch table is present with the expected value
  * no unexpected new keys

Originals are backed up to dist/.work/item_protection/backup/ before being overwritten.

Usage:
  python tools/item_protection.py            # patch + verify
  python tools/item_protection.py --check    # verify only (no write)

Needs LSLib (bg3loc.exe, not vendored): see paths.lsllib_hint().
"""
import json
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

import paths  # noqa: E402

TPL_DIR = paths.ROOTTPL
TMP = os.path.join(paths.WORK, "item_protection")
BACKUP = os.path.join(TMP, "backup")
EXE = paths.lsllib()


def B(v):
    return {"type": "bool", "value": bool(v)}


PATCHES = [
    ("5c100001-0000-4000-8000-000000000001", {          # bag
        "StoryItem": B(True),
        "CanBePickpocketed": B(False),
        "CanBeImprovisedWeapon": B(False),
    }),
    ("5c100002-0000-4000-8000-000000000002", {          # liquid
        "StoryItem": B(True),
        "CanBePickpocketed": B(False),
        "CanBeImprovisedWeapon": B(False),
    }),
    ("5c100003-0000-4000-8000-000000000003", {          # conc gold
        "StoryItem": B(True),
        "CanBePickpocketed": B(False),
    }),
    ("5c100004-0000-4000-8000-000000000004", {          # conc purple
        "StoryItem": B(True),
        "CanBePickpocketed": B(False),
    }),
    ("5c100005-0000-4000-8000-000000000005", {          # conc blue
        "StoryItem": B(True),
        "CanBePickpocketed": B(False),
    }),
    ("5c100006-0000-4000-8000-000000000006", {          # #17 sacrifice sack (container)
        "StoryItem": B(True),
    }),
]


def run(*args):
    r = subprocess.run([EXE] + list(args), capture_output=True, text=True)
    if r.returncode != 0:
        raise SystemExit("command failed: %s\n%s\n%s" % (" ".join(args), r.stdout, r.stderr))
    return r


def lsf_of(uuid):
    return os.path.join(TPL_DIR, uuid + ".lsf")


def to_lsj(lsf_path, lsj_path):
    run("lsf2lsj", lsf_path, lsj_path)
    with open(lsj_path, encoding="utf-8") as fh:
        return json.load(fh)


def nodes_of(doc):
    return doc["save"]["regions"]["Templates"]["GameObjects"]


def same(a, b):
    return json.dumps(a, sort_keys=True, ensure_ascii=False) == json.dumps(b, sort_keys=True, ensure_ascii=False)


def verify(uuid, expect, snapshot, new_doc):
    errs = []
    new_nodes = nodes_of(new_doc)
    if len(new_nodes) != 1:
        return ["node count %d != 1" % len(new_nodes)]
    node = new_nodes[0]
    for k in ("MapKey", "Name", "Stats"):
        if not same(node.get(k), snapshot[k]):
            errs.append("%s changed" % k)
    for k, v in snapshot.items():
        if k in expect:
            continue
        if not same(node.get(k), v):
            errs.append("pre-existing key changed: %s" % k)
    for k, v in expect.items():
        if not same(node.get(k), v):
            errs.append("patched key wrong: %s = %s" % (k, json.dumps(node.get(k), ensure_ascii=False)))
    added = set(node.keys()) - set(snapshot.keys())
    if added - set(expect.keys()):
        errs.append("unexpected new keys: %s" % sorted(added - set(expect.keys())))
    return errs


def main(check_only):
    if not EXE:
        raise SystemExit("LSLib (bg3loc.exe) not found; %s" % paths.lsllib_hint())
    os.makedirs(TMP, exist_ok=True)
    os.makedirs(BACKUP, exist_ok=True)
    failed = 0
    for uuid, expect in PATCHES:
        lsf = lsf_of(uuid)
        if not os.path.exists(lsf):
            print("MISSING %s" % lsf)
            failed += 1
            continue
        src_lsj = os.path.join(TMP, uuid + ".src.lsj")
        doc = to_lsj(lsf, src_lsj)
        nodes = nodes_of(doc)
        if len(nodes) != 1:
            print("SKIP %s: node count %d" % (uuid, len(nodes)))
            failed += 1
            continue
        node = nodes[0]
        snapshot = {k: json.loads(json.dumps(v)) for k, v in node.items()}
        for k, v in expect.items():
            node[k] = v

        out_lsj = os.path.join(TMP, uuid + ".out.lsj")
        with open(out_lsj, "w", encoding="utf-8") as fh:
            json.dump(doc, fh, ensure_ascii=False, indent=1)

        if check_only:
            print("CHECK-ONLY %s: would set %s" % (uuid, ",".join(sorted(expect))))
            continue

        bak = os.path.join(BACKUP, uuid + ".lsf")
        if not os.path.exists(bak):
            shutil.copy2(lsf, bak)
        before_size = os.path.getsize(lsf)
        run("lsj2lsf", out_lsj, lsf)
        after_size = os.path.getsize(lsf)

        rb_lsj = os.path.join(TMP, uuid + ".readback.lsj")
        rb = to_lsj(lsf, rb_lsj)
        errs = verify(uuid, expect, snapshot, rb)
        status = "OK" if not errs else "FAIL"
        if errs:
            failed += 1
        print("%-4s %s size %d->%d keys %d->%d %s" % (
            status, uuid, before_size, after_size, len(snapshot),
            len(nodes_of(rb)[0]), ("; ".join(errs) if errs else "")))
    print("done: %d failed" % failed)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main("--check" in sys.argv))
