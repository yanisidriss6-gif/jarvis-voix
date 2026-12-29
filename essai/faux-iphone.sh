#!/bin/bash
# Vérifie l'appli sur un faux iPhone (le simulateur du Mac de GitHub) avant de l'installer sur le vrai. Il filme « à vide » : des
# hooks, une facecam avec le texte qui suit, une vidéo YouTube couchée avec le souffleur, et envoie tout à un faux Jarvis qui coupe
# le réseau exprès. Chaque scène est gardée en vidéo, pour regarder tous les écrans comme lui les verra.
set -e
S=essai/sortie; mkdir -p $S
dit() { echo "$(date +%T) $*" | tee -a $S/journal.txt; }
# au_plus <secondes> <commande…> : un Mac lent ou un simulateur figé ne bloque jamais toute la fabrication.
au_plus() { perl -e 'alarm shift; exec @ARGV' "$@"; }
dit "fabrication pour le simulateur"
xcodebuild -project JarvisVoix.xcodeproj -scheme JarvisVoix -configuration Debug -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath simu CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=NO ARCHS="$(uname -m)" build 2>&1 | grep -E "error:|warning: .*JarvisVoix/|BUILD" | sort -u | head -n 60 || true
APP=simu/Build/Products/Debug-iphonesimulator/JarvisVoix.app
test -d "$APP"
: > $S/jarvis.txt
python3 -u essai/faux-jarvis.py >> $S/jarvis.txt 2>&1 &
xcrun simctl list devices available | grep -E "iPhone|-- iOS" | head -n 30
# Un iPhone Pro sous iOS 26, comme le vrai (les Mac plus anciens proposent iOS 18 en premier).
ID=$(xcrun simctl list devices available | awk '/^-- /{v=($0 ~ /iOS 26/)} v' | grep -E "iPhone 1[678] Pro \(" | head -n 1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')
test -n "$ID"
dit "démarrage du faux iPhone"
xcrun simctl boot "$ID"
au_plus 480 xcrun simctl bootstatus "$ID" -b > /dev/null
dit "installation"
au_plus 180 xcrun simctl install "$ID" "$APP"

photo() { au_plus 40 xcrun simctl io "$ID" screenshot "$S/$1.png" > /dev/null 2>&1 || dit "photo $1 ratée"; }
# reveillee <ligne> <secondes> : l'appli a parlé au faux Jarvis depuis cette ligne de son carnet. Sur un Mac lent, elle met parfois une minute à s'ouvrir.
reveillee() { for i in $(seq "$2"); do tail -n +"$1" $S/jarvis.txt | grep -q "/api/appli/" && return 0; sleep 1; done; dit "l'appli n'a rien demandé en $2 s"; }
ici() { echo $(($(wc -l < $S/jarvis.txt) + 1)); }
# scene <nom> <secondes> <arguments de l'appli> : ouvre l'appli, la laisse jouer sa scène, la filme.
scene() {
  local nom=$1 duree=$2; shift 2
  dit "scène $nom"
  au_plus 30 xcrun simctl terminate "$ID" fr.yanis.jarvisvoix > /dev/null 2>&1 || true
  echo "=== $nom" >> $S/jarvis.txt
  local ligne; ligne=$(ici)
  xcrun simctl io "$ID" recordVideo --codec h264 --force "$S/$nom.mov" > /dev/null 2>&1 & local film=$!
  sleep 2
  # « terminate-running-process » : une appli restée ouverte garderait ses anciens arguments, et jouerait la mauvaise scène.
  au_plus 90 xcrun simctl launch --terminate-running-process "$ID" fr.yanis.jarvisvoix -essai "$@" || dit "$nom : lancement raté"
  reveillee "$ligne" 90
  sleep "$duree"
  photo "$nom-fin"
  kill -INT $film 2> /dev/null || true
  for i in $(seq 25); do kill -0 $film 2> /dev/null || break; sleep 1; done
  kill -9 $film 2> /dev/null && dit "$nom : film coupé de force" || true
  wait $film 2> /dev/null || true
}
au_plus 180 xcrun simctl launch "$ID" fr.yanis.jarvisvoix -essai || dit "premier lancement raté"   # toujours lent
reveillee 1 240
sleep 12
photo liste
scene hooks 64 -hooks
# Il touche « Refaire le hook » d'une vidéo qui en a déjà un.
scene hook-refait 34 -hooks -refaire
scene facecam 115 -tournage
scene facecam-arriere 58 -tournage -arriere
# La liste après tout ça : une vidéo a déjà ses prises, il n'a plus qu'à la monter.
au_plus 30 xcrun simctl terminate "$ID" fr.yanis.jarvisvoix > /dev/null 2>&1 || true
L=$(ici)
au_plus 90 xcrun simctl launch --terminate-running-process "$ID" fr.yanis.jarvisvoix -essai || dit "liste : lancement raté"
reveillee "$L" 90
sleep 12
photo liste-apres
scene youtube 62 -youtube
scene youtube-avant 58 -youtube -avant
dit "fini"
# Ce que l'appli a écrit si elle s'est arrêtée toute seule.
cp ~/Library/Logs/DiagnosticReports/JarvisVoix* $S/ 2> /dev/null || true
curl -s -m 20 http://127.0.0.1:8099/bilan > $S/bilan.json
python3 essai/verifier.py $S/bilan.json | tee $S/verdict.txt
exit ${PIPESTATUS[0]}
