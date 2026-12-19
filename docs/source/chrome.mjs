// Pilote un Chrome sans fenêtre, avec un profil jetable.
import { spawn } from 'node:child_process';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

export const attendre = ms => new Promise(r => setTimeout(r, ms));
const CHROME = process.env.CHROME ?? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';

export async function ouvrirChrome() {
  const profil = await mkdtemp(join(tmpdir(), 'forgedisk-chrome-'));
  const chrome = spawn(CHROME, ['--headless=new', '--remote-debugging-port=0', `--user-data-dir=${profil}`, '--no-first-run', '--hide-scrollbars', '--allow-file-access-from-files', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
  const port = await new Promise((ok, non) => {
    let t = '';
    chrome.stderr.on('data', d => { t += d; const m = t.match(/127\.0\.0\.1:(\d+)/); if (m) ok(m[1]); });
    chrome.on('exit', () => non(new Error('Chrome ne démarre pas')));
  });
  const [cible] = (await (await fetch(`http://127.0.0.1:${port}/json/list`)).json()).filter(c => c.type === 'page');
  const ws = new WebSocket(cible.webSocketDebuggerUrl), attente = new Map();
  await new Promise(r => { ws.onopen = r; });
  let n = 0;
  ws.onmessage = e => { const m = JSON.parse(e.data), a = attente.get(m.id); if (a) { attente.delete(m.id); m.error ? a[1](new Error(m.error.message)) : a[0](m.result); } };
  const cdp = (method, params = {}) => new Promise((ok, non) => { attente.set(++n, [ok, non]); ws.send(JSON.stringify({ id: n, method, params })); });
  const js = async expression => {
    const r = await cdp('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
    if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text);
    return r.result.value;
  };
  const aller = async url => { await cdp('Page.navigate', { url }); await attendre(500); await js('document.fonts.ready.then(() => Promise.all([...document.images].map(i => i.decode().catch(() => {})))).then(() => 1)'); };
  const taille = (width, height, deviceScaleFactor = 2) => cdp('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor, mobile: false });
  const photo = async () => Buffer.from((await cdp('Page.captureScreenshot', { format: 'png' })).data, 'base64');
  const fermer = async () => { ws.close(); const fini = new Promise(r => chrome.once('exit', r)); chrome.kill(); await fini; await rm(profil, { recursive: true, force: true, maxRetries: 5 }); };
  return { cdp, js, aller, taille, photo, fermer };
}
