#!/usr/bin/env python3
"""Construit la base de pièces embarquée (Resources/parts.sqlite).

Sources (téléchargées une fois, jamais appelées par l'application) :
  - LDraw  : data/raw/complete.zip  -> géométrie exacte (.dat)
  - Rebrickable : data/raw/*.csv     -> noms, catégories, couleurs, combinaisons

Usage : python3 tools/build_db.py
"""
import csv, os, re, sqlite3, sys, datetime, math
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RAW = ROOT / "data" / "raw"
LDRAW = RAW / "ldraw" / "ldraw"
OUT = ROOT / "Resources" / "parts.sqlite"

LDU_STUD, LDU_BRICK, LDU_PLATE = 20, 24, 8

# ---------- LDraw : lecture récursive ------------------------------------
_index = {}
def build_index():
    for sub in ("parts", "p"):
        base = LDRAW / sub
        for p in base.rglob("*.dat"):
            rel = p.relative_to(base).as_posix().lower()
            _index.setdefault(rel, p)
build_index()

_cache = {}
def load(name):
    key = name.replace("\\", "/").lower()
    if key in _cache:
        return _cache[key]
    p = _index.get(key) or _index.get("s/" + key) or _index.get("48/" + key)
    lines = []
    if p:
        lines = [l.split() for l in p.read_text(errors="ignore").splitlines() if l.strip()]
    _cache[key] = lines
    return lines

def mat_mul(M, N):
    # M, N : (t[3], R[9]) ; applique N puis M
    t, R = M; t2, R2 = N
    nt = [t[i] + R[3*i]*t2[0] + R[3*i+1]*t2[1] + R[3*i+2]*t2[2] for i in range(3)]
    nR = [sum(R[3*i+k]*R2[3*k+j] for k in range(3)) for i in range(3) for j in range(3)]
    return (nt, nR)

def apply(M, v):
    t, R = M
    return [t[i] + R[3*i]*v[0] + R[3*i+1]*v[1] + R[3*i+2]*v[2] for i in range(3)]

def walk(name, M, acc, studs, depth=0):
    for l in load(name):
        if not l or l[0] != "1" and l[0] not in ("3", "4"):
            continue
        if l[0] == "1" and len(l) >= 15:
            x, y, z = map(float, l[2:5]); R = list(map(float, l[5:14]))
            ref = " ".join(l[14:]).lower()
            sub = mat_mul(M, ([x, y, z], R))
            if ref in ("stud.dat", "stud2.dat", "stud3.dat", "stud4.dat", "stud4o.dat"):
                studs.append((ref, apply(sub, [0, 0, 0])))
                if ref in ("stud.dat", "stud2.dat"):
                    continue  # on ne mesure pas les tenons dans la boîte du corps
            walk(ref, sub, acc, studs, depth + 1)
        elif l[0] in ("3", "4"):
            n = 3 if l[0] == "3" else 4
            for i in range(n):
                acc.append(apply(M, list(map(float, l[2+3*i:5+3*i]))))

def analyse(ref):
    acc, studs = [], []
    walk(ref + ".dat", ([0, 0, 0], [1, 0, 0, 0, 1, 0, 0, 0, 1]), acc, studs)
    if not acc:
        return None
    mn = [min(p[i] for p in acc) for i in range(3)]
    mx = [max(p[i] for p in acc) for i in range(3)]
    return mn, mx, studs

# ---------- Rebrickable --------------------------------------------------
def rows(name):
    with open(RAW / name, newline="", encoding="utf8") as f:
        yield from csv.DictReader(f)

def norm(s):
    return re.sub(r"[^a-z0-9]", "", s.lower())

