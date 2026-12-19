<p align="center">
  <img src="docs/banniere.png" alt="ForgeDisk : flashe un système sur une clé USB ou une carte SD, puis relit tout pour vérifier">
</p>

<p align="center">
  <a href="https://github.com/sebus066/ForgeDisk/releases/latest"><b>Télécharger</b></a>
  &nbsp;·&nbsp; <a href="docs/Notice-ForgeDisk.pdf"><b>Notice PDF</b></a>
  &nbsp;·&nbsp; <a href="#protections">Protections</a>
  &nbsp;·&nbsp; <a href="#développement">Développement</a>
</p>

ForgeDisk choisit, télécharge, flashe et vérifie en une seule fenêtre. Plus de mille systèmes sont proposés, et la liste se
met à jour seule. Pas de télémétrie : l'app ne contacte que les sites des systèmes proposés.

<table>
  <tr>
    <td width="33%"><img src="docs/captures/choisir.png" alt="La liste des systèmes"></td>
    <td width="33%"><img src="docs/captures/disque.png" alt="Le choix du disque"></td>
    <td width="33%"><img src="docs/captures/fini.png" alt="Le disque flashé et vérifié"></td>
  </tr>
  <tr>
    <td><b>1. Choisir l'image</b><br>Dans la liste, par un lien ou depuis un fichier</td>
    <td><b>2. Choisir le disque</b><br>Les disques internes fixes ne sont jamais proposés</td>
    <td><b>3. Flasher</b><br>Tout est relu et comparé à la fin</td>
  </tr>
</table>

> [!WARNING]
> Flasher efface tout le contenu du disque choisi.

## Télécharger

