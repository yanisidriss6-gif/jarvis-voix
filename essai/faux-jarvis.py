# Un faux Jarvis pour vérifier l'appli : mêmes adresses, mêmes réponses que le vrai (server.js, lib/hooksrecus.js, lib/envoilong.js),
# des phrases inventées. Il coupe la connexion une fois en plein envoi de chaque sorte : l'appli doit reprendre au même endroit.
import json, hashlib, os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

HOOKS = [
    {"projet": "essai-1", "titre": "Un", "phrase": "Si t'as un balcon, tu dois absolument connaître cette plante."},
    {"projet": "essai-2", "titre": "Deux", "phrase": "Ton vélo te cache trois réglages depuis le premier jour."},
    {"projet": "essai-3", "titre": "Trois", "phrase": "Ne range jamais tes câbles comme ça."},
]
TOMATES = [
    ["Aujourd'hui, on plante des tomates sur un balcon.", "camera"], ["Prends un pot profond, au moins trente centimètres.", "camera"],
    ["L'eau doit pouvoir s'écouler, sinon les racines pourrissent.", "voix"], ["Ajoute du terreau, puis enterre la tige jusqu'aux premières feuilles.", "voix"],
    ["Arrose tous les deux jours, jamais en plein soleil.", "camera"], ["Dans deux mois, tu manges tes propres tomates.", "camera"],
]
PAIN = ["Pour faire un bon pain, il faut du temps.", "Mélange la farine, l'eau, le sel et la levure.", "Laisse la pâte dormir une nuit entière au frigo."]
FERMETURE = [
    {"t": "Voici comment réparer une fermeture éclair.", "c": "L'idée"}, {"t": "Regarde d'abord si une dent manque.", "c": "L'idée"},
    {"t": "Montre la fermeture de près.", "c": "L'idée", "g": "action"}, {"t": "Si le curseur est trop large, serre-le avec une pince.", "c": "La réparation"},
    {"t": "Ferme doucement, rouvre, recommence.", "c": "La réparation"}, {"t": "Ta veste repart pour dix ans.", "c": "La fin"},
]
FORET = [{"t": t} for t in ["Été comme hiver, cette forêt reste verte.", "Les arbres y ont plus de trois cents ans.", "On y entend des pics, des mésanges et parfois un cerf.", "À la fin, il y a un lac où l'on peut se baigner."]]
SORTIE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "sortie")
recus, hooks, prises, longs, lances = {}, [], [], [], []
etat = {"coupes": [], "demandes": 0, "notes": [], "vues": []}
FILM = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "film.mp4"), "rb").read()  # une mire : la « vidéo finie » qu'il regarde avant son hook


def video(projet, titre, lignes, **plus):
    n = len([p for p in prises if p["projet"] == projet])
    au_micro = [t for t, q in lignes if q == "voix"] or [t for t, q in lignes]
    return {"projet": projet, "titre": titre, "script": "\n".join(au_micro), "sponsor": False, "echeance": None,
            "lignes": [{"t": t, "q": q} if q else {"t": t} for t, q in lignes], "prises": {"camera": n, "voix": 0}, **plus}


def a_tourner():
    videos = [video("v1", "Des tomates sur ton balcon", TOMATES, sponsor=True, echeance="2027-01-04", conseil="Mets ton tablier vert. Une seule prise, du début à la fin : si tu te trompes, reprends ta phrase et continue, garde tes ratés. Montre ton pot juste après « au moins trente centimètres »."), video("v2", "Un bon pain sans te fatiguer", [[t, None] for t in PAIN]),
              {"projet": "lecture", "titre": "Un texte à lire au micro", "script": "\n".join(PAIN), "sponsor": False, "echeance": None}]
    faits = [f["projet"] for f in longs]
    return {"videos": [v for v in videos if v["projet"] not in lances],
            "longs": [x for x in [{"projet": "long-1", "titre": "Tout savoir sur les fermetures éclair", "lignes": FERMETURE}, {"projet": "long-2", "titre": "La plus vieille forêt du pays", "lignes": FORET}] if x["projet"] not in faits]}