def main():
    cats = {r["id"]: r["name"] for r in rows("part_categories.csv")}
    cand = {}
    for r in rows("parts.csv"):
        m = re.fullmatch(r"(Brick|Plate) (\d+) x (\d+)", r["name"])
        if m and r["part_cat_id"] in ("11", "14"):
            cand[r["part_num"]] = (r, m.group(1), int(m.group(2)), int(m.group(3)))

    # couleurs LDraw
    ld = {}
    for l in (LDRAW / "LDConfig.ldr").read_text(errors="ignore").splitlines():
        m = re.match(r"0 !COLOUR (\S+)\s+CODE\s+(\d+)\s+VALUE\s+#([0-9A-Fa-f]{6})", l)
        if m:
            ld[int(m.group(2))] = (m.group(1), m.group(3).upper())
    ld_by_name = {norm(v[0]): k for k, v in ld.items()}

    colors = {}
    for r in rows("colors.csv"):
        cid = int(r["id"])
        if cid < 0 or r["is_trans"] == "True":
            continue
        code = None
        if cid in ld and norm(ld[cid][0]) == norm(r["name"]):
            code = cid
        elif norm(r["name"]) in ld_by_name:
            code = ld_by_name[norm(r["name"])]
        elif norm(r["name"].replace("Bluish Gray", "Bluish Grey").replace("Gray", "Grey")) in ld_by_name:
            code = ld_by_name[norm(r["name"].replace("Bluish Gray", "Bluish Grey").replace("Gray", "Grey"))]
        colors[cid] = (r["name"], r["rgb"].upper(), code, int(r["num_parts"] or 0))

    # pièces validées par la géométrie LDraw
    pieces = {}
    for ref, (r, kind, a, b) in sorted(cand.items()):
        info = analyse(ref)
        if not info:
            continue
        mn, mx, studs = info
        hx, hz = mx[0] - mn[0], mx[2] - mn[2]
        hy = mx[1] - mn[1]
        footprint_ok = (abs(hx - a*LDU_STUD) < 1 and abs(hz - b*LDU_STUD) < 1) or \
                       (abs(hx - b*LDU_STUD) < 1 and abs(hz - a*LDU_STUD) < 1)
        height = {"Brick": LDU_BRICK, "Plate": LDU_PLATE}[kind]
        if not footprint_ok or abs(hy - height) > 1 or abs(mn[1]) > 1:
            print("  rejet géométrie", ref, r["name"], hx, hy, hz, mn[1])
            continue
        # orientation : w sur x
        w, d = (round(hx / LDU_STUD), round(hz / LDU_STUD))
        n_studs = len([s for s in studs if s[0] in ("stud.dat", "stud2.dat")])
        n_tubes = len([s for s in studs if s[0] in ("stud4.dat", "stud4o.dat")])
        pieces[ref] = dict(name=r["name"], cat=cats[r["part_cat_id"]], kind=kind.lower(),
                           w=w, d=d, h=height // LDU_PLATE, studs=studs)
    print(len(pieces), "pièces rectangulaires retenues")

    elems = {}
    for r in rows("elements.csv"):
        if r["part_num"] in pieces and int(r["color_id"]) in colors:
            elems.setdefault((r["part_num"], int(r["color_id"])), r["element_id"])
    used_colors = {c for (_, c) in elems}

    OUT.parent.mkdir(parents=True, exist_ok=True)
    if OUT.exists():
        OUT.unlink()
    db = sqlite3.connect(OUT)
    db.executescript("""
    CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
    CREATE TABLE pieces(ref TEXT PRIMARY KEY, name TEXT, category TEXT, kind TEXT,
        studs_x INT, studs_y INT, height_plates INT, shape TEXT, voxels BLOB);
    CREATE TABLE colors(id INT PRIMARY KEY, name TEXT, rgb TEXT, ldraw_code INT, popularity INT);
    CREATE TABLE piece_colors(ref TEXT, color_id INT, element_id TEXT, PRIMARY KEY(ref,color_id));
    CREATE TABLE connections(ref TEXT, kind TEXT, x REAL, y REAL, z REAL);
    CREATE TABLE relationships(rel_type TEXT, child TEXT, parent TEXT);
    -- Catalogue Rebrickable complet (références, couleurs, combinaisons), hors placement
    CREATE TABLE catalog_categories(id INT PRIMARY KEY, name TEXT);
    CREATE TABLE catalog_parts(part_num TEXT PRIMARY KEY, name TEXT, category_id INT, material TEXT, placeable INT);
    CREATE TABLE catalog_colors(id INT PRIMARY KEY, name TEXT, rgb TEXT, is_trans INT);
    CREATE TABLE catalog_elements(element_id TEXT, part_num TEXT, color_id INT);
    CREATE INDEX idx_el_part ON catalog_elements(part_num);
    """)
    db.executemany("INSERT INTO catalog_categories VALUES(?,?)", [(int(k), v) for k, v in cats.items()])
    db.executemany("INSERT INTO catalog_parts VALUES(?,?,?,?,?)",
        [(r["part_num"], r["name"], int(r["part_cat_id"]), r["part_material"], 1 if r["part_num"] in pieces else 0)
         for r in rows("parts.csv")])
    db.executemany("INSERT INTO catalog_colors VALUES(?,?,?,?)",
        [(int(r["id"]), r["name"], r["rgb"].upper(), 1 if r["is_trans"] == "True" else 0) for r in rows("colors.csv")])
    db.executemany("INSERT INTO catalog_elements VALUES(?,?,?)",
        [(r["element_id"], r["part_num"], int(r["color_id"])) for r in rows("elements.csv")])
    for ref, p in pieces.items():
        vox = bytes([1]) * (p["w"] * p["d"] * p["h"])
        db.execute("INSERT INTO pieces VALUES(?,?,?,?,?,?,?,?,?)",
                   (ref, p["name"], p["cat"], p["kind"], p["w"], p["d"], p["h"], "rect", vox))
        for kind, pos in p["studs"]:
            k = "stud" if kind in ("stud.dat", "stud2.dat") else "tube"
            db.execute("INSERT INTO connections VALUES(?,?,?,?,?)", (ref, k, pos[0], pos[1], pos[2]))
    for cid in sorted(used_colors):
        n, rgb, code, pop = colors[cid]
        db.execute("INSERT INTO colors VALUES(?,?,?,?,?)", (cid, n, rgb, code, pop))
    for (ref, cid), el in sorted(elems.items()):
        db.execute("INSERT INTO piece_colors VALUES(?,?,?)", (ref, cid, el))
    for r in rows("part_relationships.csv"):
        if True:
            db.execute("INSERT INTO relationships VALUES(?,?,?)",
                       (r["rel_type"], r["child_part_num"], r["parent_part_num"]))
    meta = {
        "built": datetime.date.today().isoformat(),
        "credit_ldraw": "LDraw Parts Library, CC BY 4.0 — ldraw.org",
        "credit_rebrickable": "Rebrickable database — rebrickable.com/downloads",
        "ldu_stud": "20", "ldu_brick": "24", "ldu_plate": "8",
    }
    db.executemany("INSERT INTO meta VALUES(?,?)", meta.items())
    db.commit()
    for t in ("pieces", "colors", "piece_colors", "connections", "relationships", "catalog_parts", "catalog_colors", "catalog_elements"):
        print(t, db.execute(f"SELECT count(*) FROM {t}").fetchone()[0])
    db.execute("VACUUM"); db.close()
    print("->", OUT, OUT.stat().st_size // 1024, "Ko")

main()
import subprocess; subprocess.run([sys.executable, str(ROOT / "tools" / "build_shapes.py")], check=True)   # pentes
