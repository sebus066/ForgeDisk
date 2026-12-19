import { LOGOS, MARQUES } from './logos.js';
import { convient, fiche, modelesDe } from './fiches.js';

const { invoke } = window.__TAURI__.core;
const { listen } = window.__TAURI__.event;
const $ = id => document.getElementById(id);

// MARK: État

const etat = {
  ecran: 'choix',          // choix, travail, fini, echec
  etape: 'image',          // image, disque
  onglet: 'PC', recherche: '', avis: '',
  catalogue: { systems: [], unavailable: [], checked: null, refreshing: false, stored: 0 },
  choix: null,             // { system } ou { file }
  disques: [], disque: null, lecture: false,
  lien: '', resultats: [], lienEnCours: false,
  progres: null, annulation: false, resultat: null, erreur: '', nomDisque: '',
  plateforme: 'linux', decoupe: true, fiches: { fiches: [], mots: [], carte: { texte: '', site: '', sansPage: [] }, modeles: [] },
  modelePi: localStorage.getItem('modelePi') ?? '',   // filtre de l'onglet Raspberry Pi, vide : tous
};

const ONGLETS = {
  'PC': ['pc', 'Chercher un système pour PC ou Mac Intel'], 'Windows': [], 'Raspberry Pi': ['raspberry', 'Chercher un système pour Raspberry Pi'],
  'Orange Pi & co': ['boards', 'Chercher une carte : Orange Pi, Banana Pi, Rock, Odroid…'], 'Réseau': ['network', 'Chercher un pare-feu, un routeur ou un serveur'],
  'Outils': ['tools', 'Chercher un outil de dépannage ou de sécurité'], 'Lien': [], 'Fichier': [],
};
const SANS_TABLE = "Cette image n'a pas de table de partitions : l'appareil risque de ne pas démarrer dessus.";
const cle = s => s.family + s.name + s.url;
const nomChoix = () => (etat.choix?.system ?? etat.choix?.file)?.name;
const sansEmpreinte = s => s.checksum.kind === 'none';

// MARK: Aides d'affichage

/** Crée un élément. Les textes passent toujours par des nœuds de texte, jamais par du HTML. */
function h(type, options, ...enfants) {
  const el = document.createElement(type);
  for (const [nom, valeur] of Object.entries(options ?? {})) {
    if (nom.startsWith('on')) el.addEventListener(nom.slice(2), valeur);
    else if (nom === 'disabled' || nom === 'value') el[nom] = valeur;
    else if (valeur != null && valeur !== false) el.setAttribute(nom, valeur);
  }
  el.append(...enfants.flat().filter(e => e != null && e !== false && e !== ''));
  return el;
}
function svg(traces, classe) {
  const el = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  el.setAttribute('viewBox', '0 0 24 24');
  el.setAttribute('aria-hidden', 'true');
  if (classe) el.setAttribute('class', classe);
  for (const d of [traces].flat()) {
    const trace = document.createElementNS('http://www.w3.org/2000/svg', 'path');
    trace.setAttribute('d', d);
    el.append(trace);
  }
  return el;
}
const ROND = 'M12 3a9 9 0 1 0 0 18a9 9 0 1 0 0-18';
const SIGNES = {
  info: [ROND, 'M12 11v5.500', 'M12 7.700v.1'],
  loupe: ['M10.5 4a6.5 6.5 0 1 0 0 13a6.5 6.5 0 1 0 0-13', 'M15.5 15.5L20 20'], croix: ['M6 6l12 12', 'M18 6L6 18'], coche: 'M5 12.5l4.5 4.5L19 7.5',
  alerte: ['M12 4L2.8 20h18.4z', 'M12 10v4.5', 'M12 17.2v.1'], ecran: ['M3 5h18v11H3z', 'M9 20h6', 'M12 16v4'], puce: ['M7 7h10v10H7z', 'M10 3v4M14 3v4M10 17v4M14 17v4M3 10h4M3 14h4M17 10h4M17 14h4'],
  reseau: ['M9.5 3h5v5h-5z', 'M3 16h5v5H3z', 'M16 16h5v5h-5z', 'M12 8v4M5.5 16v-4h13v4'], outil: 'M14.5 6.5a4 4 0 0 1 5-3.9l-2.6 2.6 1.9 1.9 2.6-2.6a4 4 0 0 1-5.2 4.9L8 17.6A2.3 2.3 0 1 1 4.600 14.300l8.200-8.200',
  lien: ['M10 14a4 4 0 0 0 5.700 0l3.300-3.300a4 4 0 0 0-5.700-5.700L12 6.300', 'M14 10a4 4 0 0 0-5.700 0L5 13.300a4 4 0 0 0 5.700 5.700L12 17.700'],
  image: [ROND, 'M12 9.500a2.500 2.500 0 1 0 0 5a2.500 2.500 0 1 0 0-5'], fenetre: ['M3 5h18v14H3z', 'M3 9h18', 'M6 7v.1M8.500 7v.1'],
  cle: ['M7 9h10v10a2 2 0 0 1-2 2H9a2 2 0 0 1-2-2z', 'M9 9V3h6v6', 'M11 6v.1M13 6v.1'], carte: ['M6 3h8l4 4v14H6z', 'M9.500 6v3M12 6v3M14.500 8v1.500'],
  depot: ['M12 4v10', 'M8 10.500l4 4 4-4', 'M4 15v5h16v-5'], sortie: ['M8 16L17 7', 'M10 7h7v7'],
  rond: ROND, rondCoche: [ROND, 'M8 12.300l2.800 2.800L16 9.500'], rondPoint: [ROND, 'M12 10a2 2 0 1 0 0 4a2 2 0 1 0 0-4'],
};
const signe = (nom, classe = '') => svg(SIGNES[nom], `signe ${classe}`);