Tous les fichiers sont sur la page [Releases](https://github.com/sebus066/ForgeDisk/releases/latest).

| Système | Intel et AMD | ARM |
|---|---|---|
| **Mac**, macOS 14 ou plus | | `ForgeDisk_1.4.0_mac_arm64.zip` |
| **Windows** 10 et 11 | `ForgeDisk_1.4.0_x64-setup.exe` | |
| **Ubuntu, Debian, Mint** | `ForgeDisk_1.4.0_amd64.deb` | `ForgeDisk_1.4.0_arm64.deb` |
| **Fedora** | `ForgeDisk-1.4.0-1.x86_64.rpm` | `ForgeDisk-1.4.0-1.aarch64.rpm` |
| **Autres Linux** | `ForgeDisk_1.4.0_amd64.AppImage` | `ForgeDisk_1.4.0_aarch64.AppImage` |

L'app n'est signée ni par Apple ni par Microsoft : un avertissement peut s'afficher à la première ouverture.
La [notice](docs/Notice-ForgeDisk.pdf) explique quoi faire, système par système.

## Sources

- **PC** : Ubuntu, Linux Mint, Debian, Fedora et Arch Linux, lus sur leurs sites officiels, et une trentaine
  d'autres systèmes par le catalogue quotidien du projet Quickemu.
- **Windows** : l'app ouvre la page de Microsoft, qui ne publie pas d'adresse fixe, puis prépare la clé à partir de l'ISO.
- **Raspberry Pi** : le catalogue public de Raspberry Pi Imager, avec un filtre par modèle, du Pi 1 au Pi 5.
- **Orange Pi & co** : Orange Pi, Banana Pi, Rock, Odroid, etc., par le catalogue d'Armbian.
- **Réseau** : OPNsense, OpenWrt, IPFire, VyOS, Proxmox, XCP-ng, TrueNAS, OpenMediaVault, Home Assistant, Ubuntu Server.
- **Outils** : Tails, Kali, SystemRescue, GParted, Clonezilla, Rescuezilla.
- **Lien ou dépôt** : lien direct `https://`, ou dépôt GitHub public (`auteur/projet`) dont les « releases » contiennent des images.
- **Fichier** de l'ordinateur.

Un téléchargement interrompu reprend où il en était. L'empreinte officielle est contrôlée avant d'effacer
le disque. Un lien sans empreinte publiée est signalé. Les images sont gardées, et l'app propose de les supprimer.

Chaque système a sa fiche : le « i » à droite de la ligne dit ce que c'est et ouvre son site officiel. Les textes sont dans
[Resources/fiches.json](Resources/fiches.json), communs au Mac, à Windows et à Linux.

La liste se met à jour seule : au lancement, chaque heure, au retour dans l'app et au retour du réseau. La dernière
version connue est gardée dans `~/Library/Application Support/local.forgedisk` et s'affiche même sans Internet.
Les images Raspberry Pi dont le lien ne marche plus sont écartées. La [notice](docs/Notice-ForgeDisk.pdf) donne la liste complète, datée.
pfSense n'y est pas : je n'ai pas trouvé d'adresse de téléchargement publique qui réponde.

## Clé d'installation Windows

Une ISO Windows copiée telle quelle ne démarre pas sur une clé. L'app crée donc une clé FAT32, y copie les fichiers et
les relit. Si `install.wim` dépasse 4 Go, elle le découpe. Windows a l'outil nécessaire ;
Mac et Linux demandent `wimlib`. La clé démarre sur les
PC en UEFI, pas sur les vieux BIOS.

## Formats

Images brutes (`.img`, `.iso`…), `.gz`, `.bz2`, `.xz` et `.zip`. Les `.zst` marchent aussi ; sur Mac, ils demandent `brew install zstd`.
Les `.dmg` d'Apple ne sont pas pris en charge.

## Protections

- Le disque de démarrage et les disques internes fixes ne sont jamais proposés.
- Le disque est contrôlé à nouveau juste avant l'écriture, au cas où il aurait changé.
- Sur Mac et Linux, la fenêtre ne tourne jamais en administrateur. Sur Mac, `authopen`, l'outil de macOS, ouvre le seul
  disque choisi ; sur Linux, c'est un petit programme à part.
- Le début du disque est écrit en dernier : un flash interrompu ne laisse pas un disque qui semble valide.
- Après l'écriture, tout est relu et comparé (SHA-256).

## Développement

- **Mac** : app native en Swift, à la racine du dépôt.
- **Windows et Linux** : app en Rust (Tauri), dans le dossier `bureau`. Mêmes écrans, mêmes sources, mêmes protections.

### Version Mac

Les outils en ligne de commande d'Apple suffisent, Xcode n'est pas nécessaire. L'app arrive dans `build/ForgeDisk.app`.

```bash
./scripts/construire.sh
```

- `Sources/ForgeDiskCore` : moteur (disques, lecture des images, flash, vérification)
- `Sources/ForgeDisk` : interface SwiftUI
- `Sources/forgedisk-cli` : moteur en ligne de commande, pour les essais
- `scripts/tester.sh` : essais sur des disques virtuels
- `scripts/tester-telechargement.sh` : essais du téléchargement, du catalogue et des clés Windows

### Versions Windows et Linux

Les installateurs sont construits par GitHub (`.github/workflows/bureau.yml`) à chaque modification du dossier `bureau`,
après les essais d'écriture sur disques virtuels. Ceux des versions publiées sont dans Releases.

| | Windows | Linux |
|---|---|---|
| Fichier | `.exe` (Windows 10 et 11) | `.deb`, `.rpm` ou `.AppImage`, pour x64 et ARM64 |
| Autorisation | administrateur à l'ouverture de l'app | mot de passe au moment de flasher (`pkexec`) |
| Formats | tous, `.zst` compris, sans outil à installer | pareil |
| `install.wim` de plus de 4 Go | découpé par Windows | découpé par `wimlib` (paquet `wimtools` ou `wimlib-utils`) |
| Données | `%LOCALAPPDATA%\ForgeDisk` | `~/.cache/ForgeDisk` |

- L'installateur Windows n'est pas signé : SmartScreen affiche un avertissement, à passer par
  « Informations complémentaires », puis « Exécuter quand même ».
- Sous Windows, une app administrateur ne reçoit pas les fichiers déposés depuis l'Explorateur : il faut passer par le bouton.
- La fenêtre n'écrit jamais elle-même : un petit programme à part, `forgedisk-agent`, reçoit l'image et le disque choisis.
  Si la fenêtre disparaît, il s'arrête.

```bash
cd bureau
npm install
npm run build
```

- `bureau/moteur` : moteur et agent ; `bureau/src-tauri` : fenêtre et installateurs ; `bureau/www` : interface
- `npm run demo` : montre l'interface dans un navigateur (`http://localhost:4173`), avec de faux disques
- `bureau/essais/linux.sh` et `windows.ps1` : essais d'écriture, faits pour les machines de GitHub

### Bannière, captures et notice

Elles se fabriquent avec Node et Google Chrome. La fabrication s'arrête si une page de la notice déborde.

```bash
node docs/source/systemes.mjs
node docs/source/captures.mjs
node docs/source/notice.mjs
```

## Logos

Simple Icons (CC0). Les marques appartiennent à leurs propriétaires.
