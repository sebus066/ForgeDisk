#!/bin/bash
# Essais d'écriture réels sur un disque virtuel (/dev/loop). À lancer en administrateur, sur une machine d'essai.
set -u
A=$(realpath "$1"); T=$(mktemp -d); ok=0; ko=0
verdict() { if [ "$1" = 0 ]; then ok=$((ok+1)); echo "  ok    $2"; else ko=$((ko+1)); echo "  ÉCHEC $2"; fi; }
refuse() { local nom=$1; shift; if "$@" >"$T/sortie" 2>&1; then verdict 1 "$nom"; else verdict 0 "$nom : $(tail -1 "$T/sortie")"; fi; }
neuf() { [ -n "${D:-}" ] && losetup -d "$D" 2>/dev/null; rm -f "$T/disque"; truncate -s "$1" "$T/disque"; D=$(losetup --find --show --partscan "${@:2}" "$T/disque"); udevadm settle; }
pareil() { python3 - "$1" "$2" <<'P'
import sys
a=open(sys.argv[1],'rb'); b=open(sys.argv[2],'rb'); n=0
while (x:=a.read(1<<20)):
    if b.read(len(x))!=x: sys.exit(1)
    n+=len(x)
reste=-n%512
sys.exit(b.read(reste)!=b'\0'*reste)
P
}

# Image de 90 Mo avec une table de partitions, dans tous les formats.
truncate -s 90M "$T/a.img"; echo 'start=2048, type=c' | sfdisk -q "$T/a.img"
dd if=/dev/urandom of="$T/a.img" bs=1M seek=2 count=60 conv=notrunc status=none; printf 'fin' >> "$T/a.img"
gzip -1k "$T/a.img"; bzip2 -1k "$T/a.img"; xz -0k "$T/a.img"; zstd -q1 "$T/a.img"; (cd "$T" && zip -q1 a.zip a.img)

echo "Écriture et relecture"
neuf 300M
for f in a.img a.img.gz a.img.bz2 a.img.xz a.img.zst a.zip; do
  "$A" flasher "$T/$f" "$D" --oui --virtuels >"$T/sortie" 2>&1; r=$?; [ $r != 0 ] && tail -3 "$T/sortie"
  verdict $r "flash de $f"; pareil "$T/a.img" "$D"; verdict $? "contenu identique ($f)"
done
blockdev --rereadpt "$D" 2>/dev/null; udevadm settle; [ -b "${D}p1" ]; verdict $? "partition visible"

echo "Refus"
"$A" disques | grep -q '/dev/' && r=1 || r=0; verdict $r "aucun disque de la machine dans la liste"
SYS=$(lsblk -no PKNAME "$(findmnt -no SOURCE /)" | head -1)
"$A" disques --virtuels | grep -q "/dev/$SYS\"" && r=1 || r=0; verdict $r "disque du système ($SYS) jamais proposé"
refuse "corruption détectée à la relecture" "$A" flasher "$T/a.img" "$D" --oui --virtuels --essai-corruption
head -c 20000000 "$T/a.img.xz" > "$T/coupe.xz"; refuse "archive coupée" "$A" flasher "$T/coupe.xz" "$D" --oui --virtuels
cp "$D" /dev/null; neuf 50M; refuse "disque trop petit" "$A" flasher "$T/a.img" "$D" --oui --virtuels
refuse "disque trop petit, découvert en route" "$A" flasher "$T/a.img.bz2" "$D" --oui --virtuels
[ "$(dd if="$D" bs=512 count=1 status=none | tr -d '\0' | wc -c)" = 0 ]; verdict $? "pas de table de partitions après un échec"
neuf 300M --read-only; refuse "disque protégé" "$A" flasher "$T/a.img" "$D" --oui --virtuels
neuf 300M; mkfs.vfat "$D" >/dev/null; mkdir -p /media/essai /opt/essai; mount "$D" /media/essai
"$A" flasher "$T/a.img" "$D" --oui --virtuels >"$T/sortie" 2>&1; verdict $? "volume ouvert par le bureau : démonté puis flashé"
neuf 300M; mkfs.vfat "$D" >/dev/null; mount "$D" /opt/essai; refuse "volume utilisé ailleurs" "$A" flasher "$T/a.img" "$D" --oui --virtuels; umount /opt/essai

echo "Dialogue avec l'interface"
neuf 300M
python3 - "$A" "$T/a.img" "$D" <<'P'
import json,subprocess,sys
a,img,d=sys.argv[1:]
image=json.loads(subprocess.check_output([a,'image',img])); drive=[x for x in json.loads(subprocess.check_output([a,'disques','--virtuels'])) if x['id']==d][0]
p=subprocess.run([a,'--agent'],input=json.dumps({'image':image,'drive':drive})+'\n',capture_output=True,text=True)
last=json.loads(p.stdout.splitlines()[-1]); print('   ',last)
# Hors essais, un disque virtuel n'est jamais accepté ; et l'entrée fermée vaut une annulation.
sys.exit('error' not in last)
P
verdict $? "l'agent refuse un disque virtuel"

echo "Clé Windows"
I=$T/iso; mkdir -p "$I/efi/boot" "$I/sources" "$T/wim"
echo efi > "$I/efi/boot/bootx64.efi"; echo boot > "$I/sources/boot.wim"; echo "$(seq 9)" > "$I/Un nom assez long.txt"
dd if=/dev/urandom of="$T/wim/x" bs=1M count=40 status=none; dd if=/dev/urandom of="$T/wim/y" bs=1M count=40 status=none
wimlib-imagex capture "$T/wim" "$I/sources/install.wim" --compress=none >/dev/null
genisoimage -quiet -udf -allow-limited-size -J -joliet-long -R -V WIN -o "$T/win.iso" "$I"
"$A" image "$T/win.iso" | grep -q '"is_windows": true'; verdict $? "ISO de Windows reconnue"
neuf 700M
FORGEDISK_LIMITE_WIM=50000000 "$A" flasher "$T/win.iso" "$D" --oui --virtuels >"$T/sortie" 2>&1; r=$?; [ $r != 0 ] && tail -3 "$T/sortie"; verdict $r "clé Windows écrite et relue"
blockdev --rereadpt "$D" 2>/dev/null; udevadm settle
fsck.vfat -n "${D}p1" >"$T/sortie" 2>&1; verdict $? "FAT32 sans erreur : $(tail -1 "$T/sortie")"
mkdir -p "$T/cle"; mount -o ro "${D}p1" "$T/cle"
diff -r -x 'install.*' "$I" "$T/cle"; verdict $? "fichiers identiques"
wimlib-imagex verify "$T/cle/sources/install.swm" --ref="$T/cle/sources/install*.swm" >/dev/null 2>&1; verdict $? "install.wim découpé en $(ls "$T/cle/sources" | grep -c swm) morceaux valides"
umount "$T/cle"; losetup -d "$D"
[ -z "$(ls -d /var/tmp/forgedisk-* 2>/dev/null)" ]; verdict $? "aucun reste temporaire"
rm -rf "$T"
echo; echo "$ok réussis, $ko échoués"; [ $ko = 0 ]
