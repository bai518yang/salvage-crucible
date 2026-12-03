# -*- coding: utf-8 -*-
"""paths.py -- one place that knows where things live inside this repository.

The checkout is relocatable: every tool derives its directories from ROOT, the
parent of the directory holding this file.  No absolute or machine-specific
path may be written into a tool; when a path really is environment-specific
(LSLib, the game install, an alternate icon folder) it comes from a command
line option or an environment variable, never from a literal.

Repository layout (created by the tools when missing, see .gitignore):

    ROOT/Mods, ROOT/Public   shipped mod tree, packed verbatim   -> OUT
    ROOT/tools/data          vendored reference data            -> DATA
    ROOT/art/icons           source PNGs, 512x512 RGBA          -> ART
    ROOT/docs                design / tech / icon / build notes -> DOCS
    ROOT/dist                build output, generated, ignored   -> DIST

LSLib (`bg3loc.exe`, used for lsf2lsj / lsj2lsf) is not vendored, because it is
a third-party build.  `lsllib()` looks for it at, in order:

    1. the path passed explicitly (--lsllib, CLI)
    2. $SC_BG3LOC                                (file or its directory)
    3. ROOT/tools/bin/bg3loc.exe                 (optional local drop-in)

Every caller must keep working when it is absent; only the .lsf half of the
icon pipeline depends on it.
"""
import os

#: repository root: the parent of tools/
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

#: tree that is packed into the .pak (Mods/ + Public/ live directly under ROOT)
OUT = ROOT
#: build output (git-ignored)
DIST = os.path.join(ROOT, "dist")
#: vendored reference data (loca base table, TextureBank template, ...)
DATA = os.path.join(ROOT, "tools", "data")
#: icon source PNGs
ART = os.path.join(ROOT, "art", "icons")
#: documentation
DOCS = os.path.join(ROOT, "docs")
#: scratch space; lives under DIST so it can never be committed
WORK = os.path.join(DIST, ".work")

#: convenience handles for the two shipped trees
MOD = os.path.join(OUT, "Mods", "SalvageCrucible")
PUB = os.path.join(OUT, "Public", "SalvageCrucible")
STATS = os.path.join(PUB, "Stats", "Generated", "Data")
ROOTTPL = os.path.join(PUB, "RootTemplates")

EXE_NAME = "bg3loc.exe"


def rel(path):
    """Path relative to the repository root, for log lines."""
    try:
        return os.path.relpath(path, ROOT)
    except ValueError:            # different drive
        return path


def ensure(path):
    """mkdir -p for a file's directory (or for a directory path)."""
    if os.path.splitext(path)[1]:
        path = os.path.dirname(path)
    if path:
        os.makedirs(path, exist_ok=True)
    return path


def work(*parts):
    """Create and return a scratch directory under DIST/.work."""
    p = os.path.join(WORK, *parts)
    os.makedirs(p, exist_ok=True)
    return p


def lsllib(explicit=""):
    """Absolute path of bg3loc.exe, or "" when LSLib is not available.

    `explicit` may name the executable or the directory holding it.
    """
    seen = []
    for raw in (explicit, os.environ.get("SC_BG3LOC", "")):
        if not raw:
            continue
        cand = os.path.abspath(os.path.expanduser(raw))
        if os.path.isdir(cand):
            cand = os.path.join(cand, EXE_NAME)
        seen.append(cand)
        if os.path.isfile(cand):
            return cand
    local = os.path.join(ROOT, "tools", "bin", EXE_NAME)
    seen.append(local)
    if os.path.isfile(local):
        return local
    return ""


def lsllib_hint():
    """Human readable explanation of where LSLib was looked for."""
    return ("set $SC_BG3LOC (or pass --lsllib) to a bg3loc.exe / its folder, "
            "or drop it at %s" % rel(os.path.join(ROOT, "tools", "bin", EXE_NAME)))


def game_data_dir(explicit=""):
    """BG3 `Data` directory holding the vanilla .pak files, or "" if unknown.

    Only the one-shot generators that read vanilla game data need it; pass
    --game-data or set $SC_GAME_DATA_DIR.  Never hard-code an install path.
    """
    for raw in (explicit, os.environ.get("SC_GAME_DATA_DIR", "")):
        if raw and os.path.isdir(raw):
            return os.path.abspath(raw)
    return ""
