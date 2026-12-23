-- TP3 Q12, étape 1 : générer 3 millions de lignes de faits SYNTHÉTIQUES, dans un schéma à part (perf)
-- Le vrai entrepôt (schéma public) n'est PAS touché.
DROP SCHEMA IF EXISTS perf CASCADE;
CREATE SCHEMA perf;

-- Table de base : même forme que fait_livraison, sans index (c'est le point de départ à mesurer)
CREATE TABLE perf.fait_base (
    id_date integer NOT NULL, id_magasin integer NOT NULL, id_produit integer NOT NULL,
    id_fournisseur integer NOT NULL, num_bon text NOT NULL, quantite integer NOT NULL
);

-- Un bon = 5 lignes qui partagent magasin et date ; 600 000 bons x 5 lignes = 3 000 000 lignes
SELECT setseed(0.42);
WITH jours AS (SELECT array_agg(id_date ORDER BY id_date) a FROM dim_temps WHERE NOT est_dimanche),
     mags  AS (SELECT array_agg(id_magasin) a FROM dim_magasin WHERE est_actuel),
     prods AS (SELECT array_agg(id_produit) a, array_agg(id_fournisseur) f FROM dim_produit WHERE est_actuel),
     bons  AS (
       SELECT b,
              (SELECT a FROM jours)[1 + floor(random() * cardinality((SELECT a FROM jours)))::int] AS id_date,
              (SELECT a FROM mags )[1 + floor(random() * cardinality((SELECT a FROM mags )))::int] AS id_magasin
       FROM generate_series(1, 600000) b),
     lignes AS (
       SELECT bons.*, l, 1 + floor(random() * cardinality((SELECT a FROM prods)))::int AS ip
       FROM bons, generate_series(1, 5) l)
INSERT INTO perf.fait_base
SELECT id_date, id_magasin, (SELECT a FROM prods)[ip], (SELECT f FROM prods)[ip],
       'SYN-' || b, 1 + floor(random() * 120)::int
FROM lignes;

ANALYZE perf.fait_base;
SELECT count(*) AS lignes, min(id_date), max(id_date), count(DISTINCT num_bon) AS bons FROM perf.fait_base;
