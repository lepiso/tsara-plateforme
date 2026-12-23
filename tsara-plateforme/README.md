# Squelette TP2 / TP3 – Tsara Distribution

Plateforme : **SeaweedFS** (stockage objet S3) + **Apache NiFi 2.x** + **PostgreSQL 16**, déployée par Docker Compose.

## Principe

> **NiFi transporte, PostgreSQL décide.**
> NiFi détecte les fichiers, les lit, aplatit bons → lignes, écrit **tel quel (en texte)** dans les tables `stg_*`, puis lance
> `SELECT * FROM charger_referentiels();` / `SELECT * FROM charger_livraisons();`.
> Tous les contrôles (corriger / rejeter) et le chargement sont en SQL : c'est de l'**ELT**.

## Démarrage

```bash
# 1. pilote JDBC pour NiFi (une seule fois)
curl -L -o nifi/drivers/postgresql-42.7.4.jar https://jdbc.postgresql.org/download/postgresql-42.7.4.jar

# 2. toute la plateforme en une commande
docker compose up -d
docker compose ps            # capture demandée à la Q1 ; init-bucket termine en "Exited (0)", c'est normal
```

* NiFi : https://localhost:8443/nifi (certificat auto-signé) – utilisateur `admin`, mot de passe dans `docker-compose.yml`
* PostgreSQL : `psql -h localhost -U tsara -d entrepot` (mot de passe `tsara`) ; le schéma est créé tout seul (`sql/init/`)
* S3 : http://localhost:8333, compartiment `tsara`, clés `tsara_access` / `tsara_secret_key`

## Brancher NiFi (Controller Services)

| Service | Paramètres |
|---|---|
| `DBCPConnectionPool` | URL `jdbc:postgresql://postgres:5432/entrepot` · classe `org.postgresql.Driver` · pilote `/opt/nifi/nifi-current/drivers/postgresql-42.7.4.jar` · utilisateur/mot de passe `tsara` |
| Identifiants AWS | clé `tsara_access`, secret `tsara_secret_key` |
| Processeurs S3 | compartiment `tsara` · région `us-east-1` · **endpoint override** `http://seaweedfs:8333` · **accès path-style** activé |

Les services se joignent par **leur nom** (`postgres`, `seaweedfs`), jamais par `localhost`.

## Flux NiFi à construire (Q4 et Q5) – pistes

**Référentiels** : `ListS3` (préfixe `recus/referentiels/`) → `FetchS3Object` → `UpdateRecord` (ajoute `nom_fichier` = `${filename}`)
→ `PutDatabaseRecord` (lecteur CSV, séparateur `;`, table `stg_magasin` / `stg_produit` / `stg_fournisseur` selon le fichier)
→ `ExecuteSQL` `SELECT * FROM charger_referentiels()` → `PutS3Object` vers `traites/` puis `DeleteS3Object` sur `recus/`.

**Livraisons** : `ListS3` (`recus/livraisons/`) → `FetchS3Object` → aplatir bons → lignes (`ForkRecord` en mode *extract* sur `/lignes`
avec les champs du parent, ou `JoltTransformJSON`) → `UpdateRecord` (`nom_fichier`) → `PutDatabaseRecord` (`stg_livraison`)
→ `ExecuteSQL` `SELECT * FROM charger_livraisons()` → archivage.
Fichier illisible : la relation `failure` du lecteur JSON → `PutS3Object` vers `rejetes/` + une ligne dans `journal_fichier`
(statut `REJETE`). Même fichier reçu deux fois : `CryptographicHashContent` + `DetectDuplicate`.

## Tester les règles SQL sans NiFi

```bash
pip install -r requirements.txt
python tests/simuler_nifi.py --donnees ./Donnees_TP2_TP3 --lots referentiels livraisons
python tests/simuler_nifi.py --donnees ./Donnees_TP2_TP3 --lots livraisons_supplementaires   # Q13
psql -h localhost -U tsara -d entrepot -f sql/preuves_q7.sql                                  # Q7
python deposer_s3.py --donnees ./Donnees_TP2_TP3 --intervalle 5                               # Q3 : simulation de l'ERP
```

## Règles de contrôle implémentées (`sql/init/02_fonctions.sql`)

| Corrigé automatiquement | Rejeté avec motif |
|---|---|
| majuscules et espaces des codes | `DOUBLON` (même bon + produit, ex. fichier `_v2`) |
| date `jj/mm/aaaa` si elle confirme la date du nom de fichier | `BON_MULTIPLE_MAGASIN_JOUR` (règle TP1) |
| | `DATE_INVALIDE` (vide, ou impossible comme `2026-13-09`) |
| | `QUANTITE_INVALIDE` (nulle, négative, non numérique) |
| | `MAGASIN_INCONNU`, `PRODUIT_INCONNU`, `LIVRAISON_UN_DIMANCHE`, `NUM_BON_INVALIDE`, `DATE_HORS_CALENDRIER` |

Un fichier JSON illisible n'atteint pas `stg_*` : il est tracé dans `journal_fichier`.
La quantité écrite en texte (`"24"`) est absorbée par la zone de préparation en texte : elle se charge correctement.

## Choix de conception à justifier dans le rapport

* **SeaweedFS** plutôt que Garage : démarrage en un processus + un petit fichier de clés (voir la réponse de Claude).
* **Historique mixte** : type 1 pour les libellés (`nom_magasin`, `libelle_produit`), type 2 pour ce qui change les analyses
  (`ville`, `region`, `categorie`, fournisseur du produit). Le fournisseur est en type 1.
* La date de début d'une nouvelle version est la **date du chargement** (l'ERP ne fournit pas la date réelle du changement).
* Rejet **par ligne** (pas par bon) : un bon peut donc être chargé partiellement ; c'est un choix à discuter.

## Ce qui a été testé

SQL : PostgreSQL 16 sur les vraies données (réconciliation reçues = chargées + rejetées, idempotence, une livraison par jour et magasin,
historique type 2). Script S3 : contre un faux serveur S3. **Les images Docker (SeaweedFS, NiFi) n'ont pas pu être lancées** dans
l'environnement de préparation : le fichier Compose est syntaxiquement valide mais à valider chez vous avec `docker compose up`.

## Ports utilisés dans cette version

| Service | Adresse |
|---|---|
| NiFi | https://localhost:8444/nifi |
| PostgreSQL | localhost:5440 (5432 dans le réseau Docker) |
| Stockage S3 | http://localhost:8333 |
| Metabase (TP3, Q14) | http://localhost:3000 |

Les données du TP (`Donnees_TP2_TP3`) ne sont pas incluses dans cette archive : placez-les à côté de `deposer_s3.py`.
Les flux NiFi exportés sont dans `flux_nifi/`, les comptes rendus dans `comptes_rendus/`.
