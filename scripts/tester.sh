#!/bin/bash
# Essais du moteur sur des disques virtuels. Aucun vrai disque n'est touché.
set -u   # pas de pipefail : plusieurs essais attendent un échec de l'outil
cd "$(dirname "$0")/.."
swift build || exit 1
cli=$PWD/.build/debug/forgedisk-cli
t=$(mktemp -d)
trap 'for d in "$t"/*.dev; do [ -f "$d" ] && hdiutil detach -force "$(cat "$d")" >/dev/null 2>&1; done; rm -rf "$t"' EXIT

python3 - "$t" <<'P'
import os, sys
t = sys.argv[1]
d = bytearray(os.urandom(24 << 20) + bytes(9 << 20) + os.urandom(700))   # taille non multiple de 512
d[510:512] = b'\x55\xaa'
open(t + '/i.img', 'wb').write(d)
P
cd "$t"
gzip -k i.img & bzip2 -k i.img & zip -q 'i.zip' i.img & xz -k -T2 --block-size=4MiB i.img & zstd -q i.img & wait
cp i.img 'a[1].img'; zip -q crochets.zip 'a[1].img'; cat i.img.xz i.img.xz > double.xz
head -c 15000000 i.img.xz > tronque.xz
cp i.img deux.img; zip -q deux.zip i.img deux.img
mkfile -n 20m petit.img

disque() { # nom taille → crée un disque virtuel, écrit son identifiant dans nom.dev
  mkfile -n "$2" "$1.disk"
  hdiutil attach -nomount -imagekey diskimage-class=CRawDiskImage "$1.disk" | awk 'NR==1{print $1}' > "$1.dev"
}
verdict() { if [ "$2" = 0 ]; then echo "ok      $1"; else echo "ÉCHEC   $1"; echo x >> "$t/echecs"; [ -f "$1.log" ] && cat "$1.log"; fi; }
flasher() { local n=$1 f=$2; shift 2; "$cli" flasher "$f" "$(basename "$(cat "$n.dev")")" --oui --virtuel "$@" > "$n.log" 2>&1; }

cat > compare.py <<'P'
# Le disque doit contenir exactement l'image (répétée n fois), puis des zéros jusqu'au secteur suivant.
import sys
image = open(sys.argv[1], 'rb').read() * int(sys.argv[3])
disque = open(sys.argv[2], 'rb').read(len(image) + -len(image) % 512)
sys.exit(0 if disque == image + bytes(-len(image) % 512) else 'contenu différent')
P
bon() { # nom fichier [répétitions] : le contenu du disque doit être identique à l'image
  flasher "$1" "$2" && python3 compare.py i.img "$1.disk" "${3:-1}" >> "$1.log" 2>&1
  verdict "$1" $?
}
refus() { # nom fichier message options… : doit échouer avec ce message
  local n=$1 f=$2 m=$3; shift 3
  ! flasher "$n" "$f" "$@" && grep -q "$m" "$n.log"
  verdict "$n" $?
}

# hdiutil supporte mal les créations simultanées : on les enchaîne, puis on flashe en parallèle.
for n in brut gz bz2 xz zst zip crochets corruption annulation tronque; do disque $n 64m; done
disque xz-double 80m; disque trop-petit 20m; disque deborde 30m

bon brut i.img & bon gz i.img.gz & bon bz2 i.img.bz2 & bon xz i.img.xz & wait
bon zst i.img.zst & bon zip i.zip & bon crochets crochets.zip & bon xz-double double.xz 2 & wait
refus corruption i.img "vérification a échoué" --simuler-corruption &
refus annulation i.img "annulé" --simuler-annulation &
refus tronque tronque.xz "abîmée" &
refus trop-petit i.img.xz "Trop petit" &
refus deborde i.img.bz2 "plus grande que le disque" & wait

! python3 compare.py i.img corruption.disk 1 2>/dev/null; verdict "la comparaison du test voit une corruption" $?
# Après un échec, le disque ne doit pas sembler valide : son début est resté à zéro.
cmp -s -n 4194304 /dev/zero annulation.disk; verdict "annulation laisse un disque non démarrable" $?
cmp -s petit.img trop-petit.disk; verdict "refus sans rien écrire" $?

"$cli" info i.img.xz | grep -q "taille=$(stat -f %z i.img) partitions=true"; verdict "taille lue dans le .xz" $?
"$cli" info double.xz | grep -q "taille=inconnue"; verdict "xz à plusieurs flux : taille inconnue" $?
"$cli" info deux.zip 2>&1 | grep -q "plusieurs images"; verdict "zip ambigu refusé" $?
systeme=$(diskutil info -plist / | plutil -extract APFSPhysicalStores.0.APFSPhysicalStore raw - | sed 's/s[0-9]*$//')
! "$cli" disques --virtuel | grep -qE "^($systeme|$(diskutil info -plist / | plutil -extract ParentWholeDisk raw -))[[:space:]]"; verdict "disque système jamais listé" $?
! "$cli" disques | grep -q "Disk Image"; verdict "disques virtuels cachés par défaut" $?
"$cli" flasher i.img "$systeme" 2>&1 | grep -q "n'est pas un disque amovible"; verdict "flash du disque système refusé" $?

cat > passeur.py <<'P'
import os, socket, sys
jeton = sys.stdin.buffer.read(32)
s = socket.socket(fileno=os.dup(1))
if len(jeton) == 32: socket.send_fds(s, [b'\0'], [os.open(sys.argv[1], os.O_RDONLY)])
P
echo bonjour > b.txt
"$cli" test-descripteur "$(command -v python3)" "$t/passeur.py" "$t/b.txt" 2>&1 | grep -q bonjour; verdict "réception d'un descripteur" $?
"$cli" test-descripteur /usr/bin/false 2>&1 | grep -q "refusé l'accès"; verdict "refus d'autorisation bien signalé" $?

[ -f echecs ] && { echo "$(wc -l < echecs) échec(s)"; exit 1; }
echo "Tout est bon."
