// Captures de l'interface, prises sur la démonstration (faux disques). Usage : node docs/source/captures.mjs
import { writeFile } from 'node:fs/promises';
import { ouvrirChrome, attendre } from './chrome.mjs';
await import('../../bureau/essais/demo.mjs');

const c = await ouvrirChrome();
const garder = async nom => { await attendre(350); await writeFile(new URL(`../captures/${nom}.png`, import.meta.url), await c.photo()); };
const clic = async texte => { await c.js(`[...document.querySelectorAll('dialog[open] button, button')].find(b => b.textContent.includes(${JSON.stringify(texte)})).click()`); await attendre(250); };
const jusqua = async (test, ms = 30000) => { for (const fin = Date.now() + ms; Date.now() < fin; await attendre(40)) if (await c.js(test)) return; throw new Error(`Jamais vu : ${test}`); };
const ouvrir = async (suite = '', theme = 'light') => { await c.cdp('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: theme }] }); await c.aller('http://127.0.0.1:4173/' + suite); };
try {
  await c.taille(900, 660);
  await ouvrir(); await garder('choisir');
  await c.js(`document.querySelector('.info').click()`); await garder('fiche'); await clic('Fermer');
  await clic('Ubuntu 26.04'); await clic('SanDisk Ultra'); await garder('disque');
  await clic('Télécharger et flasher'); await garder('confirmer');
  await clic('Effacer et flasher');
  await jusqua(`document.querySelector('#volet h1').textContent === 'Flash' && parseInt(document.querySelector('.pourcent')?.textContent) >= 60`); await garder('flasher');
  await jusqua(`document.querySelector('#volet h1').textContent === 'Flashé et vérifié'`); await garder('fini');
  await ouvrir(); await clic('Lien');
  await c.js(`{ const i = document.querySelector('.champ input'); i.value = 'home-assistant/operating-system'; i.dispatchEvent(new Event('input')); }`);
  await clic('Chercher'); await jusqua(`document.querySelector('.carte')`); await garder('lien');
  await ouvrir('?systeme=windows'); await clic('Windows'); await garder('windows');
} finally { await c.fermer(); }
process.exit();
