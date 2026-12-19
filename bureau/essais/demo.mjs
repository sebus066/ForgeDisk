// Montre l'interface dans un navigateur, avec de faux disques : rien n'est téléchargé ni effacé.
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';

const www = fileURLToPath(new URL('../www/', import.meta.url)), ici = fileURLToPath(new URL('./', import.meta.url));
const ressources = fileURLToPath(new URL('../../Resources/', import.meta.url));
const types = { html: 'text/html', css: 'text/css', js: 'text/javascript', png: 'image/png', json: 'application/json' };
createServer(async (req, res) => {
  const nom = new URL(req.url, 'http://x').pathname.slice(1) || 'index.html';
  if (!/^[\w-]+\.(html|css|js|png|json)$/.test(nom)) return res.writeHead(404).end();
  try {
    let corps = await readFile((nom === 'demo.js' ? ici : nom === 'fiches.json' ? ressources : www) + nom);
    if (nom === 'index.html') corps = corps.toString().replace('<script ', '<script src="demo.js"></script>\n  <script ');
    res.writeHead(200, { 'Content-Type': `${types[nom.split('.').pop()]}; charset=utf-8`, 'Cache-Control': 'no-store' }).end(corps);
  } catch { res.writeHead(404).end(); }
}).listen(4173, '127.0.0.1');