function logo(s) {
  let symbole = 'ecran', marque;
  if (s.fichier) symbole = s.is_windows ? 'fenetre' : 'image';
  else if (s.family === 'link') { symbole = 'lien'; if (s.url.startsWith('https://github.com/')) marque = 'github'; }
  else if (s.family === 'raspberry' || s.family === 'boards') {
    symbole = 'puce';
    if (s.family === 'raspberry') marque = s.name.startsWith('Raspberry Pi OS') ? 'raspberrypi' : s.name.startsWith('Ubuntu') ? 'ubuntu' : null;
    if (!marque && s.icon) {
      const image = h('img', { src: s.icon, alt: '', loading: 'lazy', referrerpolicy: 'no-referrer' });
      const cadre = h('span', { class: 'logo image' }, image);
      image.addEventListener('error', () => { cadre.className = 'logo'; cadre.replaceChildren(signe('puce')); });
      return cadre;
    }
  } else {
    marque = MARQUES.find(([debut]) => s.name.startsWith(debut))?.[1];
    if (s.family === 'network') symbole = 'reseau';
    if (s.family === 'tools') symbole = 'outil';
  }
  const el = h('span', { class: 'logo' }, marque ? svg(LOGOS[marque][1]) : signe(symbole));
  if (marque) el.style.background = LOGOS[marque][0];
  return el;
}

function octets(n) {
  const unites = ['o', 'ko', 'Mo', 'Go', 'To'];
  let u = 0;
  while (n >= 999.5 && u < 4) { n /= 1000; u++; }
  const decimales = u < 2 || n >= 100 ? 0 : u === 2 ? 1 : 2;
  return `${n.toLocaleString('fr-FR', { maximumFractionDigits: decimales })} ${unites[u]}`;
}
function duree(s) {
  s = Math.max(1, Math.round(s));
  const [heures, minutes, secondes] = [Math.floor(s / 3600), Math.floor(s / 60) % 60, s % 60];
  if (heures) return `${heures} h ${minutes} min`;
  return minutes ? `${minutes} min ${secondes} s` : `${secondes} s`;
}
const simple = t => t.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase();
const avis = texte => texte && h('div', { class: 'avis', role: 'status' }, signe('alerte'), h('span', {}, texte));
const bouton = (texte, action, options) => h('button', { class: 'bouton', onclick: action, ...options }, texte);
const lien = (texte, action) => h('button', { class: 'lien', onclick: action }, texte);
const roue = grande => h('span', { class: grande ? 'roue grande' : 'roue' });

// MARK: La plaque, à gauche

{
  // Le trait se referme après 23 tours ; les deux rayons laissent le centre libre.
  let d = '';
  for (let i = 0; i <= 4600; i++) {
    const t = i / 4600 * 23 * 2 * Math.PI, r = 118 * (0.81 + 0.19 * Math.cos(t * 60 / 23));
    d += `${i ? 'L' : 'M'}${(r * Math.sin(t)).toFixed(2)} ${(-r * Math.cos(t)).toFixed(2)}`;
  }
  for (const trace of document.querySelectorAll('#rosace path')) trace.setAttribute('d', d + 'Z');
}

