-- TP3 Q10 : analyses OLAP sur l'entrepôt Tsara Distribution
-- Lancer : psql -h localhost -p 5440 -U tsara -d entrepot -f sql/tp3_q10.sql

\echo '--- (a) Quantité par ville et par catégorie : AGRÉGATION (GROUP BY) à deux axes'
SELECT m.ville, p.categorie, sum(f.quantite) AS quantite
FROM fait_livraison f
JOIN dim_magasin m ON m.id_magasin = f.id_magasin
JOIN dim_produit p ON p.id_produit = f.id_produit
GROUP BY m.ville, p.categorie
ORDER BY m.ville, p.categorie;

\echo '--- (b) Totaux par ville, par région et général : ROLLUP (sous-totaux hiérarchiques)'
SELECT CASE WHEN GROUPING(m.region) = 1 THEN 'TOTAL GÉNÉRAL' ELSE m.region END AS region,
       CASE WHEN GROUPING(m.ville)  = 1 THEN '(total région)' ELSE m.ville END AS ville,
       sum(f.quantite) AS quantite
FROM fait_livraison f
JOIN dim_magasin m ON m.id_magasin = f.id_magasin
GROUP BY ROLLUP (m.region, m.ville)
ORDER BY GROUPING(m.region), m.region, GROUPING(m.ville), m.ville;

\echo '--- (c) Région x catégorie avec tous les sous-totaux : CUBE'
SELECT CASE WHEN GROUPING(m.region)    = 1 THEN 'TOUTES' ELSE m.region END AS region,
       CASE WHEN GROUPING(p.categorie) = 1 THEN 'TOUTES' ELSE p.categorie END AS categorie,
       sum(f.quantite) AS quantite
FROM fait_livraison f
JOIN dim_magasin m ON m.id_magasin = f.id_magasin
JOIN dim_produit p ON p.id_produit = f.id_produit
GROUP BY CUBE (m.region, p.categorie)
ORDER BY GROUPING(m.region), m.region, GROUPING(p.categorie), p.categorie;

\echo '--- (d) Novembre 2026 par catégorie : SLICE (une dimension fixée)'
SELECT p.categorie, sum(f.quantite) AS quantite
FROM fait_livraison f
JOIN dim_temps   t ON t.id_date    = f.id_date
JOIN dim_produit p ON p.id_produit = f.id_produit
WHERE t.annee = 2026 AND t.mois = 11
GROUP BY p.categorie
ORDER BY p.categorie;

\echo '--- (e) Octobre 2026, Épicerie et Boissons, Analamanga et Haute Matsiatra : DICE (sous-cube)'
SELECT m.region, p.categorie, sum(f.quantite) AS quantite
FROM fait_livraison f
JOIN dim_temps   t ON t.id_date    = f.id_date
JOIN dim_magasin m ON m.id_magasin = f.id_magasin
JOIN dim_produit p ON p.id_produit = f.id_produit
WHERE t.annee = 2026 AND t.mois = 10
  AND p.categorie IN ('Épicerie', 'Boissons')
  AND m.region    IN ('Analamanga', 'Haute Matsiatra')
GROUP BY m.region, p.categorie
ORDER BY m.region, p.categorie;

\echo '--- (f) Deux magasins les plus livrés de chaque région : TOP-N par groupe (fonction de fenêtre RANK)'
SELECT region, ref_magasin, nom_magasin, quantite, rang
FROM (
  SELECT m.region, m.ref_magasin, max(m.nom_magasin) AS nom_magasin,
         sum(f.quantite) AS quantite,
         rank() OVER (PARTITION BY m.region ORDER BY sum(f.quantite) DESC) AS rang
  FROM fait_livraison f
  JOIN dim_magasin m ON m.id_magasin = f.id_magasin
  GROUP BY m.region, m.ref_magasin
) x
WHERE rang <= 2
ORDER BY region, rang, ref_magasin;

\echo '--- (g) Évolution mensuelle par catégorie en % : comparaison dans le temps (LAG)'
WITH mensuel AS (
  SELECT p.categorie, t.annee, t.mois, sum(f.quantite) AS quantite
  FROM fait_livraison f
  JOIN dim_temps   t ON t.id_date    = f.id_date
  JOIN dim_produit p ON p.id_produit = f.id_produit
  GROUP BY p.categorie, t.annee, t.mois
)
SELECT categorie, annee, mois, quantite,
       lag(quantite) OVER w AS mois_precedent,
       round(100.0 * (quantite - lag(quantite) OVER w) / NULLIF(lag(quantite) OVER w, 0), 1) AS evolution_pct
FROM mensuel
WINDOW w AS (PARTITION BY categorie ORDER BY annee, mois)
ORDER BY categorie, annee, mois;

\echo '--- (h) Nombre de livraisons et quantité moyenne par livraison, par ville : AGRÉGATION avec COUNT DISTINCT'
SELECT m.ville,
       count(DISTINCT f.num_bon)                                   AS nb_livraisons,
       sum(f.quantite)                                             AS quantite,
       round(sum(f.quantite)::numeric / count(DISTINCT f.num_bon), 1) AS quantite_moyenne_par_livraison
FROM fait_livraison f
JOIN dim_magasin m ON m.id_magasin = f.id_magasin
GROUP BY m.ville
ORDER BY m.ville;

\echo '--- (i) Catégories livrées par chaque fournisseur : croisement fournisseur x catégorie'
SELECT s.nom_fournisseur, p.categorie, sum(f.quantite) AS quantite
FROM fait_livraison f
JOIN dim_produit     p ON p.id_produit     = f.id_produit
JOIN dim_fournisseur s ON s.id_fournisseur = f.id_fournisseur
GROUP BY s.nom_fournisseur, p.categorie
ORDER BY s.nom_fournisseur, p.categorie;

\echo '--- (j) Part de chaque catégorie dans le volume de chaque région : RATIO à la région (fonction de fenêtre)'
SELECT m.region, p.categorie, sum(f.quantite) AS quantite,
       round(100.0 * sum(f.quantite) / sum(sum(f.quantite)) OVER (PARTITION BY m.region), 1) AS part_pct
FROM fait_livraison f
JOIN dim_magasin m ON m.id_magasin = f.id_magasin
JOIN dim_produit p ON p.id_produit = f.id_produit
GROUP BY m.region, p.categorie
ORDER BY m.region, part_pct DESC;
