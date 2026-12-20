# Offline Vault: build guide

This is for you, the builder. The person using the finished drive only needs `README-FIRST.txt`. The full download workflow, including torrent and HTTPS steps onto the thumb drive, is in `README.md`.

The kit already has the launchers, home page, map viewer and helper scripts. You add the big downloads below, then run one prep script. Plan on an evening for the downloads. Copying to the drive is the slow part.

Sizes are approximate and change with each release. Check the download pages.

---

## 0. Format the drive

Format the drive as **exFAT** and name it `VAULT`. On a Mac, use Disk Utility → Erase → Format: ExFAT, Scheme: GUID Partition Map. exFAT works on Windows and Mac and holds files over 4 GB.

Then copy this whole kit (everything next to this file) to the root of the drive.

## 1. Programs → `bin/`

Download each from its official release page and check the SHA-256 the project publishes, where it publishes one.

| Program | Where | Put on drive as |
|---|---|---|
| **Caddy** (web server for home page, maps, guides) | github.com/caddyserver/caddy/releases: `windows_amd64.zip`, `mac_arm64.tar.gz`, `mac_amd64.tar.gz`, `linux_amd64.tar.gz`, `linux_arm64.tar.gz` | `bin/windows/caddy.exe`, `bin/mac-arm64/caddy`, `bin/mac-x86_64/caddy`, `bin/linux-x86_64/caddy`, `bin/linux-arm64/caddy` |
| **kiwix-serve** (encyclopedia server) | download.kiwix.org/release/kiwix-tools/: `kiwix-tools_win-i686.zip`, `kiwix-tools_macos-arm64.tar.gz`, `kiwix-tools_macos-x86_64.tar.gz`, `kiwix-tools_linux-x86_64.tar.gz`, `kiwix-tools_linux-aarch64.tar.gz` | Extract the zip contents into `bin/windows/` (keep any DLLs next to `kiwix-serve.exe`). Put `kiwix-serve` in each Mac and Linux folder. |
| **llamafile** (assistant engine) | github.com/mozilla-ai/llamafile/releases: the plain `llamafile-<version>` file, latest release | `bin/llamafile.exe`. The single file runs on Windows, Mac and Linux; the `.exe` name is required for Windows. |

If you don't know which Mac the finished drive will run on, include both Mac folders. The launcher picks the right one. The `linux-arm64` folder is only needed for ARM machines like a Raspberry Pi; most Linux laptops are x86_64.

## 2. Encyclopedia → `wiki/`

From **library.kiwix.org** (or download.kiwix.org/zim/), drop any `.zim` files into `wiki/`. The launcher serves every `.zim` it finds.

| Library | File name starts with | ~Size |
|---|---|---|
| Wikipedia, full with images | `wikipedia_en_all_maxi_` | ~110 GB |
| WikiMed (medical) | `mdwiki_en_all_maxi_` | ~2 GB |
| Wikivoyage | `wikivoyage_en_all_maxi_` | ~1 GB |
| Simple English Wikipedia | `wikipedia_en_simple_all_maxi_` | ~3 GB |
| iFixit repair guides | `ifixit_en_all_` | ~3 GB |
| Stack Exchange: DIY | `diy.stackexchange.com_en_all_` | ~2 GB |
| Stack Exchange: Gardening, Cooking, Outdoors, Sustainability, Ham radio, Electronics, Motor vehicles | `gardening.`, `cooking.`, `outdoors.`, `sustainability.`, `ham.`, `electronics.`, `mechanics.` | 0.2–5 GB each |
| Project Gutenberg (optional) | `gutenberg_en_all_` | ~70 GB |

Use the newest dated version of each. Kiwix publishes a checksum next to each file on download.kiwix.org.

## 3. Maps → `maps/`

Install the `pmtiles` command-line tool (github.com/protomaps/go-pmtiles/releases). Then pick the newest daily build from **maps.protomaps.com/builds** and extract two files straight from it. Nothing else has to be downloaded first.

