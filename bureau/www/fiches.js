// Retrouve la description d'un système dans Resources/fiches.json. La même règle existe en Swift, dans Fiches.swift.
export function fiche(s, { fiches, mots, carte }) {
  const nom = s.name.toLowerCase(), recherche = { site: `https://duckduckgo.com/${encodeURIComponent(s.name.replace(/[^\p{L}\p{N}.]+/gu, ' ').trim()).replaceAll('%20', '+')}`, lien: 'Chercher sur le web' };
  let trouvee, reste = s.name;
  if (s.family === 'boards') {
    // Le nom du fichier contient le modèle : Armbian_26.11_Orangepi5_…
    const modele = s.url.split('/').pop().match(/^Armbian_(?:community_)?[^_]+_([^_]+)_/i)?.[1].toLowerCase();
    trouvee = { texte: carte.texte.replace('{nom}', s.name), ...(modele ? { site: carte.site + (carte.sansPage.includes(modele) ? '' : modele), lien: 'Page de la carte' } : recherche) };
    reste = '';
  } else if (s.family === 'link') {
    const depot = s.url.match(/^https:\/\/github\.com\/[^/]+\/[^/]+/)?.[0];
    trouvee = { texte: s.detail, ...(depot ? { site: depot, lien: 'Page du dépôt' } : recherche) };
    reste = '';
  } else {
    const f = fiches.filter(f => nom.startsWith(f.nom.toLowerCase())).sort((a, b) => b.nom.length - a.nom.length)[0];
    trouvee = { texte: f?.texte ?? s.detail, ...(f?.site ? { site: f.site, lien: 'Site officiel' } : recherche) };
    if (f) reste = s.name.slice(f.nom.length);
  }
  const ou = ` ${reste} ${s.family === 'boards' ? s.detail : ''} `.toLowerCase().replace(/[(),]/g, ' ').replace(/\s+/g, ' ');
  const precisions = [...new Set(mots.filter(m => ou.includes(` ${m.mot.toLowerCase()} `)).map(m => m.texte))];
  return { ...trouvee, precisions };
}

const commun = (modele, s) => modele.tags.some(t => s.devices?.includes(t));

/** Modèles acceptés par cette image, vide si la liste officielle ne le dit pas. */
export const modelesDe = (s, { modeles }) => modeles.filter(m => commun(m, s)).map(m => m.nom);

/** Vrai si l'image va sur ce modèle de Raspberry Pi. Sans modèle choisi, ou si les modèles ne sont pas encore relevés, tout passe. */
export function convient(s, nom, { modeles }) {
  const modele = modeles.find(m => m.nom === nom);
  if (s.family !== 'raspberry' || !s.devices || !modele) return true;
  return s.devices.length ? commun(modele, s) : !modele.strict;
}