function dessinerPlaque() {
  const { ecran, progres, choix } = etat;
  const part = ecran === 'fini' ? 1 : ecran === 'travail' ? progres.fraction ?? (progres.phase === 'finishing' ? 1 : 0) : 0;
  const trait = document.querySelector('#rosace .trait');
  trait.style.strokeDashoffset = 1 - part;
  trait.style.visibility = part > 0 ? 'visible' : 'hidden';

  let centre;
  if (ecran === 'travail') centre = progres.fraction == null ? roue(true) : h('span', { class: 'pourcent' }, `${Math.floor(progres.fraction * 100)} %`);
  else if (ecran === 'fini') centre = signe('coche');
  else if (ecran === 'echec') centre = signe('croix');
  else if (choix) centre = logo(choix.system ?? { ...choix.file, fichier: true });
  else centre = 'ForgeDisk';
  // La roue garde son élan : on ne la recrée pas à chaque avancée.
  if (!(ecran === 'travail' && progres.fraction == null && $('centre').querySelector('.roue'))) $('centre').replaceChildren(centre);

  const libre = ecran === 'choix';
  const ligne = (titre, valeur, etape) => h('button', {
    class: `ligne ${libre && etat.etape === etape ? 'active' : ''}`, disabled: !libre, title: valeur, 'data-cle': etape,
    onclick: () => { etat.etape = etape; dessiner(); },
  }, h('span', {}, titre), h('b', {}, valeur));
  const aTelecharger = choix?.system && !choix.system.downloaded;
  garderFocus($('resume'), [
    ligne('Image', nomChoix() ?? 'À choisir', 'image'),
    ligne('Disque', libre ? etat.disque?.name ?? 'À choisir' : etat.nomDisque, 'disque'),
    ...(libre ? [h('button', { id: 'flasher', 'data-cle': 'flasher', disabled: !choix || !etat.disque || etat.lecture, onclick: confirmer }, aTelecharger ? 'Télécharger et flasher' : 'Flasher')] : []),
  ]);
}

/** Remplace le contenu sans perdre l'élément actif au clavier ni la position dans la liste. */
function garderFocus(parent, enfants) {
  const actif = parent.contains(document.activeElement) ? document.activeElement : null;
  const reprise = actif?.dataset.cle, curseur = actif?.selectionStart;
  const defilement = parent.querySelector('.liste')?.scrollTop;
  parent.replaceChildren(...enfants.filter(Boolean));
  if (defilement) { const liste = parent.querySelector('.liste'); if (liste) liste.scrollTop = defilement; }
  if (!reprise) return;
  const cible = [...parent.querySelectorAll('[data-cle]')].find(e => e.dataset.cle === reprise);
  cible?.focus({ preventScroll: true });
  if (curseur != null && cible?.setSelectionRange) cible.setSelectionRange(curseur, curseur);
}

// MARK: Étape 1, l'image

function trouver(famille) {
  const mots = simple(etat.recherche).split(/\s+/).filter(Boolean);
  return etat.catalogue.systems.filter(s => s.family === famille && convient(s, etat.modelePi, etat.fiches) && mots.every(m => simple(`${s.name} ${s.detail}`).includes(m)));
}

const listeSystemes = systemes => h('div', { class: 'liste' }, systemes.map(s => {
  const choisi = etat.choix?.system && cle(etat.choix.system) === cle(s);
  return h('div', { class: 'duo' },
    h('button', { class: `carte ${choisi ? 'choisie' : ''}`, title: s.detail, 'data-cle': cle(s), 'aria-pressed': String(!!choisi), onclick: () => choisir(s) },
      logo(s), h('span', { class: 'corps' }, h('b', {}, s.name), h('span', {}, s.detail)),
      h('span', { class: 'droite' }, s.download_size && h('span', {}, octets(s.download_size)),
        sansEmpreinte(s) ? h('span', { class: 'alerte-texte' }, 'Sans empreinte') : s.downloaded && h('span', { class: 'cuivre' }, 'Déjà téléchargé'))),
    h('button', { class: 'info', title: "C'est quoi ?", 'aria-label': `C'est quoi, ${s.name} ?`, 'data-cle': `info ${cle(s)}`, onclick: () => montrerFiche(s) }, signe('info')));
}));

