# Ce que le faux Jarvis a vraiment reçu : chaque hook une seule fois et en entier, chaque prise dans sa vidéo, et un texte qui ne
# quitte jamais le haut de l'écran. Un point raté arrête la fabrication.
import json, sys

b = json.load(open(sys.argv[1], encoding="utf-8"))
rates = 0


def voir(quoi, bon, detail=""):
    global rates
    rates += not bon
    print("✓" if bon else "✗", quoi, detail)


scenes = len([n for n in b.get("notes", []) if "scene" in n])
voir("chaque scène est allée au bout", scenes == 8, "%d sur 8" % scenes)
hooks = [h["projet"] for h in b["hooks"]]
voir("celui de sa vidéo d'abord, puis les autres, chacun une seule fois", hooks[:3] == ["essai-2", "essai-1", "essai-3"], hooks)
voir("un hook déjà fait peut être refait", hooks[3:] == ["essai-1"], hooks[3:])
voir("les hooks sont entiers", all(h["octets"] == 9_300_000 for h in b["hooks"]), [h["octets"] for h in b["hooks"]])
coupees = [n for n in b.get("notes", []) if "coupee" in n]
voir("une phrase coupée par un appel ne part pas, il la redit", len(coupees) == 1 and "coup" in coupees[0]["coupee"] and coupees[0]["filmes"] == 0, coupees)
prises = [p["projet"] for p in b["prises"]]
voir("deux prises par facecam", prises.count("v1") == 2 and prises.count("v2") == 2 and len(prises) == 4, prises)
voir("les prises sont entières", all(p["octets"] == 9_300_000 for p in b["prises"]))
voir("une seule vidéo YouTube par tournage", sorted(x["projet"] for x in b["longs"]) == ["long-1", "long-2"], [x["projet"] for x in b["longs"]])
voir("le montage est lancé une fois", b["lances"] == ["v1"], b["lances"])
voir("le réseau a bien été coupé en plein envoi", "hook" in b["coupes"] and "cam" in b["coupes"], b["coupes"])
vus = [n for n in b.get("notes", []) if "video" in n]
voir("la vidéo finie se regarde avant son hook", b.get("vues") == ["essai-2"] and any(n["de"] == "Jarvis" and n["video"] > 1 for n in vus), b.get("vues"))
voir("ses clips se revoient dans l'iPhone", len([n for n in vus if n["de"] == "iPhone" and n["video"] > 0.5]) >= 2, [round(n["video"], 1) for n in vus])
textes = [n for n in b.get("notes", []) if "texte" in n]
voir("le texte a été suivi sur deux tournages", len(textes) == 2, len(textes))
for n in textes:
    # En hauteurs de lettre depuis le haut du cadre : au-dessus de 0 son mot est coupé, au-delà de 4 ses yeux descendent.
    voir("la ligne à lire reste en haut (%s)" % n["texte"], n["haut"] > -0.1 and n["bas"] < 4, "de %.1f à %.1f" % (n["haut"], n["bas"]))
    voir("« Refaire » ramène le texte (%s)" % n["texte"], -0.1 < n["refaire"] < 1.8, "%.1f" % n["refaire"])
    voir("à la fin, il est revenu au début (%s)" % n["texte"], -0.1 < n["fin"] < 1.8, "%.1f" % n["fin"])
print("Tout est bon" if not rates else "%d point(s) à revoir" % rates)
sys.exit(1 if rates else 0)
