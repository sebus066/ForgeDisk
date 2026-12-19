// Relève la liste des systèmes proposés, pour la notice. Usage, sur Mac : node docs/source/systemes.mjs
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';
import { fiche } from '../../bureau/www/fiches.js';

const racine = fileURLToPath(new URL('../../', import.meta.url)), dossier = mkdtempSync(`${tmpdir()}/forgedisk-`);
const onglets = { pc: 'PC', raspberry: 'Raspberry Pi', network: 'Réseau', tools: 'Outils' };
const codes = { 'PC': 'pc', 'Raspberry Pi': 'raspberry', 'Pare-feu et serveurs': 'network', 'Outils': 'tools', 'Autres cartes': 'boards' };
try {
  execFileSync('swift', ['build', '--product', 'forgedisk-cli'], { cwd: racine, stdio: 'ignore' });
  // La sortie est la liste telle que l'app la montre, sans les doublons entre sources.
  const sortie = execFileSync(`${racine}.build/debug/forgedisk-cli`, ['catalogue', `${dossier}/liste.json`], { stdio: ['ignore', 'pipe', 'ignore'], maxBuffer: 1 << 26 });
  const fiches = JSON.parse(readFileSync(`${racine}Resources/fiches.json`));
  const releves = Object.values(JSON.parse(readFileSync(`${dossier}/liste.json`)).snapshots).flatMap(s => s.systems);
  const details = new Map(releves.map(s => [s.name + s.url, s.detail]));
  const tous = sortie.toString().trim().split('\n').map(l => l.split('\t')).map(([famille, name, , , url]) => ({ family: codes[famille], name, url, detail: details.get(name + url) }));
  const ordre = (a, b) => a.nom.localeCompare(b.nom, 'fr', { numeric: true });
  const familles = Object.entries(onglets).map(([code, titre]) => {
    const lignes = new Map(), systemes = tous.filter(s => s.family === code);
    for (const s of systemes) {
      const f = fiches.fiches.filter(f => s.name.toLowerCase().startsWith(f.nom.toLowerCase())).sort((a, b) => b.nom.length - a.nom.length)[0];
      const nom = f ? f.titre ?? f.nom.trim() : s.name, { texte, site, lien } = fiche(s, fiches);
      const ligne = lignes.get(nom) ?? lignes.set(nom, { nom, texte, site: lien === 'Site officiel' ? site : '', versions: new Set() }).get(nom);
      const version = f ? s.name.slice(f.nom.length).replace(/^[\s_!-]+(?=\S)/, '').trim() : '';
      if (version) ligne.versions.add(version);
    }
    return { titre, nombre: systemes.length, lignes: [...lignes.values()].map(l => ({ ...l, versions: [...l.versions] })).sort(ordre) };
  });
  const cartes = new Map(), images = tous.filter(s => s.family === 'boards');
  for (const s of images) cartes.set(s.name, fiche(s, fiches).site);
  const date = new Intl.DateTimeFormat('fr-FR', { dateStyle: 'long' }).format(new Date());
  const tout = { date, total: tous.length, familles, imagesCartes: images.length, cartes: [...cartes].map(([nom, site]) => ({ nom, site })).sort(ordre) };
  writeFileSync(new URL('systemes.js', import.meta.url), `window.SYSTEMES = ${JSON.stringify(tout, null, 1)};\n`);
  console.log(tous.length, 'images,', familles.map(f => `${f.titre} ${f.lignes.length}`).join(', '), 'et', cartes.size, 'cartes');
} finally { rmSync(dossier, { recursive: true }); }
