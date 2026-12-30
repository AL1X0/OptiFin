#!/usr/bin/env bash
# Visite de l'appli Windows compilée sur le serveur de démonstration : captures JPEG écrites dans
# le journal (« IMG nom base64 »), puis les erreurs du journal de l'appli.
set -uo pipefail
EXE=out/x64/OptiFin.exe
DATA="$LOCALAPPDATA/OptiFin"
OUT="$PWD/out/visite"; mkdir -p "$OUT"
powershell -NoProfile -Command "Set-Culture fr-FR; Set-WinUILanguageOverride fr-FR" || true
export OPTIFIN_LANGUAGE=fr OPTIFIN_CAPTURE_IMAGES=1
dotnet build tools/OptiFin.DemoServer -c Release -v q -nologo
dotnet run --no-build -c Release --project tools/OptiFin.DemoServer -- 8097 > "$OUT/serveur.log" 2>&1 &
for _ in $(seq 60); do curl -s -m 1 http://localhost:8097/System/Info/Public >/dev/null && break; sleep 0.5; done
visite() { # nom, placement, étapes…
  local nom=$1 place=$2; shift 2
  taskkill //IM OptiFin.exe //F >/dev/null 2>&1; rm -rf "$DATA"; mkdir -p "$DATA" "$OUT/$nom"
  printf "%s" "$place" > "$DATA/window.txt"
  timeout 300 "$EXE" --capture "$(cygpath -w "$OUT/$nom")" "$@"; echo "== $nom : code $?"
  grep -E "\[(E|W)|ERROR|WARN|rreur" "$DATA/optifin.log" | sort | uniq -c | head -40
}
D=demo:http://localhost:8097
visite large "0;0;1440;900;0" 00-connexion=3000 01-login=serveur:http://localhost:8097 02-accueil=$D 03-accueil=3000 04-accueil-bas=defiler:700 \
  05-biblios=page:Bibliotheques 06-biblio=bibliotheque:Films 07-biblio-series=bibliotheque:Séries 08-recherche=recherche:a 09-recherche-vide=recherche:zzzz \
  10-film=fiche:marees 11-film-bas=defiler:700 12-serie=fiche:veilleurs 13-serie-bas=defiler:700 14-reglages=page:Reglages 15-reglages-bas=defiler:900 \
  16-telechargements=telechargements $(cat ../.github/scripts/windows_visite_plus.txt 2>/dev/null) 90-surprise=surprise
visite etroit "0;0;960;640;0" 02-accueil=$D 03-accueil=3000 05-biblios=page:Bibliotheques 06-biblio=bibliotheque:Films 10-film=fiche:marees 12-serie=fiche:veilleurs \
  14-reglages=page:Reglages $(cat ../.github/scripts/windows_visite_plus.txt 2>/dev/null)
echo "== cache des images"; ls "$DATA/images" | wc -l; ls "$DATA/images" | grep -c part
# Chargement par l'appli elle-même, sans l'aide de l'outil de capture.
export OPTIFIN_CAPTURE_IMAGES=0
visite sans-aide "0;0;1440;900;0" 02-accueil=$D 03-accueil=4000 06-biblio=bibliotheque:Films 10-film=fiche:marees 12-serie=fiche:veilleurs
ls "$DATA/images" | wc -l
cat "$OUT/serveur.log" | sort | uniq -c | head -20
powershell -NoProfile -Command '
Add-Type -AssemblyName System.Drawing
$enc=[Drawing.Imaging.ImageCodecInfo]::GetImageEncoders()|?{$_.MimeType -eq "image/jpeg"}
$p=New-Object Drawing.Imaging.EncoderParameters 1; $p.Param[0]=New-Object Drawing.Imaging.EncoderParameter ([Drawing.Imaging.Encoder]::Quality),70L
Get-ChildItem out/visite -Recurse -Filter *.png | %{ $i=[Drawing.Image]::FromFile($_.FullName); $m=New-Object IO.MemoryStream; $b=New-Object Drawing.Bitmap $i; $b.Save($m,$enc,$p); "IMG "+$_.Directory.Name+"-"+$_.BaseName+" "+[Convert]::ToBase64String($m.ToArray()) }'
exit 0
