-- =====================================================================
-- Contrôles et chargement (ELT) : toute la logique métier est ICI, en SQL.
-- NiFi n'a qu'à lancer, après avoir rempli les tables stg_* :
--     SELECT * FROM charger_referentiels();
--     SELECT * FROM charger_livraisons();
--
-- Garanties :
--   * AUCUNE PERTE   : chaque ligne stg_* devient CHARGE ou REJETE (+ ligne dans `rejet` avec motif)
--   * TRAÇABILITÉ    : id_stg et nom_fichier suivent la ligne jusqu'au fait ou au rejet
--   * IDEMPOTENCE    : seules les lignes au statut NOUVEAU sont traitées ; un doublon de
--                      (num_bon, produit) est rejeté ; une contrainte UNIQUE sert de filet
--   * AUTOMATISATION : appelable sans intervention après chaque dépôt de fichier
-- =====================================================================

-- Convertit un texte en date si (et seulement si) il a un format reconnu, sinon NULL.
CREATE OR REPLACE FUNCTION date_sure(txt text) RETURNS date
LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE t text := btrim(txt);
BEGIN
    IF t ~ '^\d{4}-\d{2}-\d{2}$' THEN RETURN to_date(t, 'YYYY-MM-DD');
    ELSIF t ~ '^\d{2}/\d{2}/\d{4}$' THEN RETURN to_date(t, 'DD/MM/YYYY');
    END IF;
    RETURN NULL;
EXCEPTION WHEN others THEN
    RETURN NULL;          -- date impossible, ex. 31/02/2026
END $$;


