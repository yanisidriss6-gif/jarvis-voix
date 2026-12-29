#!/bin/bash
# Vérifie l'appli sur un faux iPhone (le simulateur du Mac de GitHub) avant de l'installer sur le vrai. Il filme « à vide » : des
# hooks, une facecam avec le texte qui suit, une vidéo YouTube couchée avec le souffleur, et envoie tout à un faux Jarvis qui coupe
# le réseau exprès. Chaque scène est gardée en vidéo, pour regarder tous les écrans comme lui les verra.
set -e
S=essai/sortie; mkdir -p $S
xcodebuild -project JarvisVoix.xcodeproj -scheme JarvisVoix -configuration Debug -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath simu CODE_SIGNING_ALLOWED=NO build 2>&1 | grep -E "error:|warning: .*JarvisVoix/|BUILD" | sort -u | head -n 60 || true
APP=simu/Build/Products/Debug-iphonesimulator/JarvisVoix.app
test -d "$APP"
python3 -u essai/faux-jarvis.py > $S/jarvis.txt 2>&1 &
xcrun simctl list devices available | grep -E "iPhone|-- iOS" | head -n 30
# Un iPhone Pro sous iOS 26, comme le vrai (les Mac plus anciens proposent iOS 18 en premier).
ID=$(xcrun simctl list devices available | awk '/^-- /{v=($0 ~ /iOS 26/)} v' | grep -E "iPhone 1[678] Pro \(" | head -n 1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')
test -n "$ID"
xcrun simctl boot "$ID"
xcrun simctl bootstatus "$ID" -b > /dev/null
xcrun simctl install "$ID" "$APP"

photo() { xcrun simctl io "$ID" screenshot "$S/$1.png" > /dev/null 2>&1; }
# scene <nom> <secondes> <arguments de l'appli> : ouvre l'appli, la laisse jouer sa scène, la filme.
scene() {
  local nom=$1 duree=$2; shift 2
  xcrun simctl terminate "$ID" fr.yanis.jarvisvoix > /dev/null 2>&1 || true
  echo "=== $nom" >> $S/jarvis.txt
  xcrun simctl io "$ID" recordVideo --codec h264 --force "$S/$nom.mov" > /dev/null 2>&1 & local film=$!
  sleep 2
  xcrun simctl launch "$ID" fr.yanis.jarvisvoix -essai "$@"
  sleep "$duree"
  photo "$nom-fin"
  kill -INT $film; wait $film || true
}
xcrun simctl launch "$ID" fr.yanis.jarvisvoix -essai   # premier lancement, toujours lent
sleep 25
photo liste
scene hooks 45 -hooks
scene facecam 75 -tournage
scene facecam-arriere 58 -tournage -arriere
scene youtube 62 -youtube
scene youtube-avant 58 -youtube -avant
curl -s http://127.0.0.1:8099/bilan | tee $S/bilan.json
