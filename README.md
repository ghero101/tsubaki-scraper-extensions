# tsubaki-scraper-extensions

Scraper (source) extensions for [Tsubaki](https://github.com/ghero101/Tsubaki) — the
scanlation/manga source connectors (MangaDex, Asura Scans, Webtoon, Comick, …).

This is one of three type-split extension repositories:

- [tsubaki-metadata-extensions](https://github.com/ghero101/tsubaki-metadata-extensions) — metadata providers
- **tsubaki-scraper-extensions** — source/scanlation scrapers (this repo)
- [tsubaki-art-extensions](https://github.com/ghero101/tsubaki-art-extensions) — artwork / image-board sources

## Layout

```
sources/<addon>/     # addon source (manifest.json, plugin.rhai/.lua, icon.png)
dist/<addon>/        # built .zip packages consumed by the marketplace
templates/           # scaffolding for new addons of this type
docs/                # links to the API + manifest docs in the main repo
index.json           # marketplace index for this repo
```

## Marketplace index

The app consumes `index.json` at the repo root (raw GitHub URL). Each entry's
`icon_url` / `manifest_url` / `download_url` point back into this repo.

## Adding / updating an addon

1. Edit files under `sources/<addon>/` and bump the `version` in `manifest.json`.
2. Run `tsubaki-ext build`: it validates every source, zips new versions into
   `dist/<addon>/` and updates `index.json`. (CI runs the same on push.)
3. Commit and push; update via the app UI to test.

## Scanlator site templates

Many scanlation groups run one of a few site platforms. `templates/` holds one
Rhai scraper per platform, and `tsubaki-ext new` stamps out a source from
one (plugin, manifest; add an `icon.png`, then run `tsubaki-ext build`):

| Template | Platform | Sources built from it |
|---|---|---|
| `scraper-mangathemesia` | Themesia "MangaReader" WordPress theme | Thunder Scans, Kingofshojo, Lagoon Scans, Madara Scans, Rokari Comics, Rackus Reads |
| `scraper-madara` | Madara WordPress theme (WP-Manga) | MangaRead, ManhuaPlus, ManhwaTop, Mangasushi, Toonily |
| `scraper-iken` | Next.js CMS with a JSON API on `api.<domain>/api` | Vortex Scans, Nyx Scans (HiveToons runs it too; Ken Scans and Magus Manga have moved off it) |
| `scraper-nextcms` | Next.js platform with `/series/comic/{slug}` and `/api/search` | Drake Scans, Elf Toon, Valir Scans |

```bash
tsubaki-ext new mangathemesia lagoonscans "Lagoon Scans" https://lagoonscans.com manga 1.0.0
tsubaki-ext new iken vortexscans "Vortex Scans" https://vortexscans.org https://api.vortexscans.org/api 1.0.0
tsubaki-ext new nextcms drakescans "Drake Scans" https://drakecomic.net - 1.0.0
```

Coin-locked early-access chapters are skipped by all of them: they can't be
read for free, and they appear once the group unlocks them.

A templated source keeps its per-site settings between the `SITE CONFIG`
marker lines at the top of its `plugin.rhai`; everything else is the
template's. Fix a platform bug in `templates/scraper-*/plugin.rhai`, then run
`tsubaki-ext restamp` to rebuild every source built from it (and bump their
versions). `tsubaki-ext validate` warns about a source that has drifted from
its template, and `restamp --check` fails on it.