class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass

    def rendre(self, code, o):
        b = json.dumps(o).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def film(self):  # par morceaux, comme le vrai : sans ça, un iPhone refuse de lire
        m = (self.headers.get("Range") or "").replace("bytes=", "").split("-")
        de = int(m[0]) if m[0] else 0
        a = min(int(m[1]), len(FILM) - 1) if len(m) > 1 and m[1] else len(FILM) - 1
        self.send_response(206 if m[0] else 200)
        self.send_header("Content-Type", "video/mp4")
        self.send_header("Accept-Ranges", "bytes")
        if m[0]: self.send_header("Content-Range", "bytes %d-%d/%d" % (de, a, len(FILM)))
        self.send_header("Content-Length", str(a - de + 1))
        self.end_headers()
        try: self.wfile.write(FILM[de:a + 1])
        except OSError: pass  # il a fermé la vidéo

    def lire(self):
        u = urlparse(self.path)
        return u.path, {k: v[0] for k, v in parse_qs(u.query).items()}

    def do_GET(self):
        p, q = self.lire()
        print("GET", self.path, "jeton", self.headers.get("x-jarvis-appli"))
        if p == "/api/appli/hooks":
            faits = [f["projet"] for f in hooks]
            return self.rendre(200, {"hooks": [h for h in HOOKS if h["projet"] not in faits]})
        if p == "/api/appli/scripts": return self.rendre(200, a_tourner())
        if p == "/api/appli/video":
            etat["vues"].append(q["projet"])
            return self.rendre(200, {"url": "/f/essai/film.mp4"})
        if p.startswith("/f/"): return self.film()
        if p == "/api/studio/envoi":
            e = q["envoi"]
            return self.rendre(200, {"recues": [], "octets": {"0": len(recus[e])} if e in recus else {}, "morceaux": True, "range": False, "fini": e in [x["envoi"] for x in prises]})
        if p == "/bilan": return self.rendre(200, {"hooks": hooks, "prises": prises, "longs": longs, "lances": lances, **etat})
        self.rendre(404, {"erreur": "?"})

    def do_POST(self):
        p, q = self.lire()
        corps = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if p == "/api/studio/lancer":
            n = len([x for x in prises if x["projet"] == q["projet"]])
            print("MONTAGE", q["projet"], n, "prises")
            if not n: return self.rendre(400, {"erreur": "Aucune prise : importe ou enregistre d'abord"})
            lances.append(q["projet"])
            return self.rendre(200, {"ok": True, "prises": n})
        sortes = {"/api/studio/autos/hooks": ("hook", "de", "total"), "/api/studio/facecam": ("cam", "debut", "taille"), "/api/long/morceau": ("long", "de", "total")}
        if p not in sortes:
            print("POST", p, corps[:400])
            try: note = json.loads(corps or b"{}").get("note")
            except ValueError: note = None
            if note: etat["notes"].append(note)
            return self.rendre(200, {"ok": True})
        sorte, k_de, k_total = sortes[p]
        etat["demandes"] += 1
        e, de, total = q["envoi"], int(q[k_de]), int(q[k_total])
        b = recus.setdefault(e, bytearray())
        juste = de == len(b)
        if juste: b += corps
        print("POST", sorte, q["projet"], e, "de", de, "reçu", len(b), "/", total, self.headers.get("Content-Type"))
        if juste and len(b) < total and sorte not in etat["coupes"]:  # le morceau est bien arrivé, la réponse non
            etat["coupes"].append(sorte)
            print("COUPE")
            self.connection.close()
            return
        if not juste and sorte == "cam": return self.rendre(409, {"erreur": "Morceau décalé", "octets": len(b)})
        if len(b) < total: return self.rendre(200, {"octets": len(b)})
        fiche = {"projet": q["projet"], "envoi": e, "octets": len(b), "sha": hashlib.sha256(b).hexdigest()[:12]}
        if sorte == "hook":
            hooks.append(fiche)
            return self.rendre(200, {"ok": True, "fini": True, "suite": "colle"})
        if sorte == "cam":
            prises.append(fiche)
            return self.rendre(200, {"ok": True, "fini": True, "prises": len(prises), "attendHook": False})
        longs.append(fiche)
        with open(os.path.join(SORTIE, "recu-" + q["projet"] + ".mov"), "wb") as f: f.write(b)  # deux prises collées : relu ensuite avec ffprobe
        return self.rendre(200, {"fini": True, "nom": "visage.mov", "octets": len(b)})


ThreadingHTTPServer(("127.0.0.1", 8099), H).serve_forever()
