// Fabrique la bannière et la notice PDF. Usage : node docs/source/notice.mjs
import { writeFile } from 'node:fs/promises';
import { ouvrirChrome } from './chrome.mjs';
const ici = nom => new URL(nom, import.meta.url), c = await ouvrirChrome();
try {
  await c.taille(1280, 440);
  await c.aller(ici('banniere.html').href);
  await writeFile(ici('../banniere.png'), await c.photo());
  await c.taille(794, 1123, 1);
  await c.aller(ici('notice.html').href);
  const marges = await c.js('debordements');
  console.log('Place libre en bas de page (mm) :', marges.map(([p, m]) => `p${p} ${m}`).join(', '));
  const { data } = await c.cdp('Page.printToPDF', { printBackground: true, preferCSSPageSize: true, generateTaggedPDF: true, generateDocumentOutline: true });
  await writeFile(ici('../Notice-ForgeDisk.pdf'), Buffer.from(data, 'base64'));
  if (marges.some(([, m]) => m < 3)) { console.error('Une page déborde.'); process.exitCode = 1; }
} finally { await c.fermer(); }
