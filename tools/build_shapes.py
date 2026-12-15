#!/usr/bin/env python3
"""Ajoute à Resources/parts.sqlite la bibliothèque de formes : toutes les pièces non rectangulaires du catalogue
(pentes, courbes, cônes, ronds, cales, pare-brises…) avec leur géométrie LDraw exacte.

Pour chaque pièce retenue :
  - empreinte en tenons (w × d) et hauteur en plaques (h) mesurées sur la géométrie LDraw ;
  - occupation en sous-voxels : chaque case (tenon × plaque) est découpée en 4 × 4 × 2 sous-cases (un masque de 32 bits) ;
    c'est ce qui permet au placement de comparer la forme réelle de la pièce à la forme à reproduire ;
  - maillage (triangles) pour l'affichage 3D exact.
Enveloppe : pour chaque colonne verticale, de la surface la plus haute jusqu'au plan de dessous, sauf si la surface la plus
basse est inclinée (pente inversée, arche), auquel cas la matière s'arrête à cette surface. Les creux de dessous (tubes,
parois) ne comptent pas.
Usage : python3 tools/build_shapes.py [ref ref …]   (sans argument : tout le catalogue retenu)
"""
import math, re, sqlite3, struct, sys, time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LDRAW = ROOT / "data" / "raw" / "ldraw" / "ldraw"
DB = ROOT / "Resources" / "parts.sqlite"

CATEGORIES = ["Plates Special", "Windscreens and Fuselage", "Bricks Round and Cones", "Bricks Special", "Bricks Curved",
              "Bars, Ladders and Fences", "Bricks Sloped", "Bricks Wedged", "Panels", "Plates Round Curved and Dishes",
              "Plates Wedged", "Tiles Special", "Tiles Round and Curved", "Bricks", "Plates", "Tiles"]
EXCLUDE = re.compile(r"Technic|Hinge|Minifig|Duplo|Sticker|Train|Rail|Magnet|Wheel|Tire|Motor|Axle|Gear|Chain|Hose|String|"
                     r"Flag|Clip|Handle|Lever|Ball|Socket|Turntable|Container|Jumper|Door|Window|Glass|Lamp|Light|Electric|Sensor|"
                     r"Propeller|Rotor|Tail|Spring|Print|Gate|Ladder|Fence|Rod\b|Arm\b|Claw|Hook|Winch|Ratchet|Wedge Belt", re.I)
STUD_TOP = {"stud.dat", "stud2.dat", "stud2a.dat", "stud7.dat", "stud9.dat", "stud10.dat", "stud15.dat", "stud16.dat", "stud17.dat", "stud20.dat"}

_index = {}
for sub in ("parts", "p"):
    base = LDRAW / sub
    for p in base.rglob("*.dat"):
        _index.setdefault(p.relative_to(base).as_posix().lower(), p)
_cache = {}

def load(name):
    key = name.replace("\\", "/").lower()
    if key not in _cache:
        p = _index.get(key) or _index.get("s/" + key) or _index.get("48/" + key)
        _cache[key] = [l.split() for l in p.read_text(errors="ignore").splitlines() if l.strip()] if p else []
    return _cache[key]

def triangles(name, M=None, out=None, stud=False, depth=0):
    """Liste de (est_tenon, (v0, v1, v2)) en coordonnées LDraw, sous-fichiers résolus."""
    if out is None:
        out = []
    if M is None:
        M = ((0.0, 0.0, 0.0), (1, 0, 0, 0, 1, 0, 0, 0, 1))
    t, R = M
    def ap(v):
        return (t[0] + R[0]*v[0] + R[1]*v[1] + R[2]*v[2], t[1] + R[3]*v[0] + R[4]*v[1] + R[5]*v[2], t[2] + R[6]*v[0] + R[7]*v[1] + R[8]*v[2])
    for l in load(name):
        if not l:
            continue
        c = l[0]
        if c == "1" and len(l) >= 15 and depth < 12:
            x, y, z = map(float, l[2:5]); r = list(map(float, l[5:14]))
            sub = " ".join(l[14:]).replace("\\", "/").lower()
            base = sub.split("/")[-1]
            if base.startswith(("stud", "stug", "stu2")):
                if base not in STUD_TOP:
                    continue                      # tubes et tenons internes : ni enveloppe ni dessin
                is_stud = True
            else:
                is_stud = stud
            nt = ap((x, y, z))
            nR = tuple(R[3*i+0]*r[0+j] + R[3*i+1]*r[3+j] + R[3*i+2]*r[6+j] for i in range(3) for j in range(3))
            # (R·r) : ligne i, colonne j
            triangles(sub, (nt, nR), out, is_stud, depth + 1)
        elif c == "3" and len(l) >= 11:
            v = [ap(tuple(map(float, l[2 + 3*i: 5 + 3*i]))) for i in range(3)]
            out.append((stud, tuple(v)))
        elif c == "4" and len(l) >= 14:
            v = [ap(tuple(map(float, l[2 + 3*i: 5 + 3*i]))) for i in range(4)]
            out.append((stud, (v[0], v[1], v[2]))); out.append((stud, (v[0], v[2], v[3])))
    return out