function montrerFiche(s) {
  const boite = $('question'), f = fiche(s, etat.fiches);
  const ligne = (nom, valeur) => valeur && [h('dt', {}, nom), h('dd', {}, valeur)];
  boite.replaceChildren(h('div', { class: 'tete' }, logo(s), h('h1', {}, s.name)), h('p', { class: 'grand' }, f.texte),
    f.precisions.length > 0 && h('ul', {}, f.precisions.map(t => h('li', {}, t))) || '',
    h('dl', {}, ligne('Fichier', decodeURIComponent(s.url.split('/').pop())), ligne('Modèles', modelesDe(s, etat.fiches).join(', ')), ligne('Taille', s.download_size && octets(s.download_size)),
      ligne('Empreinte', sansEmpreinte(s) ? "Non publiée : l'image ne pourra pas être contrôlée" : "Publiée : l'image sera contrôlée avant le flash")),
    h('div', { class: 'rangee' }, h('button', { class: 'lien externe', onclick: () => invoke('open_page', { address: f.site }).catch(e => { boite.close(); prevenir(e); }) }, f.lien, signe('sortie')),
      h('span', { class: 'pousse' }), bouton('Fermer', () => boite.close(), { autofocus: '' }), bouton('Choisir', () => { boite.close(); choisir(s); })));
  boite.showModal();
}

function filtrerModele(nom) {
  etat.modelePi = nom; localStorage.setItem('modelePi', nom);
  const liste = document.querySelector('#volet .liste'); if (liste) liste.scrollTop = 0;
  dessiner();
}

function choixModele() {
  const menu = h('select', { class: etat.modelePi ? 'actif' : '', 'data-cle': 'modele', 'aria-label': 'Modèle de Raspberry Pi', title: 'Ne montrer que les images qui vont sur ce modèle', onchange: e => filtrerModele(e.target.value) },
    h('option', { value: '' }, 'Tous les modèles'), etat.fiches.modeles.map(m => h('option', { value: m.nom }, m.titre)));
  menu.value = etat.modelePi;
  return menu;
}

function voletCatalogue() {
  const [famille, invite] = ONGLETS[etat.onglet], { catalogue: c, recherche } = etat;
  const systemes = trouver(famille), modele = famille === 'raspberry' ? etat.modelePi : '';
  const champ = h('div', { class: 'champ' }, signe('loupe', 'gris'),
    h('input', { 'data-cle': 'recherche', type: 'text', placeholder: invite, 'aria-label': invite, value: recherche, spellcheck: 'false', oninput: e => { etat.recherche = e.target.value; dessiner(); } }),
    recherche && h('button', { class: 'gris', 'aria-label': 'Effacer la recherche', onclick: () => { etat.recherche = ''; dessiner(); } }, signe('croix')));
  let corps;
  if (systemes.length) corps = listeSystemes(systemes);
  else if (recherche && c.systems.length) {
    corps = h('div', { class: 'vide-centre' }, h('p', {}, `Rien ici pour « ${recherche} »${modele && ` avec le ${modele}`}.`),
      modele && bouton('Chercher dans tous les modèles', () => filtrerModele('')),
      // Le système cherché est peut-être rangé dans un autre onglet.
      Object.keys(ONGLETS).filter(o => ONGLETS[o][0] && o !== etat.onglet).map(o => [o, trouver(ONGLETS[o][0]).length]).filter(([, n]) => n)
        .map(([o, n]) => bouton(`Voir dans ${o} (${n})`, () => changerOnglet(o))));
  } else if (c.refreshing) corps = h('div', { class: 'vide-centre' }, roue(true), h('p', {}, 'Recherche des dernières versions…'));
  else corps = h('div', { class: 'vide-centre' }, h('p', {}, 'Le catalogue ne répond pas. Vérifie ta connexion à Internet.'), bouton('Réessayer', actualiser));

  const pied = h('div', { class: 'pied' },
    c.refreshing ? [roue(), 'Mise à jour de la liste…'] : c.checked && [`Liste à jour ${dateListe(c.checked)}`, lien('Actualiser', actualiser)],
    !c.refreshing && c.unavailable.length > 0 && h('span', { class: 'coupe', title: c.unavailable.join(', ') }, `Sans réponse : ${c.unavailable.join(', ')}`),
    h('span', { class: 'espace' }),
    c.stored > 0 && [`Images gardées : ${octets(c.stored)}`, lien('Supprimer…', supprimerImages)]);
  return [famille === 'raspberry' ? h('div', { class: 'filtres' }, champ, choixModele()) : champ, corps, pied];
}

function dateListe(secondes) {
  const date = new Date(secondes * 1000), heure = date.toLocaleTimeString('fr-FR', { hour: '2-digit', minute: '2-digit' });
  return date.toDateString() === new Date().toDateString() ? `à ${heure}` : `le ${date.toLocaleDateString('fr-FR', { day: 'numeric', month: 'long' })} à ${heure}`;
}