-- =====================================================================
-- RÉFÉRENTIELS : fournisseur (type 1), puis magasin et produit (historique mixte)
-- Hypothèse : chaque envoi est un instantané complet ; en cas de plusieurs versions
-- d'un même code dans la zone de préparation, la plus récente gagne.
-- =====================================================================
CREATE OR REPLACE FUNCTION charger_referentiels()
RETURNS TABLE (dimension text, lignes_chargees int, lignes_rejetees int)
LANGUAGE plpgsql AS $$
DECLARE n_ok int; n_rej int;
BEGIN
    PERFORM pg_advisory_xact_lock(41);
    -- tables de travail : normalement supprimées en fin de transaction, on nettoie si on est rappelé dans la même
    IF to_regclass('pg_temp.w_f') IS NOT NULL THEN DROP TABLE pg_temp.w_f; END IF;
    IF to_regclass('pg_temp.w_m') IS NOT NULL THEN DROP TABLE pg_temp.w_m; END IF;
    IF to_regclass('pg_temp.w_p') IS NOT NULL THEN DROP TABLE pg_temp.w_p; END IF;

    ------------------------------------------------------------------ fournisseur (type 1)
    CREATE TEMP TABLE w_f ON COMMIT DROP AS
    SELECT id_stg, nom_fichier,
           upper(btrim(ref_fournisseur)) AS ref_fournisseur,
           btrim(nom_fournisseur)        AS nom_fournisseur,
           CASE WHEN coalesce(btrim(ref_fournisseur), '') = '' THEN 'CLE_VIDE'
                WHEN coalesce(btrim(nom_fournisseur), '') = '' THEN 'NOM_VIDE' END AS motif,
           0 AS rang
    FROM stg_fournisseur WHERE statut = 'NOUVEAU';
    -- plusieurs lignes pour le même code : on garde la plus récente parmi les valides
    UPDATE w_f x SET rang = r.rang
    FROM (SELECT id_stg, row_number() OVER (PARTITION BY ref_fournisseur
                                            ORDER BY (motif IS NOT NULL), id_stg DESC) AS rang
          FROM w_f) r WHERE x.id_stg = r.id_stg;
    UPDATE w_f SET motif = 'REMPLACE_PAR_VERSION_PLUS_RECENTE' WHERE motif IS NULL AND rang > 1;

    INSERT INTO dim_fournisseur (ref_fournisseur, nom_fournisseur)
    SELECT ref_fournisseur, nom_fournisseur FROM w_f WHERE motif IS NULL
    ON CONFLICT (ref_fournisseur) DO UPDATE                     -- TYPE 1 : on écrase
        SET nom_fournisseur = EXCLUDED.nom_fournisseur
        WHERE dim_fournisseur.nom_fournisseur IS DISTINCT FROM EXCLUDED.nom_fournisseur;

    INSERT INTO rejet (table_source, id_stg, nom_fichier, motif, donnee)
    SELECT 'stg_fournisseur', s.id_stg, s.nom_fichier, w.motif, to_jsonb(s)
    FROM w_f w JOIN stg_fournisseur s USING (id_stg) WHERE w.motif IS NOT NULL;
    GET DIAGNOSTICS n_rej = ROW_COUNT;
    UPDATE stg_fournisseur s SET statut = CASE WHEN w.motif IS NULL THEN 'CHARGE' ELSE 'REJETE' END, motif = w.motif
    FROM w_f w WHERE s.id_stg = w.id_stg;
    SELECT count(*) INTO n_ok FROM w_f WHERE motif IS NULL;
    dimension := 'fournisseur'; lignes_chargees := n_ok; lignes_rejetees := n_rej; RETURN NEXT;

    ------------------------------------------------------------------ magasin (nom = type 1 ; ville, région = type 2)
    CREATE TEMP TABLE w_m ON COMMIT DROP AS
    SELECT id_stg, nom_fichier,
           upper(btrim(ref_magasin)) AS ref_magasin, btrim(nom_magasin) AS nom_magasin,
           btrim(ville) AS ville, btrim(region) AS region,
           CASE WHEN coalesce(btrim(ref_magasin), '') = '' THEN 'CLE_VIDE'
                WHEN coalesce(btrim(nom_magasin), '') = '' OR coalesce(btrim(ville), '') = ''
                  OR coalesce(btrim(region), '') = '' THEN 'CHAMP_VIDE' END AS motif,
           0 AS rang
    FROM stg_magasin WHERE statut = 'NOUVEAU';
    UPDATE w_m x SET rang = r.rang
    FROM (SELECT id_stg, row_number() OVER (PARTITION BY ref_magasin
                                            ORDER BY (motif IS NOT NULL), id_stg DESC) AS rang
          FROM w_m) r WHERE x.id_stg = r.id_stg;
    UPDATE w_m SET motif = 'REMPLACE_PAR_VERSION_PLUS_RECENTE' WHERE motif IS NULL AND rang > 1;

    -- type 1 : le nom est corrigé sur TOUTES les versions
    UPDATE dim_magasin d SET nom_magasin = w.nom_magasin
    FROM w_m w WHERE w.motif IS NULL AND d.ref_magasin = w.ref_magasin
                 AND d.nom_magasin IS DISTINCT FROM w.nom_magasin;
    -- type 2 : si la ville ou la région change, on FERME la version actuelle...
    UPDATE dim_magasin d SET date_fin = current_date - 1, est_actuel = false
    FROM w_m w WHERE w.motif IS NULL AND d.ref_magasin = w.ref_magasin AND d.est_actuel
                 AND (d.ville, d.region) IS DISTINCT FROM (w.ville, w.region);
    -- ... et on OUVRE une nouvelle version (aussi pour un magasin jamais vu).
    -- Premier chargement : la version couvre tout le passé (1900) pour que les anciennes
    -- livraisons retrouvent leur magasin.
    INSERT INTO dim_magasin (ref_magasin, nom_magasin, ville, region, date_debut)
    SELECT w.ref_magasin, w.nom_magasin, w.ville, w.region,
           CASE WHEN EXISTS (SELECT 1 FROM dim_magasin d WHERE d.ref_magasin = w.ref_magasin)
                THEN current_date ELSE date '1900-01-01' END
    FROM w_m w
    WHERE w.motif IS NULL
      AND NOT EXISTS (SELECT 1 FROM dim_magasin d WHERE d.ref_magasin = w.ref_magasin AND d.est_actuel);

    INSERT INTO rejet (table_source, id_stg, nom_fichier, motif, donnee)
    SELECT 'stg_magasin', s.id_stg, s.nom_fichier, w.motif, to_jsonb(s)
    FROM w_m w JOIN stg_magasin s USING (id_stg) WHERE w.motif IS NOT NULL;
    GET DIAGNOSTICS n_rej = ROW_COUNT;
    UPDATE stg_magasin s SET statut = CASE WHEN w.motif IS NULL THEN 'CHARGE' ELSE 'REJETE' END, motif = w.motif
    FROM w_m w WHERE s.id_stg = w.id_stg;
    SELECT count(*) INTO n_ok FROM w_m WHERE motif IS NULL;
    dimension := 'magasin'; lignes_chargees := n_ok; lignes_rejetees := n_rej; RETURN NEXT;

    ------------------------------------------------------------------ produit (libellé = type 1 ; catégorie, fournisseur = type 2)
    CREATE TEMP TABLE w_p ON COMMIT DROP AS
    SELECT s.id_stg, s.nom_fichier,
           upper(btrim(s.ref_produit)) AS ref_produit, btrim(s.libelle_produit) AS libelle_produit,
           btrim(s.categorie) AS categorie, f.id_fournisseur,
           CASE WHEN coalesce(btrim(s.ref_produit), '') = '' THEN 'CLE_VIDE'
                WHEN coalesce(btrim(s.libelle_produit), '') = '' OR coalesce(btrim(s.categorie), '') = '' THEN 'CHAMP_VIDE'
                WHEN f.id_fournisseur IS NULL THEN 'FOURNISSEUR_INCONNU' END AS motif,
           0 AS rang
    FROM stg_produit s
    LEFT JOIN dim_fournisseur f ON f.ref_fournisseur = upper(btrim(s.ref_fournisseur))
    WHERE s.statut = 'NOUVEAU';
    UPDATE w_p x SET rang = r.rang
    FROM (SELECT id_stg, row_number() OVER (PARTITION BY ref_produit
                                            ORDER BY (motif IS NOT NULL), id_stg DESC) AS rang
          FROM w_p) r WHERE x.id_stg = r.id_stg;
    UPDATE w_p SET motif = 'REMPLACE_PAR_VERSION_PLUS_RECENTE' WHERE motif IS NULL AND rang > 1;

    UPDATE dim_produit d SET libelle_produit = w.libelle_produit                        -- type 1
    FROM w_p w WHERE w.motif IS NULL AND d.ref_produit = w.ref_produit
                 AND d.libelle_produit IS DISTINCT FROM w.libelle_produit;
    UPDATE dim_produit d SET date_fin = current_date - 1, est_actuel = false             -- type 2 : fermer
    FROM w_p w WHERE w.motif IS NULL AND d.ref_produit = w.ref_produit AND d.est_actuel
                 AND (d.categorie, d.id_fournisseur) IS DISTINCT FROM (w.categorie, w.id_fournisseur);
    INSERT INTO dim_produit (ref_produit, libelle_produit, categorie, id_fournisseur, date_debut)  -- type 2 : ouvrir
    SELECT w.ref_produit, w.libelle_produit, w.categorie, w.id_fournisseur,
           CASE WHEN EXISTS (SELECT 1 FROM dim_produit d WHERE d.ref_produit = w.ref_produit)
                THEN current_date ELSE date '1900-01-01' END
    FROM w_p w
    WHERE w.motif IS NULL
      AND NOT EXISTS (SELECT 1 FROM dim_produit d WHERE d.ref_produit = w.ref_produit AND d.est_actuel);

    INSERT INTO rejet (table_source, id_stg, nom_fichier, motif, donnee)
    SELECT 'stg_produit', s.id_stg, s.nom_fichier, w.motif, to_jsonb(s)
    FROM w_p w JOIN stg_produit s USING (id_stg) WHERE w.motif IS NOT NULL;
    GET DIAGNOSTICS n_rej = ROW_COUNT;
    UPDATE stg_produit s SET statut = CASE WHEN w.motif IS NULL THEN 'CHARGE' ELSE 'REJETE' END, motif = w.motif
    FROM w_p w WHERE s.id_stg = w.id_stg;
    SELECT count(*) INTO n_ok FROM w_p WHERE motif IS NULL;
    dimension := 'produit'; lignes_chargees := n_ok; lignes_rejetees := n_rej; RETURN NEXT;
