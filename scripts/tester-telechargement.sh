#!/bin/bash
# Essais du téléchargement avec un petit serveur local. N'écrit sur aucun disque.
set -u   # pas de pipefail : plusieurs essais attendent un échec de l'outil
cd "$(dirname "$0")/.."
swift build || exit 1
cli=$PWD/.build/debug/burin-cli
t=$(mktemp -d)
trap 'kill $serveur 2>/dev/null; rm -rf "$t"' EXIT
cd "$t"
head -c 12000000 /dev/urandom > i.img; gzip -k i.img
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
cat > serveur.py <<'P'
import http.server, re, time
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        mode, name = self.path.strip('/').split('/')
        data = open(name, 'rb').read(); start = 0
        m = re.match(r'bytes=(\d+)-', self.headers.get('Range') or '')
        if mode == 'erreur': self.send_error(404); return
        if m and mode != 'sansreprise': start = int(m[1])
        with open('requetes.log', 'a') as f: f.write(f'{self.path} {start}\n')
        self.send_response(206 if start else 200)
        self.send_header('Content-Length', str(len(data) - start)); self.end_headers()
        body = data[start:]
        try:
            if mode == 'coupe' and not start: self.wfile.write(body[:5000000]); self.wfile.flush(); self.connection.close(); return
            for i in range(0, len(body), 1 << 20):
                self.wfile.write(body[i:i + (1 << 20)])
                if mode == 'lent': time.sleep(0.1)
        except OSError: pass
    def log_message(self, *a): pass
s = http.server.ThreadingHTTPServer(('127.0.0.1', 0), H)
open('port', 'w').write(str(s.server_port)); s.serve_forever()
P
python3 serveur.py & serveur=$!
for _ in $(seq 50); do [ -s port ] && break; sleep 0.1; done
u=http://127.0.0.1:$(cat port)
echecs=0
verdict() { if [ "$2" = 0 ]; then echo "ok      $1"; else echo "ÉCHEC   $1"; echecs=$((echecs + 1)); fi; }
tele() { "$cli" test-telechargement "$@" 2>&1; }

f=$(tele $u/normal/i.img dl "$(sha i.img)" a); cmp -s "$f" i.img; verdict "téléchargement vérifié" $?
avant=$(wc -l < requetes.log); tele $u/normal/i.img dl "$(sha i.img)" a >/dev/null
[ "$(wc -l < requetes.log)" = "$avant" ]; verdict "déjà téléchargé : pas de nouvelle requête" $?
f=$(tele $u/normal/i.img.gz ex "$(sha i.img)" b); cmp -s "$f" i.img.gz; verdict "empreinte de l'image décompressée" $?
tele $u/normal/i.img dl "$(sha i.img.gz)" c | grep -q "empreinte officielle"; verdict "mauvaise empreinte refusée" $?
[ -z "$(ls c)" ]; verdict "fichier douteux supprimé" $?
tele $u/normal/i.img.gz ex "$(sha i.img.gz)" d | grep -q "empreinte officielle"; verdict "mauvaise empreinte décompressée refusée" $?
tele $u/coupe/i.img dl "$(sha i.img)" e | grep -q "reprendra"; verdict "coupure signalée" $?
f=$(tele $u/coupe/i.img dl "$(sha i.img)" e); cmp -s "$f" i.img; verdict "reprise après coupure" $?
grep '/coupe/' requetes.log | tail -1 | grep -qv ' 0$'; verdict "la reprise ne repart pas de zéro" $?
tele $u/lent/i.img dl "$(sha i.img)" g --simuler-annulation | grep -q "annulée"; verdict "annulation" $?
ls g/*.part >/dev/null 2>&1; verdict "annulation : le morceau reçu est gardé" $?
mkdir h; head -c 3000000 i.img > "h/$(sha i.img | cut -c1-12)-i.img.part"
f=$(tele $u/sansreprise/i.img dl "$(sha i.img)" h); cmp -s "$f" i.img; verdict "serveur sans reprise : on recommence" $?
tele $u/erreur/i.img dl "$(sha i.img)" j | grep -q "404"; verdict "erreur du serveur signalée" $?
f=$(tele $u/normal/i.img libre - k); cmp -s "$f" i.img; verdict "lien sans empreinte" $?
echo vieux > "$f"; f=$(tele $u/normal/i.img libre - k); cmp -s "$f" i.img; verdict "lien sans empreinte : jamais réutilisé" $?
[ $echecs = 0 ] && echo "Tout est bon." || { echo "$echecs échec(s)"; exit 1; }
