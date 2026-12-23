#!/usr/bin/env python3
"""OUTIL DE TEST (ce n'est PAS le flux NiFi) : remplace NiFi pour vérifier les règles SQL.

Il fait ce que fera votre flux NiFi : lire les fichiers, aplatir bons -> lignes, écrire dans
les tables stg_* (en texte, tel quel), journaliser les fichiers, puis il appelle les fonctions
SQL de chargement. Un fichier JSON illisible est journalisé comme REJETE, sans toucher à stg_*.

    python tests/simuler_nifi.py --donnees ./Donnees_TP2_TP3 --lots referentiels livraisons
    python tests/simuler_nifi.py --donnees ./Donnees_TP2_TP3 --lots livraisons_supplementaires
"""
import argparse
import csv
import hashlib
import json
import os
from pathlib import Path

import psycopg2


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--donnees", required=True)
    p.add_argument("--lots", nargs="+", default=["referentiels", "livraisons"])
    p.add_argument("--dsn", default=os.getenv("PG_DSN", "host=localhost port=5432 dbname=entrepot user=tsara password=tsara"))
    a = p.parse_args()
    cx = psycopg2.connect(a.dsn)
    cx.autocommit = True
    cur = cx.cursor()
    base = Path(a.donnees)

    def journal(nom, typ, statut, motif=None, contenu=b""):
        cur.execute("INSERT INTO journal_fichier (nom_fichier, type_fichier, statut, motif, empreinte) VALUES (%s,%s,%s,%s,%s)",
                    (nom, typ, statut, motif, hashlib.sha256(contenu).hexdigest()))

    if "referentiels" in a.lots:
        tables = {"fournisseur.csv": ("stg_fournisseur", ["ref_fournisseur", "nom_fournisseur"]),
                  "magasin.csv": ("stg_magasin", ["ref_magasin", "nom_magasin", "ville", "region"]),
                  "produit.csv": ("stg_produit", ["ref_produit", "libelle_produit", "categorie", "ref_fournisseur"])}
        for f in sorted((base / "referentiels").glob("*.csv")):
            table, cols = tables[f.name]
            contenu = f.read_bytes()
            with open(f, encoding="utf-8-sig", newline="") as fh:
                for row in csv.DictReader(fh, delimiter=";"):
                    cur.execute(f"INSERT INTO {table} (nom_fichier, {','.join(cols)}) VALUES (%s,{','.join(['%s'] * len(cols))})",
                                [f.name] + [row.get(c) for c in cols])
            journal(f.name, "referentiel", "ARCHIVE", contenu=contenu)
        cur.execute("SELECT * FROM charger_referentiels()")
        print("référentiels :", cur.fetchall())

    for lot in [l for l in a.lots if l.startswith("livraisons")]:
        for f in sorted((base / lot).glob("*.json")):
            contenu = f.read_bytes()
            try:
                bons = json.loads(contenu.decode("utf-8"))
            except Exception as e:                      # fichier illisible : rejeté en bloc, tracé au journal
                journal(f.name, "livraison", "REJETE", f"JSON illisible : {str(e)[:120]}", contenu)
                print(f"  fichier illisible rejeté : {f.name}")
                continue
            for bon in bons:                            # aplatissement bons -> lignes
                for ligne in bon["lignes"]:
                    cur.execute("INSERT INTO stg_livraison (nom_fichier, num_bon, date_livraison, ref_magasin, ref_produit, quantite)"
                                " VALUES (%s,%s,%s,%s,%s,%s)",
                                (f.name, bon.get("num_bon"), bon.get("date_livraison"), bon.get("ref_magasin"),
                                 ligne.get("ref_produit"),
                                 None if ligne.get("quantite") is None else str(ligne["quantite"])))
            journal(f.name, "livraison", "ARCHIVE", contenu=contenu)
        cur.execute("SELECT * FROM charger_livraisons()")
        print(f"livraisons ({lot}) :", cur.fetchall())


if __name__ == "__main__":
    main()