```bash
BUILD=https://build.protomaps.com/YYYYMMDD.pmtiles   # newest date from the builds page

# Whole world: towns, villages and main roads (zoom 0–12). Roughly 30–40 GB.
pmtiles extract $BUILD maps/world.pmtiles --maxzoom=12

# Pacific Northwest at street level: WA, OR and the Idaho panhandle (zoom 0–15).
pmtiles extract $BUILD maps/pnw.pmtiles --bbox=-125.0,41.9,-116.0,49.1 --maxzoom=15
```

If you change the PNW box, change `PNW` at the top of `maps/index.html` to match.

**Map software → `maps/vendor/`** (the viewer needs these offline):

| File | Where |
|---|---|
| `maplibre-gl.js`, `maplibre-gl.css` | npm package `maplibre-gl`, from its `dist/` folder (unpkg.com/maplibre-gl@5/dist/) |
| `pmtiles.js` | npm package `pmtiles`, `dist/pmtiles.js` (unpkg.com/pmtiles@4/dist/pmtiles.js) |
| `basemaps.js` | npm package `@protomaps/basemaps`, `dist/basemaps.js` (unpkg.com/@protomaps/basemaps@5/dist/basemaps.js) |
| `fonts/` and `sprites/` folders | github.com/protomaps/basemaps-assets: download the repo ZIP and copy its `fonts/` and `sprites/` folders into `maps/vendor/` |

You should end up with `maps/vendor/fonts/Noto Sans Regular/0-255.pbf` and `maps/vendor/sprites/v4/light.json`, among others.

**Place search → `maps/places.tsv`.** From download.geonames.org/export/dump/, get `cities500.zip` (unzip it) and `admin1CodesASCII.txt`, then run:

```bash
python3 system/build-places.py cities500.txt admin1CodesASCII.txt /Volumes/VAULT/maps/places.tsv
```

## 4. Assistant models → `models/`

These are GGUF files from Hugging Face. Use the `Q4_K_M` version of each. Put **one** `.gguf` file in each folder:

| Folder | Used when the computer has | Suggested model | ~Size |
|---|---|---|---|
| `models/tiny/` | 4–7 GB RAM | Llama 3.2 1B Instruct | ~0.8 GB |
| `models/small/` | 8–15 GB RAM (most older ThinkPads) | Llama 3.2 3B Instruct | ~2.0 GB |
| `models/large/` | 16 GB+ RAM | Qwen3 4B Instruct 2507 | ~2.5 GB |

The launcher picks the biggest model that fits the computer and falls back to a smaller one if a folder is empty. With less than 4 GB of RAM, the assistant stays off.

Before you put a model on the drive, test it with your llamafile version on your own computer. llamafile needs a reasonably recent release to support newer models.

## 5. Guides → `guides/`

Any PDFs you put here show up on the Guides page. Subfolders are fine (for example, `guides/Medical/`). Suggested:

- **Survival:** FM 21-76 US Army Survival Manual. Nuclear War Survival Skills (Cresson Kearny).
- **Medical:** FM 4-25.11 First Aid. *Where There Is No Doctor* and *Where There Is No Dentist* (free PDFs from Hesperian).
- **Preparedness:** FEMA "Are You Ready?". Your county's emergency guides.
- **Food:** USDA Complete Guide to Home Canning.
- **On the water:** see section 5b.

## 5b. Boating → `guides/On the water/`

`VHF Mayday card.html` is already included. It's a printable distress-call card with blanks for the boat name and MMSI. Print one for the helm.

Everything below is free from US government sources, mostly public domain. Grab the current edition of each.

**Charts and navigation**
- **NOAA Custom Chart PDFs** for Puget Sound, the San Juans and the coast. Print scale is your choice.
- **NOAA Chart No. 1:** what every chart symbol means.
- **US Coast Pilot 7** (NOAA). Covers California, Oregon, Washington, Hawaii and the Pacific islands, with harbor-by-harbor notes on anchorages, hazards, bridges, currents and local rules.
- **USCG Light List, Volume 6** (Pacific coast). Every buoy, light and daybeacon, with its characteristics.
- **USCG Navigation Rules** handbook (COLREGS / Inland Rules).
- **Bowditch, *The American Practical Navigator* (NGA Pub. 9).** The classic navigation reference, including piloting, weather and celestial navigation.
- **NGA Pub. 102, *International Code of Signals*:** flags, sound and light signals.

