# Plan : que Bricolo marche sur un modèle jamais vu

Constat : six modèles de réglage (vaisseau, personnage, renard, voiture, robot, dinosaure). Tout seuil réglé dessus risque de ne pas tenir ailleurs.

## 1. Mesurer sur des modèles inédits
- Banc `suite.sh` : mesure de reprojection (forme, ΔE, % faux) + QUALITE + déterminisme (2 lancements identiques).
- Corpus d'au moins 20 planches variées : animaux, véhicules, bâtiments, plantes, personnages, objets blancs/noirs, très colorés, très fins, symétriques/asymétriques, vraies photos.
- Séparation réglage / validation : on règle sur 6, on valide sur ≥ 14 jamais regardés pendant le réglage. Un changement n'est gardé que s'il n'aggrave aucun modèle de validation.

## 2. Supprimer les réglages magiques
Seuils actuels à justifier ou rendre adaptatifs (chacun validé par balayage sur tout le corpus) :
orientation (0,85), conseil de taille (×2,2), familles de couleur absorbées (3 % / ΔE 30), élagage palette (22), recoloriage des patchs (30), λ du champ de Markov (2,0), portée du comblement (5), alerte perspective (12 %), recalage (±15 %), seuils des pièces de forme (gain 8 / 35 %).

## 3. Le programme se contrôle lui-même (fait)
- Fidélité aux photos calculée à chaque génération et affichée (vert / orange / rouge, avec causes probables).
- Prochain : en cas de score faible, essayer automatiquement les variantes (orientation inverse, recalage, taille supérieure) et garder la meilleure.

## 4. Entrées dégradées
Planche en perspective (avertissement fait), vues incohérentes (photo ignorée, fait), objet transparent ou très fin, fond non uni, une seule photo.