def analyse(ref, name=""):
    tr = triangles(ref + ".dat")
    body = [t for s, t in tr if not s]
    if len(body) < 2:
        return None
    xs = [v[0] for t in body for v in t]; ys = [v[1] for t in body for v in t]; zs = [v[2] for t in body for v in t]
    x0, x1, z0, z1, y0, y1 = min(xs), max(xs), min(zs), max(zs), min(ys), max(ys)
    ex, ez, ey = x1 - x0, z1 - z0, y1 - y0
    w, d, h = round(ex / 20), round(ez / 20), round(ey / 8)
    if w < 1 or d < 1 or h < 1 or w > 8 or d > 8 or h > 12:
        return None
    if abs(ex - 20 * w) > 2.5 or abs(ez - 20 * d) > 2.5 or abs(ey - 8 * h) > 1.5:
        return None
    allv = [v for s_, t in tr for v in t]                       # tenons, tubes et accessoires compris : rien ne doit dépasser l'empreinte
    if (min(v[0] for v in allv) < x0 - 2.5 or max(v[0] for v in allv) > x1 + 2.5 or min(v[2] for v in allv) < z0 - 2.5
            or max(v[2] for v in allv) > z1 + 2.5 or max(v[1] for v in allv) > y1 + 1.5 or min(v[1] for v in allv) < y0 - 5):
        return None
    # colonnes d'échantillonnage : 4 par tenon
    NX, NZ = 4 * w, 4 * d
    hits = [[[] for _ in range(NX)] for _ in range(NZ)]       # (y, horizontal ?)
    sx, sz = ex / NX, ez / NZ
    for (a, b, c) in body:
        ux, uy, uz = b[0]-a[0], b[1]-a[1], b[2]-a[2]; vx, vy, vz = c[0]-a[0], c[1]-a[1], c[2]-a[2]
        nx_, ny_, nz_ = uy*vz - uz*vy, uz*vx - ux*vz, ux*vy - uy*vx
        nl = math.sqrt(nx_*nx_ + ny_*ny_ + nz_*nz_)
        if nl < 1e-9 or abs(ny_) < 1e-9:
            continue                                            # vertical ou dégénéré : n'intercepte aucune colonne
        horizontal = abs(ny_) / nl > 0.98
        minx, maxx = min(a[0], b[0], c[0]), max(a[0], b[0], c[0]); minz, maxz = min(a[2], b[2], c[2]), max(a[2], b[2], c[2])
        i0, i1 = max(0, int((minx - x0) / sx - 0.5)), min(NX - 1, int((maxx - x0) / sx + 0.5))
        j0, j1 = max(0, int((minz - z0) / sz - 0.5)), min(NZ - 1, int((maxz - z0) / sz + 0.5))
        for j in range(j0, j1 + 1):
            pz = z0 + (j + 0.5) * sz
            for i in range(i0, i1 + 1):
                px = x0 + (i + 0.5) * sx
                # coordonnées barycentriques dans le plan xz
                d_ = (b[2]-c[2])*(a[0]-c[0]) + (c[0]-b[0])*(a[2]-c[2])
                if abs(d_) < 1e-12:
                    continue
                l1 = ((b[2]-c[2])*(px-c[0]) + (c[0]-b[0])*(pz-c[2])) / d_
                l2 = ((c[2]-a[2])*(px-c[0]) + (a[0]-c[0])*(pz-c[2])) / d_
                l3 = 1 - l1 - l2
                if l1 < -1e-9 or l2 < -1e-9 or l3 < -1e-9:
                    continue
                hits[j][i].append((l1*a[1] + l2*b[1] + l3*c[1], horizontal))
    # Le plan du dessus est percé sous chaque tenon (le disque du tenon le recouvre) : on rétablit ce plan dans ces colonnes.
    for (a, b, c) in [t for s_, t in tr if s_]:
        minx, maxx = min(a[0], b[0], c[0]), max(a[0], b[0], c[0]); minz, maxz = min(a[2], b[2], c[2]), max(a[2], b[2], c[2])
        if abs(a[1] - b[1]) > 1e-6 or abs(b[1] - c[1]) > 1e-6:
            continue                                            # seuls les disques horizontaux du dessus de tenon
        d_ = (b[2]-c[2])*(a[0]-c[0]) + (c[0]-b[0])*(a[2]-c[2])
        if abs(d_) < 1e-12:
            continue
        for j in range(max(0, int((minz - z0) / sz - 0.5)), min(NZ - 1, int((maxz - z0) / sz + 0.5)) + 1):
            pz = z0 + (j + 0.5) * sz
            for i in range(max(0, int((minx - x0) / sx - 0.5)), min(NX - 1, int((maxx - x0) / sx + 0.5)) + 1):
                px = x0 + (i + 0.5) * sx
                l1 = ((b[2]-c[2])*(px-c[0]) + (c[0]-b[0])*(pz-c[2])) / d_
                l2 = ((c[2]-a[2])*(px-c[0]) + (a[0]-c[0])*(pz-c[2])) / d_
                if l1 >= -1e-9 and l2 >= -1e-9 and 1 - l1 - l2 >= -1e-9:
                    if not any(abs(y - y0) < 0.5 for y, _ in hits[j][i]):
                        # le plan du dessus se trouve à y0 pour une brique droite ; sur une pente le tenon est sur la partie plate haute
                        hits[j][i].append((y0, True))
    masks = [0] * (w * d * h)
    for j in range(NZ):
        for i in range(NX):
            hs = hits[j][i]
            if not hs:
                continue
            top = y0 if re.search(r"Inverted", name, re.I) else min(y for y, _ in hs)   # dessus plat par définition
            low_y, low_h = max(hs, key=lambda e: e[0])
            # surface basse inclinée, nettement sous la surface haute (> 5 LDU : plus épais qu'une paroi) : pente inversée ou arche
            bottom = low_y if (len(hs) >= 2 and not low_h and low_y < y1 - 0.5 and low_y - top > 5) else y1
            for l in range(h):
                for sy in range(2):
                    yc = y0 + (l * 2 + sy + 0.5) * 4
                    if top - 1e-6 <= yc <= bottom + 1e-6:
                        cell = (l * d + j // 4) * w + i // 4
                        masks[cell] |= 1 << ((sy * 4 + (j % 4)) * 4 + (i % 4))
    full = 0xFFFFFFFF
    if all(m == full for m in masks):
        return None                                            # parallélépipède plein : déjà couvert par briques et plaques
    mesh = []
    cxm, czm = (x0 + x1) / 2, (z0 + z1) / 2
    for s, t in tr:
        for v in t:
            mesh += [v[0] - cxm, v[1] - y0, v[2] - czm]
    return dict(w=w, d=d, h=h, masks=masks, mesh=mesh, cx=cxm, cz=czm, ytop=y0)

def main():
    db = sqlite3.connect(DB)
    db.executescript("""
    CREATE TABLE IF NOT EXISTS shapes(ref TEXT PRIMARY KEY, w INT, d INT, h INT, cx REAL, cz REAL, ytop REAL, occ BLOB, mesh BLOB);
    """)
    refs = sys.argv[1:]
    if not refs:
        q = ",".join("?" * len(CATEGORIES))
        rows = db.execute(f"""SELECT p.part_num, p.name FROM catalog_parts p JOIN catalog_categories c ON c.id=p.category_id
                              WHERE c.name IN ({q}) AND p.part_num IN (SELECT part_num FROM catalog_elements)""", CATEGORIES).fetchall()
        refs = [r for r, n in rows if not EXCLUDE.search(n) and not re.search(r"pr\d|pb\d|^u\d", r) and (_index.get(r.lower() + ".dat"))]
    names = dict(db.execute("SELECT part_num, name FROM catalog_parts").fetchall())
    t0 = time.time(); kept = 0
    db.execute("DELETE FROM pieces WHERE kind IN ('slope','shape')")
    db.execute("DELETE FROM shapes")
    for n, ref in enumerate(refs):
        try:
            a = analyse(ref, names.get(ref, ""))
        except Exception as e:
            print("  échec", ref, e); a = None
        if not a:
            continue
        cols = db.execute("""SELECT color_id, MIN(element_id) FROM catalog_elements WHERE part_num=? AND color_id IN (SELECT id FROM colors)
                             GROUP BY color_id""", (ref,)).fetchall()
        if not cols:
            continue
        kept += 1
        db.execute("INSERT OR REPLACE INTO pieces VALUES(?,?,?,?,?,?,?,?,?)", (ref, names.get(ref, ref), "Shapes", "shape", a["w"], a["d"], a["h"], "mesh", b""))
        db.execute("UPDATE catalog_parts SET placeable=1 WHERE part_num=?", (ref,))
        db.execute("DELETE FROM piece_colors WHERE ref=?", (ref,))
        db.executemany("INSERT INTO piece_colors VALUES(?,?,?)", [(ref, c, e) for c, e in cols])
        db.execute("INSERT INTO shapes VALUES(?,?,?,?,?,?,?,?,?)",
                   (ref, a["w"], a["d"], a["h"], a["cx"], a["cz"], a["ytop"], struct.pack(f"<{len(a['masks'])}I", *a["masks"]),
                    struct.pack(f"<{len(a['mesh'])}f", *a["mesh"])))
        if n % 100 == 0:
            print(n, "/", len(refs), kept, "retenues", int(time.time() - t0), "s", flush=True)
    db.commit()
    print(kept, "formes retenues sur", len(refs), "candidates")
    db.execute("VACUUM"); db.close()

main()
