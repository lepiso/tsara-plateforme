-- TP3 Q12, étape 2 : mesurer la question (a) filtrée sur novembre 2026, avant et après chaque optimisation
-- Chaque mesure = temps d'exécution rapporté par EXPLAIN ANALYZE (2e exécution, cache chaud).
\set ON_ERROR_STOP on
\pset format unaligned
\pset tuples_only on

\echo '=== 0. AVANT : aucune optimisation (balayage complet de la table)'
SET max_parallel_workers_per_gather = 0;  -- mesure à armes égales : un seul processus
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY ON) SELECT m.ville, p.categorie, sum(f.quantite)
FROM perf.fait_base f JOIN dim_magasin m ON m.id_magasin = f.id_magasin JOIN dim_produit p ON p.id_produit = f.id_produit
WHERE f.id_date BETWEEN 20261101 AND 20261130 GROUP BY 1, 2 \g /dev/null
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY ON) SELECT m.ville, p.categorie, sum(f.quantite)
FROM perf.fait_base f JOIN dim_magasin m ON m.id_magasin = f.id_magasin JOIN dim_produit p ON p.id_produit = f.id_produit
WHERE f.id_date BETWEEN 20261101 AND 20261130 GROUP BY 1, 2 \g |grep -E "Execution Time|Seq Scan|Index"

\echo '=== 1. Optimisation 1 : index couvrant (id_date) INCLUDE (colonnes lues)'
\timing off
CREATE INDEX ix_perf_date_couvrant ON perf.fait_base (id_date) INCLUDE (id_magasin, id_produit, quantite);
VACUUM ANALYZE perf.fait_base;   -- nécessaire pour un balayage d'index seul (Index Only Scan)
SELECT pg_size_pretty(pg_relation_size('perf.ix_perf_date_couvrant')) AS taille_index, pg_size_pretty(pg_relation_size('perf.fait_base')) AS taille_table;
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY ON) SELECT m.ville, p.categorie, sum(f.quantite)
FROM perf.fait_base f JOIN dim_magasin m ON m.id_magasin = f.id_magasin JOIN dim_produit p ON p.id_produit = f.id_produit
WHERE f.id_date BETWEEN 20261101 AND 20261130 GROUP BY 1, 2 \g /dev/null
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY ON) SELECT m.ville, p.categorie, sum(f.quantite)
FROM perf.fait_base f JOIN dim_magasin m ON m.id_magasin = f.id_magasin JOIN dim_produit p ON p.id_produit = f.id_produit
WHERE f.id_date BETWEEN 20261101 AND 20261130 GROUP BY 1, 2 \g |grep -E "Execution Time|Seq Scan|Index"

\echo '=== 2. Optimisation 2 : partitionnement par mois (60 partitions), sans l index de l optimisation 1'
CREATE TABLE perf.fait_part (LIKE perf.fait_base) PARTITION BY RANGE (id_date);
DO $$
DECLARE d date := date '2026-01-01';
BEGIN
  WHILE d < date '2031-01-01' LOOP
    EXECUTE format('CREATE TABLE perf.fait_part_%s PARTITION OF perf.fait_part FOR VALUES FROM (%s) TO (%s)',
      to_char(d,'YYYYMM'), to_char(d,'YYYYMMDD'), to_char(d + interval '1 month','YYYYMMDD'));
    d := (d + interval '1 month')::date;
  END LOOP;
END $$;
INSERT INTO perf.fait_part SELECT * FROM perf.fait_base;
VACUUM ANALYZE perf.fait_part;
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY ON) SELECT m.ville, p.categorie, sum(f.quantite)
FROM perf.fait_part f JOIN dim_magasin m ON m.id_magasin = f.id_magasin JOIN dim_produit p ON p.id_produit = f.id_produit
WHERE f.id_date BETWEEN 20261101 AND 20261130 GROUP BY 1, 2 \g /dev/null
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY ON) SELECT m.ville, p.categorie, sum(f.quantite)
FROM perf.fait_part f JOIN dim_magasin m ON m.id_magasin = f.id_magasin JOIN dim_produit p ON p.id_produit = f.id_produit
WHERE f.id_date BETWEEN 20261101 AND 20261130 GROUP BY 1, 2 \g |grep -E "Execution Time|Seq Scan|Index"

\echo '=== 3. Optimisation 3 : vue matérialisée (pré-agrégation mois x ville x catégorie)'
CREATE MATERIALIZED VIEW perf.mv_mois_ville_categorie AS
SELECT t.annee, t.mois, m.ville, p.categorie, sum(f.quantite) AS quantite, count(*) AS nb_lignes
FROM perf.fait_base f JOIN dim_temps t ON t.id_date = f.id_date
JOIN dim_magasin m ON m.id_magasin = f.id_magasin JOIN dim_produit p ON p.id_produit = f.id_produit
GROUP BY 1, 2, 3, 4;
CREATE UNIQUE INDEX ux_mv_mvc ON perf.mv_mois_ville_categorie (annee, mois, ville, categorie);
ANALYZE perf.mv_mois_ville_categorie;
SELECT (SELECT count(*) FROM perf.mv_mois_ville_categorie) AS lignes_vue, pg_size_pretty(pg_total_relation_size('perf.mv_mois_ville_categorie')) AS taille_vue;
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY ON) SELECT ville, categorie, quantite FROM perf.mv_mois_ville_categorie WHERE annee = 2026 AND mois = 11 \g /dev/null
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY ON) SELECT ville, categorie, quantite FROM perf.mv_mois_ville_categorie WHERE annee = 2026 AND mois = 11 \g |grep -E "Execution Time|Seq Scan|Index"

\echo '=== 4. Coût de rafraîchissement de la vue (à payer à chaque nouveau chargement)'
\timing on
REFRESH MATERIALIZED VIEW perf.mv_mois_ville_categorie;
\timing off
