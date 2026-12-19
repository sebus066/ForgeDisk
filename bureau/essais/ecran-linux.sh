#!/bin/bash
# Ouvre l'application dans un bureau virtuel et prend une photo. Échoue si elle se ferme ou si l'écran reste vide.
# Sans session D-Bus, la fenêtre reste noire : d'où dbus-run-session.
export PHOTO=$1 APP=$2
xvfb-run -a -s '-screen 0 1000x740x24' dbus-run-session bash -c '
  openbox & sleep 1
  "$APP" & P=$!
  for i in $(seq 12); do
    sleep 5; kill -0 $P || { echo "Application fermée"; exit 1; }
    import -window root "$PHOTO"; n=$(identify -format %k "$PHOTO"); echo "Écran : $n couleurs"
    [ "$n" -gt 1000 ] && { sleep 10; import -window root "$PHOTO"; kill $P; exit 0; }
  done
  echo "Écran resté vide"; kill $P; exit 1'
