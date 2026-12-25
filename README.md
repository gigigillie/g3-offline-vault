# G^3 Offline Vault

A 100% browser-based offline kit that runs from a USB thumb drive. Plug the drive in, start the launcher, and open `http://127.0.0.1:8090`. No internet, no accounts, and nothing is installed on the computer.

The vault has four sections:

- **Encyclopedia** — Wikipedia, WikiMed, Wikivoyage, Project Gutenberg, Stack Exchange, and other Kiwix libraries
- **Maps** — global street maps, NOAA nautical charts, and OpenSeaMap seamarks
- **Guides** — survival, medical, food, radio, and marine PDFs, plus interactive HTML reference cards and calculators
- **Sally** — a local AI assistant that answers in plain English and stays on the computer

The site has Dark Mode and Light Mode, plus Dad Mode for large high-contrast text. Maps also have a Marine Red Night Mode for use at the helm.

This repository contains the vault software: pages, launchers, map libraries, and helper scripts. The large datasets (Wikipedia files, maps, models, PDFs, and runtime programs) are downloaded separately onto the thumb drive.

People using a finished drive only need [`README-FIRST.txt`](README-FIRST.txt). This page is the build guide.

---

## Hardware and formatting

Use a **fast 512 GB USB 3.2 thumb drive** with about **400 MB/s sustained write**. Slow bargain sticks make the multi-hundred-gigabyte downloads painful.

Format the drive as **exFAT** and name it **`VAULT`**.

- exFAT works on macOS, Windows, and Linux
- exFAT holds files larger than 4 GB (Wikipedia, maps, and Gutenberg all need this)
- FAT32 cannot store those files
- NTFS is awkward on Macs; APFS/HFS+ is awkward on Windows

**macOS:** Disk Utility → select the drive → Erase → Name: `VAULT`, Format: ExFAT, Scheme: GUID Partition Map.

**Windows:** File Explorer → right-click the drive → Format → File system: exFAT, Volume label: `VAULT`.

**Linux:** use Disks, GParted, or:

```bash
# Replace /dev/sdX with the thumb drive. This erases the drive.
sudo mkfs.exfat -n VAULT /dev/sdX
```

A full build is about **273 GB** when you use Wikipedia without pictures and a compact set of extras. Current Project Gutenberg English is much larger than older editions (about 206 GB for `gutenberg_en_all_`), so check sizes on the download pages before you start. A 512 GB drive still has room for the global street map plus the encyclopedia libraries if you plan the mix.

You can scale the same kit down:

| Drive | What to keep | What to skip or shrink |
|---|---|---|
| **512 GB** | Global zoom-15 street map, Wikipedia, WikiMed, Wikivoyage, Stack Exchange, models, charts, guides | Optional: full Gutenberg, iFixit, global address search |
| **256 GB** | Wikipedia without pictures, WikiMed, a **regional** street map, models, guides | Full Gutenberg; worldwide zoom-15 map |
| **128 GB** | Wikipedia mini or nopic if it fits, WikiMed, a small regional map, tiny/small models, guides | Gutenberg, global map, address search, most Stack Exchange libraries |

After formatting, copy **everything in this repository** to the root of the drive. On macOS the drive appears as `/Volumes/VAULT`. On Windows it is a letter such as `X:\`. On Linux it is often `/media/$USER/VAULT` or `/run/media/$USER/VAULT`.

The rest of this guide assumes you download **straight onto the thumb drive**. That skips a slow multi-hour copy from the internal disk later.

---

## Recommended download workflow

Work in this order:

1. Format the drive and copy this kit onto it
2. Point download tools at the matching folder on `VAULT`
3. Fetch encyclopedia `.zim` files with BitTorrent
4. Fetch maps, models, programs, and PDFs with resumable HTTPS
5. Build the optional search indexes
6. Start the vault and test all four tiles

Leave the drive plugged in until every download finishes. If a transfer stops, resume it. Do not start over unless the file is corrupt.

### Why torrents for `.zim` files

Kiwix publishes official `.torrent` files for its libraries. Use **[Transmission](https://transmissionbt.com/)**, a free, open-source, lightweight BitTorrent client for Mac, Windows, and Linux.

Torrents are the best method for these files because:

- Many peers upload pieces at the same time, so large libraries finish faster than a single HTTPS stream
- Each chunk is checked automatically, so a damaged piece is downloaded again
- You can pause overnight and resume later without losing progress

In Transmission, set the download folder to the encyclopedia directory on the thumb drive **before** you add any torrents:

- **macOS:** `/Volumes/VAULT/wiki/`
- **Windows:** `X:\wiki\` (use the letter Windows assigned)
- **Linux:** `/media/$USER/VAULT/wiki/`

Then open [library.kiwix.org](https://library.kiwix.org) or browse [download.kiwix.org/zim/](https://download.kiwix.org/zim/). For each library, download the official `.torrent` (or append `.torrent` to the `.zim` URL) and open it in Transmission. Always take the newest dated file.

### Resumable HTTPS for everything else

Maps, models, programs, GeoNames dumps, and PDFs are ordinary HTTPS downloads. Use a tool that can resume:

```bash
# macOS / Linux — resume with curl
curl -L -C - -o /Volumes/VAULT/maps/world.pmtiles \
  "https://build.protomaps.com/YYYYMMDD.pmtiles"