/** Microsoft ne publie pas d'adresse fixe pour ses ISO : on ouvre sa page, puis ForgeDisk prépare la clé. */
const PAGES = [
  ['Windows 11', 'PC à processeur Intel ou AMD', 'https://www.microsoft.com/fr-fr/software-download/windows11'],
  ['Windows 11 Arm64', 'PC à processeur ARM', 'https://www.microsoft.com/fr-fr/software-download/windows11arm64'],
  ['Windows 10', 'Plus de mises à jour de sécurité gratuites', 'https://www.microsoft.com/fr-fr/software-download/windows10ISO'],
  ['Windows Server 2025', "Version d'évaluation de 180 jours", 'https://www.microsoft.com/fr-fr/evalcenter/download-windows-server-2025'],
];
function voletWindows() {
  return [h('h2', {}, "1. Télécharge l'ISO chez Microsoft"),
    h('div', { class: 'liste', style: 'flex: 0 1 auto' }, PAGES.map(([nom, detail, adresse]) => h('button', { class: 'carte', 'data-cle': nom, onclick: () => invoke('open_page', { address: adresse }).catch(prevenir) },
      h('span', { class: 'logo' }, signe('fenetre')), h('span', { class: 'corps' }, h('b', {}, nom), h('span', {}, detail)), signe('sortie')))),
    h('h2', {}, '2. Donne-la à ForgeDisk'),
    h('div', { class: 'rangee' }, bouton("Choisir l'ISO…", choisirFichier, { disabled: etat.lecture }), etat.lecture && roue(),
      h('span', { class: 'gris' }, 'ForgeDisk prépare une clé qui démarre, pour PC en UEFI.')),
    h('div', { class: 'pousse' }),
    !etat.decoupe && h('p', { class: 'gris choisir' }, 'Les ISO récentes demandent l\'outil gratuit wimlib. Sur Debian, Ubuntu et Mint : ', h('b', {}, 'sudo apt install wimtools'), '. Sur Fedora : ', h('b', {}, 'sudo dnf install wimlib-utils'), '.')];
}

function voletLien() {
  const { lienEnCours, resultats } = etat;
  return [h('form', { class: 'rangee', onsubmit: e => { e.preventDefault(); chercherLien(); } },
    h('div', { class: 'champ' }, h('input', { 'data-cle': 'lien', type: 'text', placeholder: 'https://… ou auteur/projet sur GitHub', 'aria-label': 'Adresse', value: etat.lien, spellcheck: 'false',
      oninput: e => { etat.lien = e.target.value; e.target.form.querySelector('.bouton').disabled = !etat.lien.trim(); } })),
    h('button', { class: 'bouton', disabled: !etat.lien.trim() || lienEnCours }, 'Chercher')),
  lienEnCours ? h('div', { class: 'vide-centre' }, roue(true))
    : resultats.length ? listeSystemes(resultats)
      : h('div', { class: 'vide-centre' }, h('p', {}, "Colle le lien direct d'une image, ou l'adresse d'un dépôt GitHub."),
        h('p', {}, 'Pour un dépôt, ForgeDisk liste les images de ses dernières versions publiées.'))];
}

function voletFichier() {
  // Sous Windows, une app lancée en administrateur ne reçoit pas les fichiers déposés depuis l'Explorateur.
  const depot = etat.plateforme !== 'windows';
  return [h('div', { class: 'vide-centre cadre' }, etat.lecture ? [roue(true), h('p', {}, "Lecture de l'image…")]
    : [signe('depot'), h('strong', {}, depot ? 'Dépose une image ici' : 'Choisis une image sur ton PC'), h('p', {}, 'img, iso, gz, xz, bz2, zip ou zst'), bouton('Choisir un fichier…', choisirFichier)])];
}

const onglets = () => h('div', { class: 'onglets', role: 'tablist' }, Object.keys(ONGLETS).map(nom =>
  h('button', { role: 'tab', 'aria-selected': String(nom === etat.onglet), 'data-cle': nom, onclick: () => changerOnglet(nom) }, nom)));
function changerOnglet(nom) { etat.onglet = nom; etat.avis = ''; $('volet').replaceChildren(); dessiner(); if (nom === 'Lien') document.querySelector('.champ input')?.focus(); }

// MARK: Étape 2, le disque

