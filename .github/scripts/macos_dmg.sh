#!/usr/bin/env bash
# Image disque de l'appli Mac : OptiFin.app à glisser dans Applications.
#   macos_dmg.sh <OptiFin.app> <sortie.dmg>
set -euo pipefail
app=$1 out=$2
stage=$(mktemp -d)
ditto "$app" "$stage/OptiFin.app"
ln -s /Applications "$stage/Applications"
mkdir -p "$(dirname "$out")"
# hdiutil échoue parfois « Resource busy » sur les machines de CI : quelques essais.
for i in 1 2 3 4 5; do
  hdiutil create -volname OptiFin -srcfolder "$stage" -fs HFS+ -format UDZO -ov "$out" && break
  [ "$i" = 5 ] && exit 1
  sleep 5
done
rm -rf "$stage"
