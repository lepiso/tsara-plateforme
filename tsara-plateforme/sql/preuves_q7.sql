-- =====================================================================
-- Q7 : preuves par requêtes (à lancer après un chargement)
--   psql -h localhost -U tsara -d entrepot -f sql/preuves_q7.sql
-- =====================================================================

-- (a) Lignes reçues = lignes chargées + lignes rejetées  (la colonne `ok` doit être true)
SELECT (SELECT count(*) FROM stg_livraison)                                         AS recues,
       (SELECT count(*) FROM fait_livraison)                                        AS chargees,
       (SELECT count(*) FROM rejet WHERE table_source = 'stg_livraison')            AS rejetees,
       (SELECT count(*) FROM stg_livraison)
         = (SELECT count(*) FROM fait_livraison)
         + (SELECT count(*) FROM rejet WHERE table_source = 'stg_livraison')        AS ok;

-- Détail des rejets par motif (sert aussi au bilan qualité de la Q9)
SELECT motif, count(*) AS lignes,
       round(100.0 * count(*) / (SELECT count(*) FROM stg_livraison), 2) AS pct_des_recues
FROM rejet WHERE table_source = 'stg_livraison' GROUP BY motif ORDER BY lignes DESC;

-- (b) Idempotence : relancer le chargement ne change rien (0 chargée, 0 rejetée)
SELECT * FROM charger_livraisons();
SELECT count(*) AS lignes_dans_le_fait FROM fait_livraison;     -- inchangé

-- Idempotence, cas "même fichier reçu deux fois" : on réinjecte un fichier déjà traité.
-- Résultat attendu : 0 ligne de plus dans fait_livraison ; les lignes réinjectées sont rejetées (DOUBLON).
--   INSERT INTO stg_livraison (nom_fichier, num_bon, date_livraison, ref_magasin, ref_produit, quantite)
--   SELECT nom_fichier, num_bon, date_livraison, ref_magasin, ref_produit, quantite
--   FROM stg_livraison WHERE nom_fichier = 'livraisons_2026-10-01.json';
--   SELECT * FROM charger_livraisons();

-- (c) Une seule livraison par jour et par magasin : cette requête doit renvoyer 0 ligne
SELECT dm.ref_magasin, t.date_complete, count(DISTINCT f.num_bon) AS nb_bons
FROM fait_livraison f
JOIN dim_magasin dm ON dm.id_magasin = f.id_magasin
JOIN dim_temps   t  ON t.id_date     = f.id_date
GROUP BY dm.ref_magasin, t.date_complete
HAVING count(DISTINCT f.num_bon) > 1;

-- Question du TP1 : quantité livrée par ville et par catégorie
SELECT dm.ville, dp.categorie, sum(f.quantite) AS quantite_livree
FROM fait_livraison f
JOIN dim_magasin dm ON dm.id_magasin = f.id_magasin
JOIN dim_produit dp ON dp.id_produit = f.id_produit
GROUP BY dm.ville, dp.categorie
ORDER BY dm.ville, dp.categorie;