function voletDisque() {
  const interdit = 'Les disques internes ne sont jamais proposés.';
  return [h('h1', {}, 'Sur quel disque ?'), h('p', { class: 'gris' }, `Tout son contenu sera effacé. ${interdit}`), avis(etat.avis),
    etat.disques.length ? h('div', { class: 'liste' }, etat.disques.map(d => {
      const choisi = etat.disque?.id === d.id, volumes = d.volumes.length ? d.volumes.join(', ') : 'Aucun volume lisible';
      return h('button', { class: `carte ${choisi ? 'choisie' : ''}`, disabled: !!d.obstacle, 'data-cle': d.id, 'aria-pressed': String(choisi), onclick: () => { etat.disque = d; dessiner(); } },
        h('span', { class: 'logo' }, signe(d.bus === 'SD' ? 'carte' : 'cle')),
        h('span', { class: 'corps' }, h('b', {}, d.name), h('span', {}, d.obstacle ?? (grand(d) ? `Grand disque : ${volumes}` : volumes))),
        h('span', {}, octets(d.size)), signe(choisi ? 'rondCoche' : 'rond', choisi ? '' : 'vide'));
    })) : h('div', { class: 'vide-centre' }, signe('cle'), h('strong', {}, 'Branche une clé USB ou une carte SD'), h('p', {}, 'Elle apparaîtra ici toute seule.'))];
}
const grand = d => d.size > 128e9;

// MARK: Travail en cours et résultat

const PHASES = { downloading: 'Téléchargement', checking: "Contrôle de l'image", preparing: 'Préparation du disque', writing: 'Flash', finishing: 'Finalisation', verifying: 'Vérification' };

function voletTravail() {
  const p = etat.progres;
  const etapes = [['Flash', ['preparing', 'writing', 'finishing']], ['Vérification du disque', ['verifying']]];
  if (etat.choix.system) etapes.unshift(['Téléchargement', ['downloading']], ["Contrôle de l'image", ['checking']]);
  const cours = etapes.findIndex(e => e[1].includes(p.phase));
  let detail;
  if (p.phase === 'checking') detail = "Comparaison avec l'empreinte officielle. Rien n'est encore effacé.";
  else if (p.phase === 'preparing') detail = [etat.plateforme === 'linux' && 'Autorise le flash avec ton mot de passe.', etat.choix.file?.is_windows && "La lecture de l'ISO peut prendre quelques minutes."].filter(Boolean).join(' ') || 'Ouverture du disque…';
  else if (p.phase === 'finishing') detail = 'Ne débranche pas le disque.';
  else if (!p.bytes) detail = 'Démarrage…';
  else {
    detail = `${octets(p.bytes)} à ${octets(p.speed)}/s`;
    if (p.fraction > 0.02 && p.speed > 0) detail += `, reste ${duree(p.bytes / p.fraction * (1 - p.fraction) / p.speed)}`;
  }
  return [h('h1', {}, PHASES[p.phase]), h('p', { class: 'gris', style: 'font-variant-numeric: tabular-nums' }, detail),
    h('ul', { class: 'etapes' }, etapes.map(([nom], i) => h('li', { class: i < cours ? 'faite' : i === cours ? 'cours' : '' },
      signe(i < cours ? 'rondCoche' : i === cours ? 'rondPoint' : 'rond'), nom))),
    avis(etat.avis),
    bouton(etat.annulation ? 'Annulation…' : 'Annuler', annuler, { disabled: etat.annulation || p.phase === 'finishing', 'data-cle': 'annuler' })];
}

function voletFini() {
  const r = etat.resultat;
  return [h('h1', {}, 'Flashé et vérifié'), h('p', { class: 'grand' }, r.ejected ? 'Tu peux retirer le disque.' : 'Éjecte le disque depuis ton explorateur de fichiers avant de le retirer.'),
    h('p', { class: 'gris' }, `${octets(r.bytes)} en ${duree(r.seconds)}`), !r.bootable && avis(SANS_TABLE), h('div', { class: 'pousse' }),
    h('div', { class: 'rangee' }, bouton('Flasher la même sur un autre disque', () => recommencer(true)), bouton('Autre image', () => recommencer(false)))];
}
const voletEchec = () => [h('h1', {}, "Ça n'a pas marché"), h('p', { class: 'grand choisir' }, etat.erreur), h('div', { class: 'pousse' }), bouton('Réessayer', () => recommencer(true))];