**Tides, currents and weather**
- **NOAA tide predictions** for the year, for the stations you actually use.
- **NOAA tidal current predictions.** In Puget Sound these matter as much as tides: Deception Pass, Tacoma Narrows, Admiralty Inlet, Rich Passage.
- NOAA/NWS marine weather material: how to read marine forecasts, and the Beaufort scale.

**Safety and the boat**
- ***A Boater's Guide to the Federal Requirements for Recreational Boats*** (USCG): required gear, lights and sound signals.
- **Washington State boating handbook** (Washington State Parks boating program).
- ***The Ship's Medicine Chest and Medical Aid at Sea*** (US Public Health Service): first aid when help is hours away.
- **FM 5-125, *Rigging Techniques*** (US Army): knots, splices, lines and rigging.
- Owner's and service manuals for the engines and electronics on the boat. Most makers post them free online, and for a boat mechanic, these may be the most-used files on the drive.

**Wiki libraries worth adding** (`wiki/`): `outdoors.stackexchange.com`, `ham.stackexchange.com` (radio), `electronics.stackexchange.com` and `mechanics.stackexchange.com` (engine troubleshooting carries over).

Tide and current tables run by calendar year. Add them to your yearly refresh.

## 6. Prep and check

With the drive plugged into your Mac:

```bash
bash /Volumes/VAULT/system/prepare-drive-mac.sh /Volumes/VAULT
```

The script strips the quarantine flags that make macOS block downloaded programs, removes hidden `._` files, stops Spotlight from writing to the drive, and records a SHA-256 checksum for every file in `SHA256SUMS.txt`.

**Test on Windows, Mac and (if you can) Linux before you hand the drive to someone else.** A Linux live USB is an easy way to test Linux without installing anything. Run each launcher, open all four tiles, search a place on the map, and ask the assistant a question.

## Drive layout

```
VAULT/
  README-FIRST.txt        <- for the person using the drive
  START-Windows.bat
  START-Mac.command
  START-Linux.sh
  index.html              <- home page
  SHA256SUMS.txt          <- made by prepare script
  bin/
    llamafile.exe
    windows/              caddy.exe, kiwix-serve.exe (+ DLLs)
    mac-arm64/            caddy, kiwix-serve
    mac-x86_64/           caddy, kiwix-serve
    linux-x86_64/         caddy, kiwix-serve
    linux-arm64/          caddy, kiwix-serve   (optional)
  wiki/                   *.zim
  maps/
    index.html  world.pmtiles  pnw.pmtiles  places.tsv
    vendor/     maplibre-gl.js  maplibre-gl.css  pmtiles.js  basemaps.js  fonts/  sprites/
  models/  tiny/  small/  large/
  guides/                 *.pdf, On the water/
  system/                 launcher scripts, prep and verify scripts, state.js
```

## How it works

- `START-*` starts three local servers, all bound to `127.0.0.1`, so nothing is reachable from the network:
  - **8090:** Caddy. Serves the home page, maps and guides.
  - **8091:** kiwix-serve. Serves the encyclopedia.
  - **8092:** llamafile. The assistant and its chat page.
- The launcher writes `system/state.js` with the computer's RAM and the model it chose, so the home page can say why the assistant is on or off.
- Closing the launcher window stops everything. If the window gets closed with the X, the next start cleans up whatever was left running.
- On Linux, if the drive is mounted so programs can't run from it, the launcher runs temporary copies from `~/.cache` and deletes them on shutdown.

## Yearly refresh

Re-download the ZIMs and the maps build, swap the files, and replace the tide and current tables with the new year's. Then run the prep script again and test.
