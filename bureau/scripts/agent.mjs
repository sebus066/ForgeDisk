// Compile l'agent (le programme qui écrit sur les disques) et le range là où Tauri l'attend.
import { execFileSync } from 'node:child_process';
import { copyFileSync, mkdirSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const racine = fileURLToPath(new URL('..', import.meta.url));
const cible = execFileSync('rustc', ['-vV']).toString().match(/host: (\S+)/)[1];
const ext = process.platform === 'win32' ? '.exe' : '';
execFileSync('cargo', ['build', '--release', '--locked', '-p', 'forgedisk-moteur'], { cwd: racine, stdio: 'inherit' });
mkdirSync(`${racine}/src-tauri/binaries`, { recursive: true });
copyFileSync(`${racine}/target/release/forgedisk-agent${ext}`, `${racine}/src-tauri/binaries/forgedisk-agent-${cible}${ext}`);