END $$;


-- =====================================================================
-- LIVRAISONS : contrôles (corriger ou rejeter) puis chargement de la table de faits
-- =====================================================================
CREATE OR REPLACE FUNCTION charger_livraisons()
RETURNS TABLE (lignes_chargees int, lignes_rejetees int)
LANGUAGE plpgsql AS $$
DECLARE n_ok int := 0; n_rej int := 0;
BEGIN
    PERFORM pg_advisory_xact_lock(42);              -- un seul chargement à la fois
    IF to_regclass('pg_temp.w_livraison') IS NOT NULL THEN DROP TABLE pg_temp.w_livraison; END IF;

    -- ÉTAPE 1 : CORRIGER ce qui peut l'être sans ambiguïté (normalisation).
    CREATE TEMP TABLE w_livraison ON COMMIT DROP AS
    SELECT s.id_stg, s.nom_fichier,
           btrim(s.num_bon)                  AS num_bon,
           upper(btrim(s.ref_magasin))       AS ref_magasin,      -- correction : casse et espaces
           upper(btrim(s.ref_produit))       AS ref_produit,
           CASE
             WHEN btrim(s.date_livraison) ~ '^\d{4}-\d{2}-\d{2}$' THEN date_sure(s.date_livraison)
             -- date jj/mm/aaaa : corrigée SEULEMENT si elle confirme la date du nom de fichier
             WHEN date_sure(s.date_livraison) IS NOT NULL
              AND date_sure(s.date_livraison) = date_sure(substring(s.nom_fichier from '(\d{4}-\d{2}-\d{2})'))
                  THEN date_sure(s.date_livraison)
           END                               AS date_livraison,
           CASE WHEN btrim(s.quantite) ~ '^[0-9]{1,9}$' THEN btrim(s.quantite)::int END AS quantite,
           nullif(concat_ws(', ',
               CASE WHEN btrim(s.date_livraison) !~ '^\d{4}-\d{2}-\d{2}$' THEN 'date jj/mm/aaaa' END,
               CASE WHEN s.ref_magasin <> upper(btrim(s.ref_magasin))
                      OR s.ref_produit <> upper(btrim(s.ref_produit)) THEN 'casse/espaces' END), '') AS correction,
           NULL::text AS motif
    FROM stg_livraison s
    WHERE s.statut = 'NOUVEAU';

    -- ÉTAPE 2 : REJETER avec un motif écrit (la première règle violée gagne).
    UPDATE w_livraison w SET motif = CASE
        WHEN num_bon IS NULL OR num_bon !~ '^BL-\d{4}-\d{6}$'            THEN 'NUM_BON_INVALIDE'
        WHEN date_livraison IS NULL                                       THEN 'DATE_INVALIDE'
        WHEN NOT EXISTS (SELECT 1 FROM dim_temps t WHERE t.date_complete = w.date_livraison)
                                                                          THEN 'DATE_HORS_CALENDRIER'
        WHEN extract(isodow FROM date_livraison) = 7                      THEN 'LIVRAISON_UN_DIMANCHE'
        WHEN NOT EXISTS (SELECT 1 FROM dim_magasin m WHERE m.ref_magasin = w.ref_magasin) THEN 'MAGASIN_INCONNU'
        WHEN NOT EXISTS (SELECT 1 FROM dim_produit p WHERE p.ref_produit = w.ref_produit) THEN 'PRODUIT_INCONNU'
        WHEN quantite IS NULL OR quantite <= 0                            THEN 'QUANTITE_INVALIDE'
    END;

    -- Doublon : même (bon, produit) déjà chargé, ou déjà vu plus tôt dans ce lot (le premier arrivé gagne).
    UPDATE w_livraison w SET motif = 'DOUBLON'
    WHERE w.motif IS NULL AND (
          EXISTS (SELECT 1 FROM fait_livraison f WHERE f.num_bon = w.num_bon AND f.ref_produit = w.ref_produit)
       OR w.id_stg <> (SELECT min(x.id_stg) FROM w_livraison x
                       WHERE x.motif IS NULL AND x.num_bon = w.num_bon AND x.ref_produit = w.ref_produit));

    -- Règle de gestion (TP1) : une seule livraison par jour et par magasin.
    -- Le bon déjà chargé l'emporte ; sinon, dans le lot, le plus petit numéro de bon.
    UPDATE w_livraison w SET motif = 'BON_MULTIPLE_MAGASIN_JOUR'
    WHERE w.motif IS NULL AND w.num_bon <> coalesce(
        (SELECT min(f.num_bon) FROM fait_livraison f
           JOIN dim_magasin dm ON dm.id_magasin = f.id_magasin
           JOIN dim_temps   t  ON t.id_date     = f.id_date
          WHERE dm.ref_magasin = w.ref_magasin AND t.date_complete = w.date_livraison),
        (SELECT min(x.num_bon) FROM w_livraison x
          WHERE x.motif IS NULL AND x.ref_magasin = w.ref_magasin AND x.date_livraison = w.date_livraison));

    -- ÉTAPE 3 : CHARGER les lignes valides. Chaque ligne retrouve la version de magasin
    -- et de produit VALABLE à la date de livraison (c'est ce qui rend le type 2 utile).
    INSERT INTO fait_livraison (id_date, id_magasin, id_produit, id_fournisseur,
                                num_bon, ref_produit, quantite, correction, id_stg, nom_fichier)
    SELECT t.id_date, dm.id_magasin, dp.id_produit, dp.id_fournisseur,
           w.num_bon, w.ref_produit, w.quantite, w.correction, w.id_stg, w.nom_fichier
    FROM w_livraison w
    JOIN dim_temps   t  ON t.date_complete = w.date_livraison
    JOIN dim_magasin dm ON dm.ref_magasin  = w.ref_magasin AND w.date_livraison BETWEEN dm.date_debut AND dm.date_fin
    JOIN dim_produit dp ON dp.ref_produit  = w.ref_produit AND w.date_livraison BETWEEN dp.date_debut AND dp.date_fin
    WHERE w.motif IS NULL;
    GET DIAGNOSTICS n_ok = ROW_COUNT;

    -- Filet de sécurité : une ligne valide qui n'a pas pu être chargée ne doit jamais disparaître.
    UPDATE w_livraison w SET motif = 'ERREUR_CHARGEMENT'
    WHERE w.motif IS NULL AND NOT EXISTS (SELECT 1 FROM fait_livraison f WHERE f.id_stg = w.id_stg);

    -- ÉTAPE 4 : tracer les rejets et fermer le statut des lignes reçues.
    INSERT INTO rejet (table_source, id_stg, nom_fichier, motif, donnee)
    SELECT 'stg_livraison', s.id_stg, s.nom_fichier, w.motif, to_jsonb(s)
    FROM w_livraison w JOIN stg_livraison s USING (id_stg) WHERE w.motif IS NOT NULL;
    GET DIAGNOSTICS n_rej = ROW_COUNT;

    UPDATE stg_livraison s SET statut = CASE WHEN w.motif IS NULL THEN 'CHARGE' ELSE 'REJETE' END, motif = w.motif
    FROM w_livraison w WHERE s.id_stg = w.id_stg;

    lignes_chargees := n_ok; lignes_rejetees := n_rej; RETURN NEXT;
END $$;