function dessiner() {
  dessinerPlaque();
  const volet = $('volet'), { ecran, onglet } = etat;
  volet.className = ecran === 'choix' ? '' : 'travail';
  let contenu;
  if (ecran === 'travail') contenu = voletTravail();
  else if (ecran === 'fini') contenu = voletFini();
  else if (ecran === 'echec') contenu = voletEchec();
  else if (etat.etape === 'disque') contenu = voletDisque();
  else {
    const corps = onglet === 'Windows' ? voletWindows() : onglet === 'Lien' ? voletLien() : onglet === 'Fichier' ? voletFichier() : voletCatalogue();
    contenu = [h('h1', {}, 'Que veux-tu flasher ?'), onglets(), avis(etat.avis), ...corps];
  }
  garderFocus(volet, contenu);
}

// MARK: Actions

const prevenir = texte => { etat.avis = String(texte); dessiner(); };

async function fixerChoix(choix) {
  etat.choix = choix;
  await invoke('choose', { choice: choix });
  await lireDisques();
}

async function lireDisques() {
  try { recevoirDisques(await invoke('disks')); } catch (e) { recevoirDisques({ error: String(e) }); }
}
function recevoirDisques(recu) {
  if (etat.ecran === 'travail') return;
  const liste = Array.isArray(recu) ? recu : [];
  if (recu.error) etat.avis = recu.error;
  // La sélection ne survit que si c'est exactement le même disque, et qu'il convient toujours.
  const meme = (a, b) => JSON.stringify(a) === JSON.stringify(b);
  etat.disque = etat.disque && liste.find(d => meme(d, etat.disque) && !d.obstacle) || null;
  etat.disques = liste;
  dessiner();
}

async function choisir(systeme) {
  etat.avis = sansEmpreinte(systeme) ? "Cette image n'a pas d'empreinte publiée : ForgeDisk ne pourra pas contrôler que le téléchargement est intact." : '';
  etat.etape = 'disque';
  await fixerChoix({ system: systeme });
  if (systeme.download_size) return;
  const taille = await invoke('measure', { system: systeme }).catch(() => null);
  if (taille && etat.ecran === 'choix' && etat.choix?.system === systeme) fixerChoix({ system: { ...systeme, download_size: taille } });
}

async function choisirFichier() {
  const chemin = await invoke('pick').catch(prevenir);
  if (chemin) lireFichier(chemin);
}

async function lireFichier(chemin) {
  if (etat.ecran === 'travail' || etat.lecture) return;
  Object.assign(etat, { ecran: 'choix', etape: 'image', onglet: 'Fichier', lecture: true, avis: '' });
  dessiner();
  try {
    const file = await invoke('inspect', { path: chemin });
    etat.lecture = false;
    etat.etape = 'disque';
    if (file.is_windows) etat.onglet = 'Windows';
    else if (!file.has_partition_table) etat.avis = SANS_TABLE;
    await fixerChoix({ file });
  } catch (e) {
    etat.lecture = false;
    await fixerChoix(null);
    prevenir(e);
  }
}

async function chercherLien() {
  if (!etat.lien.trim() || etat.lienEnCours) return;
  Object.assign(etat, { lienEnCours: true, resultats: [], avis: '' });
  dessiner();
  try { etat.resultats = await invoke('resolve', { text: etat.lien }); } catch (e) { etat.avis = String(e); }
  etat.lienEnCours = false;
  dessiner();
}

let derniereRecherche = 0;
function actualiser() { derniereRecherche = Date.now(); etat.catalogue.refreshing = true; dessiner(); invoke('refresh'); }
/** Liste absente ou vieille d'une heure, sans insister plus d'une fois toutes les 30 secondes. */
function actualiserSiVieux() {
  const { systems, checked, unavailable, refreshing } = etat.catalogue, age = Date.now() / 1000 - (checked ?? 0);
  // La liste gardée par une ancienne version ne dit pas quels Raspberry Pi vont avec chaque image.
  const sansModeles = systems.some(s => s.family === 'raspberry' && !s.devices);
  if (!refreshing && etat.ecran !== 'travail' && (age > 3600 || age < 0 || sansModeles || unavailable.length) && Date.now() - derniereRecherche > 30000) actualiser();
}
async function lireCatalogue() { etat.catalogue = await invoke('catalogue'); rafraichirChoix(); dessiner(); }
/** Après un téléchargement ou un ménage, l'image choisie n'a plus le même état. */
function rafraichirChoix() {
  const s = etat.choix?.system, neuf = s && etat.catalogue.systems.find(x => cle(x) === cle(s));
  if (neuf) etat.choix = { system: { ...s, downloaded: neuf.downloaded } };
}

