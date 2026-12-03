# -*- coding: utf-8 -*-
"""tpl_icon.py -- read / set the `Icon` FixedString of a BG3 RootTemplate .lsf.

The Icon lives in the LSF `Templates/GameObjects` node.  Editing goes through
LSJ (bg3loc lsf2lsj -> json -> lsj2lsf), then the result is re-dumped and diffed
against the original so that *only* the Icon attribute changed.  A backup is
written to dist/.work/tpl_icon/backup/ before the target file is replaced.

Usage:
  python tools/tpl_icon.py --get  <file.lsf>
  python tools/tpl_icon.py --set  <file.lsf> <IconName> [--dry-run]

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

TMP = os.path.join(paths.WORK, "tpl_icon")
BACKUP = os.path.join(TMP, "backup")
BG3LOC = paths.lsllib()


def _run(args):
    if not BG3LOC:
        raise SystemExit("LSLib (bg3loc.exe) not found; %s" % paths.lsllib_hint())
    r = subprocess.run(args, capture_output=True, text=True)
    if r.returncode != 0:
        raise SystemExit("command failed: %s\n%s\n%s"
                         % (" ".join(args), r.stdout, r.stderr))
    return r.stdout


def to_lsj(lsf, lsj):
    _run([BG3LOC, "lsf2lsj", lsf, lsj])
    with open(lsj, encoding="utf-8") as fh:
        return json.load(fh)


def to_lsf(lsj, lsf):
    _run([BG3LOC, "lsj2lsf", lsj, lsf])
    if not os.path.exists(lsf):
        raise SystemExit("lsj2lsf produced nothing: %s" % lsf)


def node_of(doc):
    """Return the single GameObject node of a one-template lsf."""
    regions = doc["save"]["regions"]
    if "Templates" not in regions:
        raise SystemExit("no Templates region: %s" % sorted(regions))
    go = regions["Templates"]["GameObjects"]
    if isinstance(go, dict):
        go = list(go.values())
    if len(go) != 1:
        raise SystemExit("expected exactly one GameObject, got %d" % len(go))
    return go[0]


def get_icon(lsf):
    tag = os.path.splitext(os.path.basename(lsf))[0]
    os.makedirs(TMP, exist_ok=True)
    lsj = os.path.join(TMP, "tpl_%s.lsj" % tag)
    doc = to_lsj(lsf, lsj)
    node = node_of(doc)
    return node.get("Icon", {}).get("value"), node, lsj


def _strip(doc):
    """Copy of the doc with Icon removed (for equality diff)."""
    doc = json.loads(json.dumps(doc))
    node = node_of(doc)
    node.pop("Icon", None)
    return doc


def set_icon(lsf, icon, dry_run=False):
    old, node, lsj = get_icon(lsf)
    doc = json.load(open(lsj, encoding="utf-8"))
    node = node_of(doc)
    before = _strip(doc)
    if "Icon" in node:
        node["Icon"]["value"] = icon
        node["Icon"]["type"] = "FixedString"
    else:
        node["Icon"] = {"type": "FixedString", "value": icon}
    out_lsj = os.path.join(TMP, "tpl_icon_out.lsj")
    with open(out_lsj, "w", encoding="utf-8") as fh:
        json.dump(doc, fh, ensure_ascii=False, indent=1)

    out_lsf = os.path.join(TMP, "tpl_icon_out.lsf")
    to_lsf(out_lsj, out_lsf)

    # verify: re-dump the new lsf and prove only Icon changed
    chk = os.path.join(TMP, "tpl_icon_chk.lsj")
    doc2 = to_lsj(out_lsf, chk)
    new_icon, _node2, _ = get_icon(out_lsf)
    same_rest = _strip(doc2) == before
    print("icon: %s -> %s" % (old, new_icon))
    print("other attributes unchanged: %s" % ("YES" if same_rest else "NO"))
    print("template fields: %d" % len(node_of(doc2)))
    if new_icon != icon or not same_rest:
        raise SystemExit("verification FAILED")
    if dry_run:
        print("dry-run: not replacing %s" % lsf)
        return new_icon

    os.makedirs(BACKUP, exist_ok=True)
    bak = os.path.join(BACKUP, os.path.basename(lsf) + ".bak")
    if not os.path.exists(bak):
        shutil.copy2(lsf, bak)
        print("backup:", bak)
    shutil.copyfile(out_lsf, lsf)
    print("written:", lsf, os.path.getsize(lsf), "bytes")
    return new_icon


def main(argv):
    if len(argv) < 3 or argv[1] not in ("--get", "--set"):
        print(__doc__)
        return 2
    lsf = argv[2]
    if argv[1] == "--get":
        icon, node, _ = get_icon(lsf)
        print("%s: Icon=%r MapKey=%r Name=%r"
              % (os.path.basename(lsf), icon,
                 node.get("MapKey", {}).get("value"),
                 node.get("Name", {}).get("value")))
        return 0
    dry = "--dry-run" in argv
    set_icon(lsf, argv[3], dry_run=dry)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
