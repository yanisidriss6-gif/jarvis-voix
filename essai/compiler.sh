#!/bin/bash
# compiler.sh <nom> <dossier> <appli attendue> <arguments de xcodebuild…>
# Compile l'appli sans jamais rester figé. Le 29/12, après 4 h d'attente d'un Mac, une compilation n'a rien dit pendant 45 minutes et
# GitHub a tout jeté, sans journal. Maintenant chaque essai a sa limite et garde son journal ; figé, on note ce qui tournait, on arrête
# tout et on recommence une fois.
S=essai/sortie; mkdir -p $S
NOM=$1; DOSSIER=$2; APP=$3; shift 3
# Les Mac Intel de GitHub sous macOS 26 : leur service des icônes plante en boucle, et tout programme qui lui en demande une attend sans fin
# (actions/runner-images, signalement 14751). Éteint, il répond tout de suite. L'icône de l'appli est déjà dessinée à ce moment-là.
if [ "$(uname -m)" = x86_64 ]; then
  for q in bootout disable; do perl -e 'alarm shift; exec @ARGV' 20 launchctl $q "gui/$(id -u)/com.apple.iconservices.iconservicesagent" 2> /dev/null; done
fi
# Une expression que le compilateur n'arrive pas à comprendre donne une erreur, avec sa ligne, en 2 minutes au lieu de tout bloquer.
LIMITE='$(inherited) -Xfrontend -solver-expression-time-threshold=120 -Xfrontend -warn-long-expression-type-checking=2500'
montrer() { grep -E "error:|warning: .*JarvisVoix/|warning: expression took|BUILD" "$1" | sort -u | head -n 120; }
for essai in 1 2; do
  J=$S/compiler-$NOM-$essai.txt
  rm -rf "$DOSSIER"
  echo "$(date +%T) $NOM, essai $essai"
  if [ $essai = 1 ]; then
    MAX=108; xcodebuild "$@" -derivedDataPath "$DOSSIER" OTHER_SWIFT_FLAGS="$LIMITE" build > $J 2>&1 &
  else
    MAX=168; xcodebuild "$@" -derivedDataPath "$DOSSIER" build > $J 2>&1 &
  fi
  X=$!
  n=0; while kill -0 $X 2> /dev/null && [ $n -lt $MAX ]; do sleep 5; n=$((n + 1)); done
  if kill -0 $X 2> /dev/null; then
    echo "$(date +%T) $NOM, essai $essai : figé après $((n * 5 / 60)) min"
    G=$S/fige-$NOM-$essai
    { ps -Ao pid,ppid,etime,time,pcpu,rss,command | grep -E "xcodebuild|swift|SWBBuild|clang|actool|ibtool|AssetCatalog|CoreSimulator|simdisk" | grep -v grep | cut -c1-300; echo; tail -n 25 $J; } | tee $G.txt
    P=$(ps -Ao pcpu,pid,command | grep -E "swift-frontend|actool|ibtoold|SWBBuildService" | grep -v grep | sort -rn | head -n 1 | awk '{print $2}')
    test -n "$P" && perl -e 'alarm shift; exec @ARGV' 40 sample "$P" 3 -file $G-pile.txt > /dev/null 2>&1
    kill -9 $X 2> /dev/null; pkill -9 -f "swift-frontend|SWBBuildService|actool|ibtoold|AssetCatalog" 2> /dev/null
    sleep 3
    continue
  fi
  wait $X; FIN=$?
  echo "$(date +%T) $NOM, essai $essai : fini en $((n * 5)) s (code $FIN)"
  montrer $J
  if [ $FIN = 0 ] && [ -d "$APP" ]; then exit 0; fi
  # Une vraie erreur du code : recommencer ne sert à rien. Seule une option refusée par ce compilateur mérite un deuxième essai, sans elle.
  grep -q "unknown argument" $J || exit 1
done
exit 1
