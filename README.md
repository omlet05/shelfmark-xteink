# shelfmark-xteink

Une InkApp pour la liseuse **Xteink X4 Pro** (firmware d'origine, XTOS Licorice) qui se connecte
directement à un serveur [Shelfmark](https://github.com/calibrain/shelfmark) : chercher un livre,
choisir une source, lancer le téléchargement, puis récupérer le fichier sur la liseuse.

<img src="icon-preview.png" width="96" alt="Icône de l'app">

Projet non officiel, sans lien avec Xteink ni avec Shelfmark.

## Ce que fait l'app

- **Recherche** par titre ou auteur (catalogue du serveur), résultats paginés.
- **Sources** d'un livre, une source à la fois (celle par défaut du serveur, bouton pour passer
  à la suivante), EPUB en premier.
- **Téléchargement** : mise en file sur Shelfmark, avec suivi de la file.
- **Livres téléchargés** : récupération du fichier sur la liseuse, rangé dans `Pushed Books/`
  (à défaut `Public/`, sinon le dossier de l'app).
- **Langue** des livres recherchés : français, anglais ou réglage du serveur.

L'interface est en français.

## Installation

1. Télécharger `shelfmark.xtapp` depuis la [dernière release](../../releases/latest).
2. Le copier à la racine de la carte SD (liseuse en mode USB).
3. Sur la liseuse : Tous les fichiers (filtre « Tous ») → toucher le fichier → confirmer.
4. Si « Ink App » n'apparaît pas dans le tiroir (≡) : Réglages → À propos → toucher « Modèle »
   dix fois de suite.
5. Ouvrir Ink App → Shelfmark, puis saisir dans Réglages l'adresse du serveur, l'identifiant et
   le mot de passe.

Plutôt que de tout saisir au clavier, on peut déposer un fichier `config.txt` dans
`XTApps/shelfmark/files/` sur la carte SD :

```
url=https://shelfmark.exemple.org
user=mon-identifiant
pass=mon-mot-de-passe
lang=fr
```

## Limites connues

- Il faut un firmware exposant l'**API InkApp 2.31** ou plus (testé avec 2.41).
- Le serveur doit utiliser l'**authentification intégrée** de Shelfmark (identifiant et mot de
  passe) et le mode de recherche « universel ».
- **8 Mo maximum** par livre récupéré sur la liseuse ; au-delà, passer par un catalogue OPDS.
- Le mot de passe est stocké **en clair** sur la carte SD (`config.txt`).
- Une recherche de sources est abandonnée au bout de 60 secondes.

## Construire le paquet

```bash
pip install cryptography
python build.py
```

Le paquet arrive dans `dist/shelfmark.xtapp`. La version est à changer à deux endroits :
`app/manifest.json` et `VERSION` en tête de `app/index.lua` (le build vérifie qu'elles
concordent).

Chaque modification poussée sur `main` est construite par GitHub Actions et publiée dans une
release : tag `v<version>`, ou `v<version>-b<numéro>` si la version n'a pas changé.

### Tests

```bash
pip install lupa
python tests/test_app.py
```

Ils chargent l'app dans un interpréteur Lua avec un faux serveur Shelfmark.

## Crédits

L'outil de build et la connaissance de l'API viennent de projets communautaires sous licence MIT :

- `xtpack.py` et `tools/lualint55.py` : [touch-licorice-apps](https://github.com/omer-faruq-xteink/touch-licorice-apps)
  d'Omer Faruk Inel (`tools/LICENSE-touch-licorice-apps`).
- `tools/vendor/` : [x4pro-emu](https://github.com/kycube/x4pro-emu) de KFloyd.com
  (`tools/vendor/LICENSE-x4pro-emu`).