# Faster multi-connection download with aria2
aria2c -c -x 8 -s 8 -d /Volumes/VAULT/maps -o world.pmtiles \
  "https://build.protomaps.com/YYYYMMDD.pmtiles"
```

On Windows PowerShell:

```powershell
curl.exe -L -C - -o X:\maps\world.pmtiles https://build.protomaps.com/YYYYMMDD.pmtiles
```

`-C -` / `-c` means “continue if the file is already partly there.” If the network drops, run the same command again.

---

## Encyclopedia → `wiki/`

Drop every `.zim` file into `wiki/`. The launcher serves every `.zim` it finds. File names include a date; pick the newest.

| Library | File name starts with | Approx. size | Notes |
|---|---|---|---|
| Wikipedia, no pictures | `wikipedia_en_all_nopic_` | ~49 GB | Best fit for a 512 GB drive that also holds the global map |
| Wikipedia, with pictures | `wikipedia_en_all_maxi_` | ~119 GB | Richer articles; skip Gutenberg or use a regional map if space is tight |
| Wikipedia, mini | `wikipedia_en_all_mini_` | ~13 GB | Useful on 128 GB / 256 GB drives |
| WikiMed (medical) | `mdwiki_en_all_maxi_` | ~2 GB | Curated medical articles |
| Wikivoyage | `wikivoyage_en_all_maxi_` | ~1 GB | Offline travel and place notes |
| Project Gutenberg | `gutenberg_en_all_` | ~70–206 GB | Optional. Current English all-in-one is about 206 GB. Subject splits such as `gutenberg_en_lcc-pz_` (fiction) are smaller |
| Stack Exchange: DIY | `diy.stackexchange.com_en_all_` | ~2 GB | |
| Stack Exchange: Electronics | `electronics.stackexchange.com_en_all_` | ~4 GB | |
| Stack Exchange: Gardening | `gardening.stackexchange.com_en_all_` | ~0.9 GB | |
| Stack Exchange: Cooking | `cooking.stackexchange.com_en_all_` | ~0.2 GB | |
| Stack Exchange: Engineering | `engineering.stackexchange.com_en_all_` | ~0.5 GB | |
| Stack Exchange: Ham radio | `ham.stackexchange.com_en_all_` | ~0.1 GB | |
| Stack Exchange: Mechanics | `mechanics.stackexchange.com_en_all_` | ~0.3 GB | |
| Stack Exchange: Outdoors | `outdoors.stackexchange.com_en_all_` | ~0.1 GB | |
| Stack Exchange: Sustainability | `sustainability.stackexchange.com_en_all_` | ~26 MB | |
| Stack Exchange: Woodworking | `woodworking.stackexchange.com_en_all_` | ~0.1 GB | |
| iFixit repair guides | `ifixit_en_all_` | ~4 GB | Optional, personal use. Check the license on the Kiwix library page |

Browse folders:

- Wikipedia: [download.kiwix.org/zim/wikipedia/](https://download.kiwix.org/zim/wikipedia/)
- WikiMed: [download.kiwix.org/zim/other/](https://download.kiwix.org/zim/other/)
- Wikivoyage: [download.kiwix.org/zim/wikivoyage/](https://download.kiwix.org/zim/wikivoyage/)
- Gutenberg: [download.kiwix.org/zim/gutenberg/](https://download.kiwix.org/zim/gutenberg/)
- Stack Exchange: [download.kiwix.org/zim/stack_exchange/](https://download.kiwix.org/zim/stack_exchange/)
- iFixit: [download.kiwix.org/zim/ifixit/](https://download.kiwix.org/zim/ifixit/)

Kiwix publishes a checksum next to each file. After a torrent finishes, Transmission has already verified the pieces.

---

## Maps → `maps/`

The map viewer and its offline libraries (`maps/vendor/`) are already in this repository. You add the large map archives and search indexes.

Install the `pmtiles` command-line tool from [github.com/protomaps/go-pmtiles/releases](https://github.com/protomaps/go-pmtiles/releases). You need it to inspect builds, extract a region, and convert nautical MBTiles.

### Global zoom-15 street map → `maps/world.pmtiles` (~131 GB)

1. Open [maps.protomaps.com/builds](https://maps.protomaps.com/builds).
2. Copy the newest daily file name, for example `20261220.pmtiles` (~130.83 GiB).
3. Download it straight onto the drive as `maps/world.pmtiles`:

```bash
# macOS
curl -L -C - -o /Volumes/VAULT/maps/world.pmtiles \
  "https://build.protomaps.com/20261220.pmtiles"