/** Question à deux réponses. La touche Entrée choisit toujours la réponse sans risque. */
function demander(titre, textes, accord) {
  const boite = $('question');
  return new Promise(reponse => {
    boite.replaceChildren(h('h1', {}, titre), ...textes.filter(Boolean).map(t => h('p', {}, t)),
      h('div', { class: 'rangee' }, bouton('Annuler', () => boite.close('non'), { autofocus: '' }), bouton(accord, () => boite.close('oui'), { class: 'bouton danger' })));
    boite.returnValue = 'non';
    boite.addEventListener('close', () => reponse(boite.returnValue === 'oui'), { once: true });
    boite.showModal();
  });
}

async function supprimerImages() {
  if (!await demander('Supprimer les images téléchargées ?', [`Cela libère ${octets(etat.catalogue.stored)}. Il faudra les télécharger à nouveau pour les flasher.`], 'Supprimer')) return;
  await invoke('remove_images').catch(prevenir);
  lireCatalogue();
}

async function confirmer() {
  const { choix, disque } = etat;
  if (!choix || !disque) return;
  const accord = await demander(`Effacer « ${disque.name} » ?`, [
    `Tout le contenu de ce disque de ${octets(disque.size)} (${disque.id}) sera définitivement remplacé par ${nomChoix()}.`,
    disque.volumes.length && `Volumes effacés : ${disque.volumes.join(', ')}.`,
    grand(disque) && "Attention, c'est un grand disque : vérifie que ce n'est pas une sauvegarde.",
    choix.system && sansEmpreinte(choix.system) && "Cette image n'a pas d'empreinte publiée : ne continue que si tu fais confiance à sa source.",
  ], 'Effacer et flasher');
  // Le disque a pu être débranché pendant la question.
  if (!accord) return;
  if (etat.disque !== disque && JSON.stringify(etat.disque) !== JSON.stringify(disque)) return prevenir('Le disque a changé ou a été débranché. Choisis-le à nouveau.');
  Object.assign(etat, { ecran: 'travail', nomDisque: disque.name, annulation: false, avis: '', progres: { phase: 'preparing', fraction: null, bytes: 0, speed: 0 } });
  dessiner();
  const { obstacle, ...drive } = disque;
  invoke('start', { choice: choix, drive }).catch(e => { Object.assign(etat, { ecran: 'echec', erreur: String(e) }); dessiner(); });
}

function annuler() { etat.annulation = true; invoke('cancel'); dessiner(); }

function recommencer(garder) {
  Object.assign(etat, { ecran: 'choix', avis: '', disque: null });
  etat.etape = garder && etat.choix ? 'disque' : 'image';
  if (garder) { dessiner(); lireDisques(); } else fixerChoix(null);
}

function recevoirTravail(message) {
  if (message.progress) { etat.progres = message.progress; return dessiner(); }
  etat.disque = null;
  if (message.done) Object.assign(etat, { ecran: 'fini', resultat: message.done });
  else if (message.error === 'Flash annulé.') Object.assign(etat, { ecran: 'choix', etape: 'disque', avis: ['writing', 'finishing', 'verifying'].includes(etat.progres.phase) ? 'Flash annulé. Le disque est incomplet : il faudra le flasher à nouveau ou le formater.' : 'Flash annulé. Rien n\'a été effacé.' });
  else Object.assign(etat, { ecran: 'echec', erreur: message.error });
  lireDisques();
  lireCatalogue().then(actualiserSiVieux);
}

// MARK: Démarrage

listen('disques', e => recevoirDisques(e.payload));
listen('catalogue', e => { etat.catalogue = e.payload; rafraichirChoix(); if (etat.ecran === 'choix') dessiner(); });
listen('travail', e => recevoirTravail(e.payload));
listen('fermeture', () => prevenir("Le flash est en cours. Annule-le avant de fermer ForgeDisk."));
listen('tauri://drag-enter', () => { $('depot').hidden = etat.ecran === 'travail'; });
listen('tauri://drag-leave', () => { $('depot').hidden = true; });
listen('tauri://drag-drop', e => { $('depot').hidden = true; if (e.payload.paths?.[0]) lireFichier(e.payload.paths[0]); });
document.addEventListener('contextmenu', e => { if (!e.target.closest('input, .choisir')) e.preventDefault(); });

invoke('context').then(c => { etat.plateforme = c.platform; etat.decoupe = c.splitter; etat.fiches = c.sheets; dessiner(); });
dessiner();
lireDisques();
lireCatalogue().then(() => {
  actualiserSiVieux();
  setInterval(actualiserSiVieux, 300000);
  addEventListener('focus', actualiserSiVieux);
  addEventListener('online', actualiserSiVieux);
});
