# Burin

Grave une image système sur une clé USB ou une carte SD, puis relit tout pour vérifier.
App macOS native (Swift), sans télémétrie, pour un usage personnel.

## Construire

```bash
./scripts/construire.sh
```

L'app est dans `build/Burin.app`. Les outils en ligne de commande d'Apple suffisent, Xcode n'est pas nécessaire.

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
