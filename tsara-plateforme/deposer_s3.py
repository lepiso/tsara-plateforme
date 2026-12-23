#!/usr/bin/env python3
"""Simulation de l'ERP : dépose les fichiers fournis dans le stockage objet (API S3).

Organisation du compartiment `tsara` (en S3 il n'y a pas de vrais dossiers, seulement
des préfixes dans le nom de l'objet) :

    recus/referentiels/   <- l'ERP dépose ici les CSV         (NiFi les surveille)
    recus/livraisons/     <- l'ERP dépose ici les JSON        (NiFi les surveille)
    traites/...           <- NiFi y déplace un fichier une fois chargé
    rejetes/...           <- NiFi y déplace un fichier illisible ou refusé

Justification : l'ÉTAT d'un fichier se lit à son emplacement. Rien n'est jamais supprimé,
donc on retrouve toujours le fichier d'origine d'une donnée (traçabilité), et NiFi n'a qu'à
lister le préfixe `recus/` pour savoir ce qu'il reste à traiter.

Exemples :
    python deposer_s3.py --donnees ./Donnees_TP2_TP3 --intervalle 5
    python deposer_s3.py --donnees ./Donnees_TP2_TP3 --lots livraisons_supplementaires --intervalle 2
    python deposer_s3.py --donnees ./Donnees_TP2_TP3 --lots referentiels --dry-run
"""
import argparse
import os
import sys
import time
from pathlib import Path

import boto3
from botocore.config import Config
from botocore.exceptions import ClientError

# dossier du jeu de données -> préfixe de dépôt dans le compartiment
PREFIXES = {
    "referentiels": "recus/referentiels/",
    "livraisons": "recus/livraisons/",
    "livraisons_supplementaires": "recus/livraisons/",   # même préfixe : NiFi ne fait pas la différence
}


def fichiers_a_deposer(donnees: Path, lots: list[str]):
    """Liste (chemin, clé S3), dans l'ordre des lots puis l'ordre alphabétique des noms
    (donc l'ordre chronologique pour livraisons_AAAA-MM-JJ.json)."""
    for lot in lots:
        dossier = donnees / lot
        if not dossier.is_dir():
            sys.exit(f"Dossier introuvable : {dossier}")
        for f in sorted(dossier.iterdir()):
            if f.is_file() and not f.name.startswith(".") and f.suffix.lower() in (".csv", ".json"):
                yield f, PREFIXES[lot] + f.name


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--donnees", required=True, help="dossier contenant referentiels/, livraisons/, ...")
    p.add_argument("--lots", nargs="+", default=["referentiels", "livraisons"], choices=list(PREFIXES),
                   help="dossiers à déposer, dans cet ordre (défaut : referentiels livraisons)")
    p.add_argument("--intervalle", type=float, default=5.0, help="secondes entre deux dépôts (défaut 5)")
    p.add_argument("--limite", type=int, default=None, help="ne déposer que les N premiers fichiers")
    p.add_argument("--endpoint", default=os.getenv("S3_ENDPOINT", "http://localhost:8333"))
    p.add_argument("--bucket", default=os.getenv("S3_BUCKET", "tsara"))
    p.add_argument("--dry-run", action="store_true", help="affiche ce qui serait déposé, sans rien envoyer")
    a = p.parse_args()

    liste = list(fichiers_a_deposer(Path(a.donnees), a.lots))
    if a.limite:
        liste = liste[: a.limite]
    if not liste:
        sys.exit("Aucun fichier à déposer.")

    if a.dry_run:
        for f, cle in liste:
            print(f"[dry-run] {f.name}  ->  s3://{a.bucket}/{cle}")
        return

    s3 = boto3.client(
        "s3",
        endpoint_url=a.endpoint,
        aws_access_key_id=os.getenv("S3_ACCESS_KEY", "tsara_access"),
        aws_secret_access_key=os.getenv("S3_SECRET_KEY", "tsara_secret_key"),
        region_name="us-east-1",
        config=Config(s3={"addressing_style": "path"}),   # http://hote/compartiment/objet (pas de DNS par compartiment)
    )
    try:                                                   # crée le compartiment s'il n'existe pas
        s3.head_bucket(Bucket=a.bucket)
    except ClientError:
        s3.create_bucket(Bucket=a.bucket)

    for i, (f, cle) in enumerate(liste, start=1):
        s3.upload_file(str(f), a.bucket, cle)
        print(f"[{i}/{len(liste)}] {f.name}  ->  s3://{a.bucket}/{cle}", flush=True)
        if i < len(liste) and a.intervalle > 0:
            time.sleep(a.intervalle)
    print("Terminé.")


if __name__ == "__main__":
    main()
