# Bricolo

🇫🇷 Français · [🇬🇧 English below](#english)

**Bricolo transforme une ou deux photos d'un objet en plan de construction en briques et plaques** : aperçu 3D, visualisateur couche par couche (façon trancheur d'imprimante 3D), liste des pièces et manuel PDF. Application Mac native, **100 % hors ligne** : la base de pièces est embarquée dans l'app, aucune API n'est appelée.

## Fonctionnalités

- 1 à 4 photos (face, côtés, dos), détourage automatique (Vision, sur l'appareil) ou fond uni.
- **Planches de personnage** : une seule image avec plusieurs vues (face · côté · dos côte à côte) ou une grille de sprites (une ligne par direction) est découpée automatiquement en vues ; le sens du profil est deviné, et un clic droit sur une vue permet d'échanger deux vues si l'ordre est mauvais. Vues strictement de face / de profil / de dos recommandées (pas de trois-quarts).
- Échelle : largeur en tenons, ou dimension réelle en cm.
- Reconstruction du volume : intersection des silhouettes (2 photos ou plus) ou gonflage en « coussin » (1 photo).
- Couleurs Lego réelles (palette réduite, complète ou une seule couleur), uniquement des combinaisons pièce + couleur qui existent.
- Placement glouton couche par couche avec les plus grandes pièces, joints décalés, intérieur creux optionnel.
- Vérification de solidité : aucune pièce flottante (piliers de liaison ou suppression), score de solidité et de décalage des joints.
- **Visualisateur de couches** : curseur, lecture animée, « couche seule », pièces de chaque étape.
- Exports : **manuel PDF**, **LDraw (.ldr)** (Studio, LeoCAD…), **liste de pièces CSV** (avec références d'éléments).
- **Onglet Modèle 3D** : un fichier OBJ, STL ou PLY (couleurs, textures et couleurs de sommets reprises) devient un plan de briques, enregistré dans la bibliothèque.
- **Onglet Notices LEGO** : index des sets (Rebrickable) et téléchargement des notices officielles depuis lego.com, sans les redistribuer.
- **Bibliothèque** des créations, rendu des briques plus net et interface modernisée.
- Interface en français et en anglais (suit la langue du système).

## Base de données

`Resources/parts.sqlite` (≈ 13 Mo) est générée par `tools/build_db.py` à partir de deux sources téléchargeables :

| Source | Apport |
|---|---|
| **LDraw** (`complete.zip`) | géométrie exacte : empreinte en tenons, hauteur, tenons et tubes de chaque pièce |
| **Rebrickable** (CSV) | noms, catégories, couleurs officielles, combinaisons pièce + couleur (éléments), relations entre pièces |

Elle contient le catalogue Rebrickable complet (≈ 65 000 références, 275 couleurs, ≈ 115 000 éléments, ≈ 37 000 relations) et, pour les pièces que le moteur sait poser (briques et plaques rectangulaires, 57 références), la géométrie validée sur LDraw. Les pentes, arrondis et pièces spéciales viendront ensuite.

Pour la régénérer : télécharger `complete.zip` (library.ldraw.org) et les CSV (`parts`, `part_categories`, `colors`, `elements`, `part_relationships`) de rebrickable.com/downloads dans `data/raw/`, décompresser, puis `python3 tools/build_db.py`.

## Installer (Mac Apple silicon)

Télécharger `Bricolo.dmg` et `Installer-Bricolo.command` depuis la page des [releases](https://github.com/Wudstyz/Bricolo/releases), les mettre dans le même dossier, puis lancer le script (clic droit › Ouvrir la première fois). Il installe l'app et télécharge les poids du réseau (≈ 11 Go) depuis Hugging Face. L'app n'est pas signée par Apple.

## Compiler

Prérequis : macOS 14+, Xcode 15+ (Swift 5.9+).

```bash
./tools/make_app.sh      # produit build/Bricolo.app
swift test               # tests du moteur
```

L'application n'est pas signée : au premier lancement, clic droit → Ouvrir.

## Conseils de prise de vue

Objet seul sur fond uni, éclairage doux, appareil loin de l'objet (zoom) et à hauteur de son milieu, objet entier dans le cadre. Deux photos (face + côté) donnent un bien meilleur volume qu'une seule.

## Limites connues

- Projection orthographique supposée : les photos très rapprochées déforment le volume.
- Briques et plaques rectangulaires uniquement (pas encore de pentes ni de pièces spéciales).
- Les couleurs viennent de la photo de la face la mieux orientée ; les zones cachées sont déduites.
- « Construire avec mon inventaire » et la détection automatique de l'échelle ne sont pas encore là.

## Licences et crédits

Code : © Wudstyz. Bibliothèque de pièces LDraw sous licence CC BY 4.0 (ldraw.org). Données Rebrickable (rebrickable.com). Bricolo est un projet indépendant, non affilié au groupe LEGO®. Voir [NOTICE.md](NOTICE.md).

---

<a name="english"></a>
# Bricolo (English)

**Bricolo turns one or two photos of an object into a brick-and-plate building plan**: 3D preview, a layer-by-layer viewer (like a 3D-printer slicer), parts list and PDF manual. Native Mac app, **fully offline**: the parts database ships inside the app, no API is ever called.

## Features

- 1–4 photos (front, sides, back); automatic cut-out (on-device Vision) or plain background.
- **Character sheets**: a single image with several views (front · side · back side by side) or a sprite grid (one row per direction) is split into views automatically; the profile direction is guessed, and right-clicking a view lets you swap two views if the order is wrong. Strict front / side / back views recommended (no three-quarter views).
- Scale: width in studs, or real size in cm.
- Volume reconstruction: silhouette intersection (2+ photos) or "pillow" inflation (1 photo).
- Real brick colours (reduced, full or single-colour palette), only existing part + colour combinations.
- Greedy layer-by-layer placement using the largest pieces, staggered joints, optional hollow interior.
- Sturdiness check: no floating pieces (support columns or removal), sturdiness and joint-stagger scores.
- **Layer viewer**: slider, animated playback, "layer only", parts of each step.
- Exports: **PDF manual**, **LDraw (.ldr)** (Studio, LeoCAD…), **parts CSV** (with element ids).
- French and English UI (follows the system language).

## Database

`Resources/parts.sqlite` (~13 MB) is generated by `tools/build_db.py` from two downloadable sources:

| Source | Used for |
|---|---|
| **LDraw** (`complete.zip`) | exact geometry: stud footprint, height, studs and tubes of each part |
| **Rebrickable** (CSV) | names, categories, official colours, part + colour combinations (elements), part relationships |

It holds the complete Rebrickable catalogue (~65,000 parts, 275 colours, ~115,000 elements, ~37,000 relationships) and, for the parts the engine can place (rectangular bricks and plates, 57 references), geometry validated against LDraw. Slopes, curves and special parts come next.

To rebuild: download `complete.zip` (library.ldraw.org) and the CSVs (`parts`, `part_categories`, `colors`, `elements`, `part_relationships`) from rebrickable.com/downloads into `data/raw/`, unpack, then run `python3 tools/build_db.py`.

## Build

Requirements: macOS 14+, Xcode 15+ (Swift 5.9+).

```bash
./tools/make_app.sh      # produces build/Bricolo.app
swift test               # engine tests
```

The app is unsigned: on first launch, right-click → Open.

## Photo tips

Object alone on a plain background, soft light, camera far from the object (zoomed in) at mid-height, whole object in frame. Two photos (front + side) give a much better volume than one.

## Known limits

- Orthographic projection is assumed: very close-up photos distort the volume.
- Rectangular bricks and plates only (no slopes or special parts yet).
- Colours come from the best-facing photo; hidden areas are inferred.
- "Build from my own inventory" and automatic scale detection are not there yet.

## Licences and credits

Code: © Wudstyz. LDraw parts library under CC BY 4.0 (ldraw.org). Rebrickable data (rebrickable.com). Bricolo is an independent project, not affiliated with the LEGO® Group. See [NOTICE.md](NOTICE.md).

## Reconstruction par réseau de neurones / Neural reconstruction

**FR** — Sans modèle, Bricolo déduit le volume des silhouettes (fiable pour des formes simples, mais les parties fines comme un éventail deviennent des dalles). Avec [Pixal3D](https://github.com/TencentARC/Pixal3D) (TencentARC, MIT) exécuté par [pixal3d.cpp](https://github.com/raven38/pixal3d.cpp) (GGML + Metal), un réseau devine la forme 3D complète depuis 1 photo ou depuis 4 photos : éventails fins, ailes, têtes rondes. Tout reste local et hors-ligne ; les photos servent ensuite aux couleurs. Mise en place : `tools/build_pixal3d.sh` compile le moteur (Xcode et cmake requis ; `tools/make_app.sh` l'embarque ensuite dans l'app), puis l'app télécharge une seule fois les poids depuis Hugging Face (environ 5,8 Go pour une photo, 4,4 Go de plus pour quatre photos). Comptez quelques minutes par génération sur un Mac Apple Silicon. Le codeur d'images DINOv3 embarqué dans les poids est sous sa propre licence (voir `DINOV3_LICENSE.md` dans le dossier des poids).

**EN** — Without the model, Bricolo infers the volume from silhouettes (fine for simple shapes, but thin parts such as a fan become slabs). With [Pixal3D](https://github.com/TencentARC/Pixal3D) (TencentARC, MIT) run by [pixal3d.cpp](https://github.com/raven38/pixal3d.cpp) (GGML + Metal), a network infers the full 3D shape from 1 photo or 4 photos: thin fans, wings, round heads. Everything stays local and offline; the photos then provide the colours. Setup: `tools/build_pixal3d.sh` builds the engine (needs Xcode and cmake; `tools/make_app.sh` then embeds it in the app), then the app downloads the weights once from Hugging Face (about 5.8 GB for one photo, 4.4 GB more for four photos). Expect a few minutes per generation on Apple Silicon. The DINOv3 image encoder bundled in the weights is under its own licence (see `DINOV3_LICENSE.md` in the weights folder).


**FR** — Avec une seule photo, le dos est deviné : sa forme vient du réseau et ses couleurs de la couleur dominante de chaque rangée (hors peau), sans recopier le visage. Avec les quatre vues (ou une planche), le réseau voit tous les côtés ; elles sont remises à la même hauteur avant envoi. Une photo de côté n'est utilisée pour les couleurs que si sa silhouette correspond à la forme obtenue, sinon l'app prévient et l'ignore.

**EN** — With a single photo the back is guessed: its shape comes from the network and its colours from each row's dominant (non-skin) colour, without copying the face. With all four views (or a sheet) the network sees every side; views are rescaled to the same height before being sent. A side photo is used for colours only if its silhouette matches the generated shape; otherwise the app warns and ignores it.