# Windows
curl.exe -L -C - -o X:\maps\world.pmtiles https://build.protomaps.com/20261220.pmtiles
```

Replace the date with the newest build on that page. Daily builds stay available for about a week. Verify with the BLAKE3 hash on the builds page if you have `b3sum`.

**Smaller regional map** (for 128 GB / 256 GB drives, or as extra street detail):

```bash
BUILD=https://build.protomaps.com/20261220.pmtiles

# Whole world at town/road level only (zoom 0–12). Much smaller than the full zoom-15 file.
pmtiles extract "$BUILD" /Volumes/VAULT/maps/world.pmtiles --maxzoom=12

# Example: Pacific Northwest at street level (zoom 0–15)
pmtiles extract "$BUILD" /Volumes/VAULT/maps/pnw.pmtiles \
  --bbox=-125.0,41.9,-116.0,49.1 --maxzoom=15
```

Find a bounding box at [bboxfinder.com](http://bboxfinder.com/). If you add `maps/pnw.pmtiles`, keep the `PNW` box at the top of `maps/index.html` in sync with the extract.

The viewer looks for `maps/world.pmtiles` and/or `maps/pnw.pmtiles`. Street maps still work if you only have one of them.

### Nautical charts and seamarks

The chart view expects **raster** PMTiles:

- `maps/nautical.pmtiles` — NOAA charts
- `maps/seamarks.pmtiles` — OpenSeaMap buoys, lights, beacons, and anchorages

These charts are a snapshot. They are **not for navigation**.

**NOAA ENC source files** (optional, for the chart-files folder):

1. Download [All_ENCs.zip](https://charts.noaa.gov/ENCs/All_ENCs.zip) from the [NOAA ENC page](https://charts.noaa.gov/ENCs/ENCs.shtml) (~761 MB).
2. Unzip it. Put the resulting `ENC_ROOT` folder at `maps/charts/ENC_ROOT/`.

**NOAA raster chart tiles → `maps/nautical.pmtiles`:**

1. Open the [NOAA Chart Display Service MBTiles page](https://distribution.charts.noaa.gov/ncds/index.html).
2. Click each region you need, download the `.mbtiles` file, and save it on the computer or the drive.
3. Convert each file:

```bash
pmtiles convert ncds_19.mbtiles ncds_19.pmtiles
```

4. If you downloaded one region, rename that PMTiles file to `maps/nautical.pmtiles`. If you downloaded several, join the MBTiles first with `tile-join` from [Tippecanoe](https://github.com/felt/tippecanoe), then convert the joined file:

```bash
tile-join --force --no-tile-size-limit -o nautical.mbtiles ncds_*.mbtiles
pmtiles convert nautical.mbtiles /Volumes/VAULT/maps/nautical.pmtiles
```

Also drop printable NOAA Custom Chart PDFs into `maps/charts/` if you want them in the chart-files list.

**OpenSeaMap seamarks → `maps/seamarks.pmtiles`:**

OpenSeaMap publishes seamark overlay tiles. Pack a **regional** MBTiles of the waters you care about, then convert it:

```bash
pmtiles convert seamarks.mbtiles /Volumes/VAULT/maps/seamarks.pmtiles
```

Use a tile packer that respects OpenSeaMap’s tile-usage policy. A worldwide scrape of the public tile servers is unnecessary for a personal vault. Charts still work if `seamarks.pmtiles` is missing; you just will not see the overlay.

### Place search → `maps/places.tsv`

Place-name search uses a free GeoNames index.

1. Download from [download.geonames.org/export/dump/](https://download.geonames.org/export/dump/):
   - `cities500.zip` (unzip to get `cities500.txt`)
   - `admin1CodesASCII.txt`
2. Build the index onto the drive:

```bash
# macOS
python3 /Volumes/VAULT/system/build-places.py \
  cities500.txt admin1CodesASCII.txt /Volumes/VAULT/maps/places.tsv

