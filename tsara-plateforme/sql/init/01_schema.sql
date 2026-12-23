-- =====================================================================
-- Entrepôt Tsara Distribution : schéma en étoile + tables techniques
-- Exécuté automatiquement au premier démarrage de PostgreSQL.
--
-- Principe : NiFi transporte les données brutes jusqu'aux tables stg_*
-- (zone de préparation, tout en TEXTE pour que rien ne soit refusé à
-- l'arrivée). Les contrôles et le chargement sont faits ici, en SQL
-- (voir 02_fonctions.sql) : c'est de l'ELT.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. DIMENSIONS (clés de substitution = colonnes id_*, sans sens métier)
-- ---------------------------------------------------------------------

-- Dimension temps : aucun fichier ne la fournit, on la GÉNÈRE en SQL.
-- (Exception classique : la clé AAAAMMJJ est lisible, usage courant pour le temps.)
CREATE TABLE dim_temps (
    id_date        integer  PRIMARY KEY,          -- ex. 20261015
    date_complete  date     NOT NULL UNIQUE,
    annee          smallint NOT NULL,
    trimestre      smallint NOT NULL,
    mois           smallint NOT NULL,
    nom_mois       text     NOT NULL,
    jour           smallint NOT NULL,
    jour_semaine   smallint NOT NULL,             -- 1 = lundi ... 7 = dimanche
    nom_jour       text     NOT NULL,
    est_dimanche   boolean  NOT NULL
);

INSERT INTO dim_temps
SELECT to_char(d, 'YYYYMMDD')::int,
       d::date,
       extract(year    FROM d),
       extract(quarter FROM d),
       extract(month   FROM d),
       (ARRAY['janvier','février','mars','avril','mai','juin','juillet','août',
              'septembre','octobre','novembre','décembre'])[extract(month FROM d)::int],
       extract(day     FROM d),
       extract(isodow  FROM d),
       (ARRAY['lundi','mardi','mercredi','jeudi','vendredi','samedi','dimanche'])[extract(isodow FROM d)::int],
       extract(isodow  FROM d) = 7
FROM generate_series(date '2026-01-01', date '2030-12-31', interval '1 day') AS d;

-- Fournisseur : historique de TYPE 1 (on écrase le nom s'il change)
CREATE TABLE dim_fournisseur (
    id_fournisseur  integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    ref_fournisseur text    NOT NULL UNIQUE,      -- clé naturelle (code de l'ERP)
    nom_fournisseur text    NOT NULL
);

-- Magasin : historique MIXTE
--   nom_magasin       -> type 1 (correction de libellé : on écrase sur toutes les versions)
--   ville, region     -> type 2 (changement qui modifie les analyses : nouvelle version datée)
CREATE TABLE dim_magasin (
    id_magasin   integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,   -- une ligne = UNE VERSION
    ref_magasin  text    NOT NULL,
    nom_magasin  text    NOT NULL,
    ville        text    NOT NULL,
    region       text    NOT NULL,
    date_debut   date    NOT NULL,
    date_fin     date    NOT NULL DEFAULT date '9999-12-31',
    est_actuel   boolean NOT NULL DEFAULT true
);
CREATE UNIQUE INDEX ux_dim_magasin_actuel ON dim_magasin (ref_magasin) WHERE est_actuel;
CREATE INDEX ix_dim_magasin_ref ON dim_magasin (ref_magasin, date_debut, date_fin);

-- Produit : historique MIXTE
--   libelle_produit        -> type 1
--   categorie, fournisseur -> type 2
CREATE TABLE dim_produit (
    id_produit      integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    ref_produit     text    NOT NULL,
    libelle_produit text    NOT NULL,
    categorie       text    NOT NULL,
    id_fournisseur  integer NOT NULL REFERENCES dim_fournisseur,
    date_debut      date    NOT NULL,
    date_fin        date    NOT NULL DEFAULT date '9999-12-31',
    est_actuel      boolean NOT NULL DEFAULT true
);
CREATE UNIQUE INDEX ux_dim_produit_actuel ON dim_produit (ref_produit) WHERE est_actuel;
CREATE INDEX ix_dim_produit_ref ON dim_produit (ref_produit, date_debut, date_fin);

-- ---------------------------------------------------------------------
-- 2. ZONE DE PRÉPARATION : tout en texte, une ligne = une ligne reçue.
--    nom_fichier = traçabilité vers le fichier d'origine.
--    statut : NOUVEAU (reçue) -> CHARGE ou REJETE (après contrôle)
-- ---------------------------------------------------------------------
CREATE TABLE stg_fournisseur (
    id_stg          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nom_fichier     text NOT NULL,
    ref_fournisseur text, nom_fournisseur text,
    date_reception  timestamptz NOT NULL DEFAULT now(),
    statut          text NOT NULL DEFAULT 'NOUVEAU' CHECK (statut IN ('NOUVEAU','CHARGE','REJETE')),
    motif           text
);
CREATE TABLE stg_magasin (
    id_stg          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nom_fichier     text NOT NULL,
    ref_magasin text, nom_magasin text, ville text, region text,
    date_reception  timestamptz NOT NULL DEFAULT now(),
    statut          text NOT NULL DEFAULT 'NOUVEAU' CHECK (statut IN ('NOUVEAU','CHARGE','REJETE')),
    motif           text
);
CREATE TABLE stg_produit (
    id_stg          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nom_fichier     text NOT NULL,
    ref_produit text, libelle_produit text, categorie text, ref_fournisseur text,
    date_reception  timestamptz NOT NULL DEFAULT now(),
    statut          text NOT NULL DEFAULT 'NOUVEAU' CHECK (statut IN ('NOUVEAU','CHARGE','REJETE')),
    motif           text
);
-- Livraisons : structure APLATIE par NiFi (un bon x une ligne = une ligne ici)
CREATE TABLE stg_livraison (
    id_stg          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nom_fichier     text NOT NULL,
    num_bon text, date_livraison text, ref_magasin text, ref_produit text, quantite text,
    date_reception  timestamptz NOT NULL DEFAULT now(),
    statut          text NOT NULL DEFAULT 'NOUVEAU' CHECK (statut IN ('NOUVEAU','CHARGE','REJETE')),
    motif           text
);
CREATE INDEX ix_stg_livraison_statut ON stg_livraison (statut);

-- ---------------------------------------------------------------------
-- 3. TABLE DE FAITS : grain = un produit livré sur un bon de livraison
-- ---------------------------------------------------------------------
CREATE TABLE fait_livraison (
    id_livraison    bigint  GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    id_date         integer NOT NULL REFERENCES dim_temps,
    id_magasin      integer NOT NULL REFERENCES dim_magasin,    -- version valable à la date de livraison
    id_produit      integer NOT NULL REFERENCES dim_produit,    -- idem
    id_fournisseur  integer NOT NULL REFERENCES dim_fournisseur,
    num_bon         text    NOT NULL,                           -- dimension dégénérée
    ref_produit     text    NOT NULL,                           -- clé naturelle gardée pour l'IDEMPOTENCE
    quantite        integer NOT NULL CHECK (quantite > 0),      -- indicateur (additif)
    correction      text,                                       -- correction automatique appliquée, le cas échéant
    id_stg          bigint  NOT NULL REFERENCES stg_livraison,  -- ligne reçue d'origine
    nom_fichier     text    NOT NULL,                           -- fichier d'origine
    date_chargement timestamptz NOT NULL DEFAULT now(),
    -- IDEMPOTENCE : un même (bon, produit) ne peut exister qu'une fois, quoi qu'il arrive
    CONSTRAINT ux_fait_bon_produit UNIQUE (num_bon, ref_produit)
);
-- Index de base pour les jointures (les optimisations de la Q12 viendront en plus)
CREATE INDEX ix_fait_date ON fait_livraison (id_date);

-- ---------------------------------------------------------------------
-- 4. TABLES TECHNIQUES : rejets et journal des fichiers
-- ---------------------------------------------------------------------
-- Toute ligne écartée est conservée ici avec son MOTIF et sa donnée d'origine.
CREATE TABLE rejet (
    id_rejet     bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    table_source text   NOT NULL,       -- stg_livraison, stg_magasin ...
    id_stg       bigint NOT NULL,
    nom_fichier  text   NOT NULL,
    motif        text   NOT NULL,
    donnee       jsonb  NOT NULL,       -- la ligne telle que reçue
    date_rejet   timestamptz NOT NULL DEFAULT now()
);

-- NiFi y écrit un événement par fichier (reçu, archivé, rejeté).
-- Un fichier ILLISIBLE n'atteint jamais les tables stg_* : il est tracé ici.
CREATE TABLE journal_fichier (
    id_journal   bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nom_fichier  text NOT NULL,
    type_fichier text NOT NULL CHECK (type_fichier IN ('referentiel','livraison')),
    statut       text NOT NULL CHECK (statut IN ('RECU','ARCHIVE','REJETE')),
    motif        text,
    empreinte    text,                  -- hash du contenu : détecte le même fichier reçu deux fois
    date_evt     timestamptz NOT NULL DEFAULT now()
);
