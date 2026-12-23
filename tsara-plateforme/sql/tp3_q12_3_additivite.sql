-- TP3 Q12, étape 3 : le nombre de livraisons peut-il être pré-agrégé comme la quantité ?
-- Réponse à démontrer : NON pour l'axe catégorie (un bon contient plusieurs catégories).

\echo '--- A. La quantité est additive : somme des sous-totaux par catégorie = total de la ville'
WITH par_cat AS (
  SELECT m.ville, p.categorie, sum(f.quantite) AS q
  FROM fait_livraison f JOIN dim_magasin m ON m.id_magasin = f.id_magasin JOIN dim_produit p ON p.id_produit = f.id_produit
  GROUP BY 1, 2)
SELECT c.ville, sum(c.q) AS somme_des_categories,
       (SELECT sum(f.quantite) FROM fait_livraison f JOIN dim_magasin m ON m.id_magasin = f.id_magasin WHERE m.ville = c.ville) AS total_direct
FROM par_cat c GROUP BY c.ville ORDER BY c.ville;

\echo '--- B. Le nombre de livraisons N EST PAS additif sur la catégorie : la somme dépasse le vrai nombre'
WITH par_cat AS (
  SELECT m.ville, p.categorie, count(DISTINCT f.num_bon) AS nb
  FROM fait_livraison f JOIN dim_magasin m ON m.id_magasin = f.id_magasin JOIN dim_produit p ON p.id_produit = f.id_produit
  GROUP BY 1, 2)
SELECT c.ville, sum(c.nb) AS somme_des_categories,
       (SELECT count(DISTINCT f.num_bon) FROM fait_livraison f JOIN dim_magasin m ON m.id_magasin = f.id_magasin WHERE m.ville = c.ville) AS vrai_nb_livraisons
FROM par_cat c GROUP BY c.ville ORDER BY c.ville;

\echo '--- C. Total général : somme des 10 villes (additif, car un bon appartient à une seule ville) mais pas des 6 catégories'
SELECT (SELECT count(DISTINCT num_bon) FROM fait_livraison) AS vrai_total,
       (SELECT sum(nb) FROM (SELECT p.categorie, count(DISTINCT f.num_bon) nb FROM fait_livraison f JOIN dim_produit p ON p.id_produit = f.id_produit GROUP BY 1) x) AS somme_des_6_categories,
       (SELECT sum(nb) FROM (SELECT m.ville, count(DISTINCT f.num_bon) nb FROM fait_livraison f JOIN dim_magasin m ON m.id_magasin = f.id_magasin GROUP BY 1) x) AS somme_des_10_villes;