# Windows, from a folder that contains the two GeoNames files
python X:\system\build-places.py cities500.txt admin1CodesASCII.txt X:\maps\places.tsv
```

### Optional global street address search → `maps/addresses.bin`

This is optional. When `maps/addresses.bin` is present, the Maps search box uses it for street addresses. Search still works for places and coordinates without it. Building the address index needs a C++17 compiler, `zlib`, `zstd`, a lot of temporary disk space, and several hours.

1. Download the Photon planet JSONL dump (~27 GB compressed) onto a disk with spare room, **not** necessarily the thumb drive:

```bash
curl -L -C - -o photon-dump-planet-1.0-latest.jsonl.zst \
  "https://download1.graphhopper.com/public/photon-dump-planet-1.0-latest.jsonl.zst"
```

Index page: [download1.graphhopper.com/public/](https://download1.graphhopper.com/public/)

2. Compile the packer that ships in this repository:

```bash
# macOS
clang++ -O3 -std=c++17 -pthread -lz system/build_addresses.cpp -o build_addresses

# Linux (install zlib1g-dev / zlib-devel first)
g++ -O3 -std=c++17 -pthread system/build_addresses.cpp -lz -o build_addresses
```

3. Stream the dump through the packer and write `maps/addresses.bin` on the vault drive:

```bash
zstd -dc photon-dump-planet-1.0-latest.jsonl.zst | \
  ./build_addresses --out /Volumes/VAULT/maps/addresses.bin --tmp /tmp/addr_tmp
```

Keep `--tmp` on a fast internal disk. Delete the dump and temp folder after `addresses.bin` is written.

---

## Local AI models → `models/`

Sally uses one GGUF file per folder. Download the **`Q4_K_M`** quant from Hugging Face. The launcher picks the largest model that fits the computer’s RAM and falls back if a folder is empty. Below 4 GB of RAM, the assistant stays off and everything else still works.

| Folder | Used when the computer has | Model | Approx. size | Hugging Face page |
|---|---|---|---|---|
| `models/tiny/` | 4–7 GB RAM | Llama 3.2 1B Instruct | ~0.8 GB | [bartowski/Llama-3.2-1B-Instruct-GGUF](https://huggingface.co/bartowski/Llama-3.2-1B-Instruct-GGUF) |
| `models/small/` | 8–15 GB RAM | Llama 3.2 3B Instruct | ~2.0 GB | [bartowski/Llama-3.2-3B-Instruct-GGUF](https://huggingface.co/bartowski/Llama-3.2-3B-Instruct-GGUF) |
| `models/large/` | 16 GB+ RAM | Qwen3 4B Instruct 2507 | ~2.5 GB | [bartowski/Qwen_Qwen3-4B-Instruct-2507-GGUF](https://huggingface.co/bartowski/Qwen_Qwen3-4B-Instruct-2507-GGUF) |

Direct `Q4_K_M` files:

```bash
# tiny
curl -L -C - -o /Volumes/VAULT/models/tiny/Llama-3.2-1B-Instruct-Q4_K_M.gguf \
  "https://huggingface.co/bartowski/Llama-3.2-1B-Instruct-GGUF/resolve/main/Llama-3.2-1B-Instruct-Q4_K_M.gguf"

# small
curl -L -C - -o /Volumes/VAULT/models/small/Llama-3.2-3B-Instruct-Q4_K_M.gguf \
  "https://huggingface.co/bartowski/Llama-3.2-3B-Instruct-GGUF/resolve/main/Llama-3.2-3B-Instruct-Q4_K_M.gguf"

