# Burin

Grave une image système sur une clé USB ou une carte SD, puis relit tout pour vérifier.
App macOS native (Swift), sans télémétrie, pour un usage personnel. Elle ne contacte que les sites des systèmes
proposés, pour lire les catalogues, les icônes et les images.

## Construire

```bash
./scripts/construire.sh
```

L'app est dans `build/Burin.app`. Les outils en ligne de commande d'Apple suffisent, Xcode n'est pas nécessaire.

## Sources

- **PC** : dernières versions d'Ubuntu, Linux Mint, Debian, Fedora et Arch Linux, lues sur leurs sites officiels.
- **Raspberry Pi** : le catalogue public de Raspberry Pi Imager.
- **Lien ou dépôt** : lien direct `https://`, ou dépôt GitHub public (`auteur/projet`) dont les « releases » contiennent des images.
- **Fichier** du Mac.

Un téléchargement interrompu reprend où il en était. L'empreinte SHA-256 officielle est contrôlée avant d'effacer
le disque. Un lien sans empreinte publiée est signalé. Les images restent dans `~/Library/Caches/local.burin`,
et l'app propose de les supprimer.

## Formats

Images brutes (`.img`, `.iso`…), `.gz`, `.bz2`, `.xz` et `.zip`. Les `.zst` demandent `brew install zstd`.
Les `.dmg` d'Apple ne sont pas pris en charge.

## Protections

- Le disque de démarrage et les disques internes fixes ne sont jamais proposés.
- Le disque est contrôlé à nouveau juste avant l'écriture, au cas où il aurait changé.
- L'app ne tourne jamais en administrateur : `authopen`, l'outil de macOS, ouvre le seul disque choisi.
- Le début du disque est écrit en dernier : une gravure interrompue ne laisse pas un disque qui semble valide.
- Après l'écriture, tout est relu et comparé (SHA-256).

## Code

- `Sources/BurinCore` : moteur (disques, lecture des images, gravure, vérification)
- `Sources/Burin` : interface SwiftUI
- `Sources/burin-cli` : moteur en ligne de commande, pour les essais
- `scripts/tester.sh` : essais sur des disques virtuels
- `scripts/tester-telechargement.sh` : essais du téléchargement avec un serveur local

Logos : Simple Icons (CC0). Les marques appartiennent à leurs propriétaires.
