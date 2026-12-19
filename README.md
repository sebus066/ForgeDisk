# ForgeDisk

Flashe une image système sur une clé USB ou une carte SD, puis relit tout pour vérifier.
App macOS native (Swift), sans télémétrie, pour un usage personnel. Elle ne contacte que les sites des systèmes
proposés, pour lire les catalogues, les icônes et les images.

## Construire

```bash
./scripts/construire.sh
```

L'app est dans `build/ForgeDisk.app`. Les outils en ligne de commande d'Apple suffisent, Xcode n'est pas nécessaire.

## Sources

- **PC** : Ubuntu, Linux Mint, Debian, Fedora et Arch Linux, lus sur leurs sites officiels, et une trentaine
  d'autres systèmes par le catalogue quotidien du projet Quickemu.
- **Windows** : l'app ouvre la page de Microsoft, qui ne publie pas d'adresse fixe, puis prépare la clé à partir de l'ISO.
- **Raspberry Pi** : le catalogue public de Raspberry Pi Imager.
- **Cartes** : Orange Pi, Banana Pi, Rock, Odroid, etc., par le catalogue d'Armbian.
- **Réseau** : OPNsense, OpenWrt, IPFire, VyOS, Proxmox, XCP-ng, TrueNAS, OpenMediaVault, Home Assistant, Ubuntu Server.
- **Outils** : Tails, Kali, SystemRescue, GParted, Clonezilla, Rescuezilla.
- **Lien ou dépôt** : lien direct `https://`, ou dépôt GitHub public (`auteur/projet`) dont les « releases » contiennent des images.
- **Fichier** du Mac.

Un téléchargement interrompu reprend où il en était. L'empreinte officielle est contrôlée avant d'effacer
le disque. Un lien sans empreinte publiée est signalé. Les images restent dans `~/Library/Caches/local.forgedisk`,
et l'app propose de les supprimer.

La liste se met à jour seule : au lancement, chaque heure, au retour dans l'app et au retour du réseau. La dernière
version connue est gardée dans `~/Library/Application Support/local.forgedisk` et s'affiche même sans Internet.
pfSense n'y est pas : je n'ai pas trouvé d'adresse de téléchargement publique qui réponde.

## Windows

Une ISO Windows copiée telle quelle ne démarre pas sur une clé. L'app crée donc une clé FAT32, y copie les fichiers et
les relit. Si `install.wim` dépasse 4 Go, elle le découpe avec `wimlib` (`brew install wimlib`). La clé démarre sur les
PC en UEFI, pas sur les vieux BIOS.

## Formats

Images brutes (`.img`, `.iso`…), `.gz`, `.bz2`, `.xz` et `.zip`. Les `.zst` demandent `brew install zstd`.
Les `.dmg` d'Apple ne sont pas pris en charge.

## Protections

- Le disque de démarrage et les disques internes fixes ne sont jamais proposés.
- Le disque est contrôlé à nouveau juste avant l'écriture, au cas où il aurait changé.
- L'app ne tourne jamais en administrateur : `authopen`, l'outil de macOS, ouvre le seul disque choisi.
- Le début du disque est écrit en dernier : un flash interrompu ne laisse pas un disque qui semble valide.
- Après l'écriture, tout est relu et comparé (SHA-256).

## Code

- `Sources/ForgeDiskCore` : moteur (disques, lecture des images, flash, vérification)
- `Sources/ForgeDisk` : interface SwiftUI
- `Sources/forgedisk-cli` : moteur en ligne de commande, pour les essais
- `scripts/tester.sh` : essais sur des disques virtuels
- `scripts/tester-telechargement.sh` : essais du téléchargement, du catalogue et des clés Windows

Logos : Simple Icons (CC0). Les marques appartiennent à leurs propriétaires.