# large
curl -L -C - -o /Volumes/VAULT/models/large/Qwen_Qwen3-4B-Instruct-2507-Q4_K_M.gguf \
  "https://huggingface.co/bartowski/Qwen_Qwen3-4B-Instruct-2507-GGUF/resolve/main/Qwen_Qwen3-4B-Instruct-2507-Q4_K_M.gguf"
```

Put **one** `.gguf` in each folder. Test the models with your llamafile version on your own computer before you rely on the drive. Newer models need a reasonably recent llamafile.

Llama 3.2 weights are under the Meta Llama 3.2 Community License. Qwen3 is under its own model license. Read those pages before you download.

---

## Runtime programs → `bin/`

Download each program from its official release page. Check the published SHA-256 when the project provides one. These files are small; HTTPS is fine.

### Caddy (home page, maps, guides) — port 8090

[github.com/caddyserver/caddy/releases](https://github.com/caddyserver/caddy/releases)

| Computer | Download | Put on the drive as |
|---|---|---|
| Windows | `caddy_*_windows_amd64.zip` | `bin/windows/caddy.exe` |
| Mac Apple Silicon | `caddy_*_mac_arm64.tar.gz` | `bin/mac-arm64/caddy` |
| Mac Intel | `caddy_*_mac_amd64.tar.gz` | `bin/mac-x86_64/caddy` |
| Linux x86_64 | `caddy_*_linux_amd64.tar.gz` | `bin/linux-x86_64/caddy` |
| Linux ARM64 | `caddy_*_linux_arm64.tar.gz` | `bin/linux-arm64/caddy` |

If you do not know which Mac will run the drive, fill both Mac folders. The launcher picks the right one. `linux-arm64` is only needed for machines such as a Raspberry Pi.

### kiwix-serve (encyclopedia) — port 8091

[download.kiwix.org/release/kiwix-tools/](https://download.kiwix.org/release/kiwix-tools/)

| Computer | Download | Put on the drive as |
|---|---|---|
| Windows | newest `kiwix-tools_win-x86_64-*.zip` (or `win-i686` on 32-bit Windows) | Extract into `bin/windows/`. Keep `kiwix-serve.exe` **and** any DLLs in that folder |
| Mac Apple Silicon | `kiwix-tools_macos-arm64-*.tar.gz` | `bin/mac-arm64/kiwix-serve` |
| Mac Intel | `kiwix-tools_macos-x86_64-*.tar.gz` | `bin/mac-x86_64/kiwix-serve` |
| Linux x86_64 | `kiwix-tools_linux-x86_64-*.tar.gz` | `bin/linux-x86_64/kiwix-serve` |
| Linux ARM64 | `kiwix-tools_linux-aarch64-*.tar.gz` | `bin/linux-arm64/kiwix-serve` |

### llamafile (Sally) — port 8092

[github.com/mozilla-ai/llamafile/releases](https://github.com/mozilla-ai/llamafile/releases)

Download the plain `llamafile-<version>` file from the latest release (not the thin build). Save it as:

```text
bin/llamafile.exe
```

The same file runs on Windows, Mac, and Linux. The `.exe` name is required on Windows.

On Mac and Linux, make the programs executable:

```bash
chmod +x /Volumes/VAULT/bin/llamafile.exe
chmod +x /Volumes/VAULT/bin/mac-*/* /Volumes/VAULT/bin/linux-*/*
chmod +x /Volumes/VAULT/START-Mac.command /Volumes/VAULT/START-Linux.sh
```

---

## Guides → `guides/`

Any PDF you drop into `guides/` (subfolders are fine) shows up on the Guides page. The kit already includes interactive HTML cards and calculators:

- `guides/Medical & First Aid/Emergency First Aid & Water Card.html`
- `guides/Mental health/Coping & Crisis Card.html`
- `guides/On the water/VHF Mayday card.html`
- `guides/On the water/Celestial Navigation & Sight Reduction.html`
- `guides/Marine & Shop/Marine Electrical & Fuel Calculator.html`
- `guides/Comms & Radio/Puget Sound Emergency Frequencies.html`
- `guides/PNW Disasters & Survival/Power Outage Quick Card.html`

**Free US federal public-domain PDFs** (good default set):

| Topic | Document | Where |
|---|---|---|
| Survival | FM 21-76 US Army Survival | [Internet Archive](https://archive.org/details/Fm21-76SurvivalManual) or other official reprints |
| First aid | FM 4-25.11 First Aid | Army / Internet Archive reprints of the public-domain manual |
| Food | USDA Complete Guide to Home Canning | [nchfp.uga.edu](https://nchfp.uga.edu/resources/category/usda-guide) |
| Preparedness | FEMA *Are You Ready?* | [ready.gov](https://www.ready.gov/are-you-ready-guide) |
| Charts | NOAA Chart No. 1; NOAA Custom Chart PDFs | [nauticalcharts.noaa.gov](https://nauticalcharts.noaa.gov/) |
| Coast Pilot | US Coast Pilot volumes for your waters | [nauticalcharts.noaa.gov/publications/coast-pilot](https://nauticalcharts.noaa.gov/publications/coast-pilot/index.html) |
| Tides / currents | NOAA tide and tidal-current predictions for the current year | [tidesandcurrents.noaa.gov](https://tidesandcurrents.noaa.gov/) |
| Rules of the road | USCG Navigation Rules (COLREGS / Inland) | [navcen.uscg.gov](https://www.navcen.uscg.gov/navigation-rules-amalgamated) |
| Lights | USCG Light List for your coast | [navcen.uscg.gov](https://www.navcen.uscg.gov/light-lists) |
| Navigation | Bowditch, *The American Practical Navigator* (NGA Pub. 9) | [msi.nga.mil/Publications/APN](https://msi.nga.mil/Publications/APN) |
| Signals | NGA Pub. 102, *International Code of Signals* | NGA maritime safety publications |
| Rigging | FM 5-125 Rigging Techniques | Army / public-domain reprints |

**Optional free community medical guides** (personal, non-commercial use; read each license):

- Hesperian: *Where There Is No Doctor*, *Where There Is No Dentist* — [hesperian.org](https://hesperian.org/)
- WHO publications that are free for personal use — [who.int](https://www.who.int/publications)

**Additional animal-health, pest-identification, and boat-building PDFs** (save each file under the path shown):

| Save as | Document | Where |
|---|---|---|
| `guides/Medical & First Aid/FAO-Manual-for-the-Primary-Animal-Health-Care-Worker-1994.pdf` | FAO *A manual for the primary animal health care worker* (1994) | [FAO Open Knowledge](https://openknowledge.fao.org/handle/20.500.14283/t0690e) |
| `guides/Medical & First Aid/USGS-Field-Manual-of-Wildlife-Diseases-1999.pdf` | USGS *Field Manual of Wildlife Diseases* (1999) | [pubs.usgs.gov](https://pubs.usgs.gov/itr/1999/field_manual_of_wildlife_diseases.pdf) |
| `guides/Medical & First Aid/CDC-Pictorial-Keys-Arthropods-Reptiles-Birds-and-Mammals-of-Public-Health-Significance.pdf` | CDC *Pictorial Keys: Arthropods, Reptiles, Birds and Mammals of Public Health Significance* | [scacm.org](https://www.scacm.org/free/CDC_Pictorial%20Keys.pdf) |
| `guides/Marine & Shop/FAO-Step-by-Step-Guide-Building-Traditional-Double-Ended-Timber-Fishing-Craft-2013.pdf` | FAO *Step-by-Step Guide to Building a Traditional Double-Ended Timber Fishing Craft* (2013) | [fao.org](https://www.fao.org/4/i3282e/i3282e00.pdf) |
| `guides/Marine & Shop/FAO-Fishing-Boat-Designs-V-Bottom-Planked-and-Plywood-Construction-2004.pdf` | FAO *Fishing Boat Designs: V-Bottom Planked and Plywood Construction* (2004) | [fao.org](https://www.fao.org/4/y5649e/) |

Download PDFs with `curl -L -C -` into the matching `guides/` subfolder.

---

## Storage and download method summary

Sizes are approximate and change with each release. Check the download page before you start.

| Dataset | Destination path | Approx. size | Best method |
|---|---|---|---|
| Wikipedia nopic **or** maxi | `wiki/` | ~49 GB **or** ~119 GB | Transmission + official Kiwix torrent |
| WikiMed | `wiki/` | ~2 GB | Transmission + official Kiwix torrent |
| Wikivoyage | `wiki/` | ~1 GB | Transmission + official Kiwix torrent |
| Project Gutenberg English | `wiki/` | ~70–206 GB | Transmission + official Kiwix torrent |
| Stack Exchange DIY, Electronics, Gardening, Cooking, Engineering, Ham, Mechanics, Outdoors, Sustainability, Woodworking | `wiki/` | ~8 GB total | Transmission + official Kiwix torrent |
| iFixit (optional, personal use) | `wiki/` | ~4 GB | Transmission + official Kiwix torrent |
| Global zoom-15 street map | `maps/world.pmtiles` | ~131 GB | Resumable HTTPS (`curl -C -` or `aria2c`) |
| Regional street extract | `maps/pnw.pmtiles` or another name the viewer already supports | varies | `pmtiles extract` from the daily build |
| NOAA ENC source (optional) | `maps/charts/ENC_ROOT/` | ~0.8 GB zip | Resumable HTTPS |
| NOAA raster charts | `maps/nautical.pmtiles` | varies by region | NOAA NCDS MBTiles, then `pmtiles convert` |
| OpenSeaMap seamarks | `maps/seamarks.pmtiles` | varies by region | Regional MBTiles, then `pmtiles convert` |
| Place search index | `maps/places.tsv` | tens of MB | GeoNames HTTPS + `system/build-places.py` |
| Global address search (optional) | `maps/addresses.bin` | several GB | Photon dump HTTPS + `system/build_addresses.cpp` |
| Llama 3.2 1B Q4_K_M | `models/tiny/` | ~0.8 GB | Resumable HTTPS from Hugging Face |
| Llama 3.2 3B Q4_K_M | `models/small/` | ~2.0 GB | Resumable HTTPS from Hugging Face |
| Qwen3 4B Instruct Q4_K_M | `models/large/` | ~2.5 GB | Resumable HTTPS from Hugging Face |
| Caddy | `bin/windows/`, `bin/mac-arm64/`, `bin/mac-x86_64/`, `bin/linux-x86_64/`, `bin/linux-arm64/` | a few MB each | Official GitHub release |
| kiwix-serve | same `bin/` folders | ~10–20 MB each | Official kiwix-tools release |
| llamafile | `bin/llamafile.exe` | ~350 MB | Official GitHub release |
| Guide PDFs | `guides/` and `maps/charts/` | varies | Resumable HTTPS from the agency or publisher |

A practical 512 GB layout is: global street map (~131 GB) + Wikipedia nopic (~49 GB) + WikiMed, Wikivoyage, and Stack Exchange (~12 GB) + models and programs (~6 GB) + charts and guides. Add Gutenberg only after you confirm the remaining free space. That mix is the ~273 GB class of build. Wikipedia with pictures or the current 206 GB Gutenberg library pushes the total higher and can still fit on 512 GB if you skip the other large optional pieces.

---

## After the downloads

On a Mac, with the drive plugged in:

```bash
bash /Volumes/VAULT/system/prepare-drive-mac.sh /Volumes/VAULT
```

That script checks for exFAT, strips macOS quarantine flags, deletes hidden `._` files, discourages Spotlight indexing, marks the launchers executable, and writes `SHA256SUMS.txt`.

Confirm these files exist before the first launch:

```text
VAULT/
  index.html
  START-Mac.command
  START-Windows.bat
  START-Linux.sh
  bin/llamafile.exe
  bin/windows/caddy.exe
  bin/windows/kiwix-serve.exe
  bin/mac-arm64/caddy
  bin/mac-arm64/kiwix-serve
  wiki/*.zim
  maps/world.pmtiles
  maps/places.tsv
  models/tiny/*.gguf
  models/small/*.gguf
  models/large/*.gguf
```

You can omit pieces you chose to skip. The home page tiles show what is ready.

---

## How to launch

Plug the drive into a blue USB 3 port or a USB-C port when you have one.

| System | How to start |
|---|---|
| **Windows** | Double-click `START-Windows.bat` |
| **macOS** | Double-click `START-Mac.command` |
| **Linux** | Right-click `START-Linux.sh` → Run as a Program, or run `./START-Linux.sh` in a terminal |
| **Android / LineageOS** | In Termux, run `bash START-Termux.sh` (see below) |

A small black window opens, then the vault opens in your browser at [http://127.0.0.1:8090](http://127.0.0.1:8090). Keep the black window open while you use the vault.

**First-time warnings**

- Windows may say “Windows protected your PC.” Click **More info**, then **Run anyway**.
- Mac may say it could not verify `START-Mac.command`. Click **Done**, open **System Settings → Privacy & Security**, click **Open Anyway**, then start the launcher again. You only need to do this once.

Those warnings appear because the programs on the drive are not registered with Microsoft or Apple.

**To stop:** click the black window and press Enter (Windows/Mac) or follow the prompt in the terminal. Eject the drive before unplugging it.

The launcher starts three local servers, all bound to `127.0.0.1`:

- **8090** — Caddy: home page, maps, guides
- **8091** — kiwix-serve: encyclopedia
- **8092** — llamafile: Sally

Nothing on the vault is reachable from the rest of the network.

Clicking a home-page tile opens Encyclopedia, Maps, Guides, or Assistant in a named tab. Clicking the same tile again switches back to that tab instead of opening another copy.

### Android / LineageOS (Termux)

Android mounts USB drives, microSD cards, and shared storage as **noexec**, so the desktop programs in `bin/` cannot run there. Start the vault from Termux instead; it uses Termux’s own Android builds of the same programs.

1. Install Termux from F-Droid: [https://f-droid.org/packages/com.termux/](https://f-droid.org/packages/com.termux/). The Google Play build is outdated and no longer updated.
2. In Termux, grant storage access once:

```bash
termux-setup-storage
```

3. One-time online setup. This installs `caddy`, `kiwix-tools`, `llama-cpp`, and `python`:

```bash
bash <path-to-vault>/START-Termux.sh --setup
```

4. Daily launch (works fully offline):

```bash
bash <path-to-vault>/START-Termux.sh
```

Then open [http://127.0.0.1:8090](http://127.0.0.1:8090) in the browser. Keep Termux open while you use the vault. Press `Ctrl+C` in Termux to stop.

The launcher auto-picks `tiny` under 6 GB of RAM, or `small` at 6 GB or more. To choose a model yourself:

```bash
VAULT_MODEL=tiny|small|large bash <path-to-vault>/START-Termux.sh
```

Sally’s in-page model switcher cannot swap models on Android. Stop the vault and restart it with `VAULT_MODEL` to change models.

---

## Yearly refresh

Re-download the ZIMs and the Protomaps daily build, replace the tide and current tables with the new year’s files, rebuild `places.tsv` (and `addresses.bin` if you use it), run the Mac prep script again, and retest all four tiles.

---

## Personal use, third-party licenses, and disclaimers

This repository has **no open-source license**. All rights reserved. You are welcome to download it and build a vault for **personal offline use**. Do not resell the kit, a finished drive, or a commercial bundle without permission from the owner.

Third-party datasets and programs keep their own licenses. You are responsible for following them. Common ones in a full build:

- Wikipedia, Wikivoyage, WikiMed, and Stack Exchange text: **CC BY-SA**
- OpenStreetMap / Protomaps / OpenSeaMap map data: **ODbL** (and OpenStreetMap attribution)
- GeoNames place names: **CC BY**
- Photon / GraphHopper address dump: OpenStreetMap-derived data under ODbL
- Caddy: Apache License 2.0
- Kiwix tools: **GPLv3**
- llamafile: see the llamafile project license
- Llama 3.2 models: **Meta Llama 3.2 Community License**
- Qwen3 models: the license on the Qwen model card
- Some optional guides and ZIMs, including certain Hesperian titles and iFixit: **CC BY-NC-SA** or another non-commercial license — personal use only
- NOAA, NGA, USCG, USDA, Army, and other US federal works listed above are generally public domain in the United States; still keep the required attribution on charts and publications

**As-is / no warranty.** This vault is provided as-is, without warranty of any kind. The assistant can be wrong. Medical, first-aid, mental-health, survival, food-preservation, electrical, and maritime information on the drive is for reference and preparedness. It is not professional medical care, a substitute for emergency services, or a legal chart set. Nautical charts and seamarks are a snapshot from when the drive was built and are **not for navigation**. Cross-check anything safety-critical against current official sources, and get qualified help when you can.

Map data © OpenStreetMap contributors. Place names © GeoNames. Wikipedia content © Wikipedia contributors, CC BY-SA.
