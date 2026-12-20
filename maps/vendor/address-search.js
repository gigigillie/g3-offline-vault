// address-search.js — 100% browser-native HTTP Range-indexed global address search for G^3 Offline Vault
// Reads addresses.bin (G3AD v1) via fetch() Range requests + native DecompressionStream('deflate-raw').
// Zero dependencies, <5 MB RAM, hard <= 256 KB Range read cap per query.
(function (root) {
  "use strict";

  var MAX_RANGE_BYTES = 256 * 1024;
  var textDecoder = new TextDecoder("utf-8");

  var ABBR = {
    street: "st", avenue: "ave", boulevard: "blvd", road: "rd",
    drive: "dr", lane: "ln", court: "ct", place: "pl",
    parkway: "pkwy", terrace: "ter", circle: "cir", highway: "hwy",
    trail: "trl", square: "sq", north: "n", south: "s",
    east: "e", west: "w", northeast: "ne", northwest: "nw",
    southeast: "se", southwest: "sw", saint: "st", mount: "mt",
    str: "st", strasse: "st", strase: "st"
  };

  var US_STATES = {
    al: "alabama", ak: "alaska", az: "arizona", ar: "arkansas", ca: "california",
    co: "colorado", ct: "connecticut", de: "delaware", dc: "district of columbia",
    fl: "florida", ga: "georgia", hi: "hawaii", id: "idaho", il: "illinois",
    in: "indiana", ia: "iowa", ks: "kansas", ky: "kentucky", la: "louisiana",
    me: "maine", md: "maryland", ma: "massachusetts", mi: "michigan", mn: "minnesota",
    ms: "mississippi", mo: "missouri", mt: "montana", ne: "nebraska", nv: "nevada",
    nh: "new hampshire", nj: "new jersey", nm: "new mexico", ny: "new york",
    nc: "north carolina", nd: "north dakota", oh: "ohio", ok: "oklahoma",
    or: "oregon", pa: "pennsylvania", ri: "rhode island", sc: "south carolina",
    sd: "south dakota", tn: "tennessee", tx: "texas", ut: "utah", vt: "vermont",
    va: "virginia", wa: "washington", wv: "west virginia", wi: "wisconsin", wy: "wyoming"
  };

  function foldLower(str) {
    if (!str) return "";
    // Strip Latin diacritics via NFD, handle ß/æ/œ/ł/đ, collapse non-alnum to space
    var s = str.normalize("NFD")
      .replace(/[\u0300-\u036f]/g, "")
      .replace(/ß/g, "ss").replace(/æ/gi, "ae").replace(/œ/gi, "oe")
      .replace(/ł/gi, "l").replace(/đ/gi, "d")
      .toLowerCase();
    var out = "";
    var prevSp = true;
    for (var i = 0; i < s.length; i++) {
      var c = s.charCodeAt(i);
      var keep = (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c >= 128;
      if (keep) {
        out += s[i];
        prevSp = false;
      } else if (!prevSp) {
        out += " ";
        prevSp = true;
      }
    }
    return out.trim();
  }

  function normalizeStreet(raw) {
    var folded = foldLower(raw);
    if (!folded) return "";
    var parts = folded.split(" ");
    for (var i = 0; i < parts.length; i++) {
      if (ABBR[parts[i]]) parts[i] = ABBR[parts[i]];
    }
    return parts.join(" ").slice(0, 120);
  }

  function normalizePlace(raw) {
    return foldLower(raw).slice(0, 60);
  }

  function normalizePostcode(raw) {
    return (raw || "").toLowerCase().replace(/[^a-z0-9]/g, "").slice(0, 16);
  }

  function parseHouseToken(tok) {
    var m = /^(\d+)([a-zA-Z\-/]{0,8})$/.exec((tok || "").trim());
    if (!m) return null;
    return { num: parseInt(m[1], 10), suf: (m[2] || "").toLowerCase() };
  }

  // Tiny bounded LRU Map
  function makeLRU(maxSize) {
    var map = new Map();
    return {
      get: function (k) {
        if (!map.has(k)) return undefined;
        var v = map.get(k);
        map.delete(k);
        map.set(k, v);
        return v;
      },
      set: function (k, v) {
        if (map.has(k)) map.delete(k);
        map.set(k, v);
        if (map.size > maxSize) map.delete(map.keys().next().value);
      }
    };
  }

  // Binary reader over Uint8Array
  function BinReader(u8) {
    this.u8 = u8;
    this.dv = new DataView(u8.buffer, u8.byteOffset, u8.byteLength);
    this.pos = 0;
  }
  BinReader.prototype.u8val = function () { return this.u8[this.pos++]; };
  BinReader.prototype.u16 = function () { var v = this.dv.getUint16(this.pos, true); this.pos += 2; return v; };
  BinReader.prototype.u32 = function () { var v = this.dv.getUint32(this.pos, true); this.pos += 4; return v; };
  BinReader.prototype.i32 = function () { var v = this.dv.getInt32(this.pos, true); this.pos += 4; return v; };
  BinReader.prototype.u64 = function () {
    var lo = this.dv.getUint32(this.pos, true);
    var hi = this.dv.getUint32(this.pos + 4, true);
    this.pos += 8;
    return hi * 4294967296 + lo;
  };
  BinReader.prototype.str8 = function () {
    var n = this.u8[this.pos++];
    var s = textDecoder.decode(this.u8.subarray(this.pos, this.pos + n));
    this.pos += n;
    return s;
  };
  BinReader.prototype.uvarint = function () {
    var res = 0, shift = 0;
    while (true) {
      var b = this.u8[this.pos++];
      res += (b & 0x7F) * Math.pow(2, shift);
      if ((b & 0x80) === 0) return res;
      shift += 7;
    }
  };
  BinReader.prototype.svarint = function () {
    var zz = this.uvarint();
    return (zz % 2 === 1) ? -((zz + 1) / 2) : (zz / 2);
  };

  async function inflateRaw(u8) {
    if (typeof DecompressionStream === "function") {
      var ds = new DecompressionStream("deflate-raw");
      var writer = ds.writable.getWriter();
      writer.write(u8);
      writer.close();
      var chunks = [];
      var reader = ds.readable.getReader();
      var total = 0;
      while (true) {
        var step = await reader.read();
        if (step.done) break;
        chunks.push(step.value);
        total += step.value.byteLength;
      }
      var out = new Uint8Array(total);
      var off = 0;
      for (var i = 0; i < chunks.length; i++) {
        out.set(chunks[i], off);
        off += chunks[i].byteLength;
      }
      return out;
    }
    throw new Error("DecompressionStream('deflate-raw') not supported in this browser");
  }

  function decodeDirPage(u8) {
    var r = new BinReader(u8);
    var level = r.u8val();
    var count = r.u32();
    var entries = new Array(count);
    for (var i = 0; i < count; i++) {
      entries[i] = { firstKey: r.str8(), offset: r.u64(), length: r.u32() };
    }
    return { level: level, entries: entries };
  }

  // Binary search: largest index i where entries[i].firstKey <= target (or 0 if target < entries[0])
  function floorIndex(entries, target) {
    if (!entries.length) return -1;
    var lo = 0, hi = entries.length - 1, ans = 0;
    while (lo <= hi) {
      var mid = (lo + hi) >> 1;
      if (entries[mid].firstKey <= target) {
        ans = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return ans;
  }

  function decodeStreetBlock(u8) {
    var r = new BinReader(u8);
    var kind = r.u8val();
    var count = r.u16();
    var groups = new Array(count);
    for (var i = 0; i < count; i++) {
      var key = r.str8();
      var disp = r.str8();
      var locId = r.u32();
      var pc = r.str8();
      var latE5 = r.i32();
      var lonE5 = r.i32();
      var imp = r.u8val();
      var nH = r.uvarint();
      var houses = nH > 0 ? new Array(nH) : null;
      var prevNum = 0, prevLat = latE5, prevLon = lonE5;
      for (var h = 0; h < nH; h++) {
        var num = prevNum + r.uvarint();
        var suf = r.str8();
        var lat = prevLat + r.svarint();
        var lon = prevLon + r.svarint();
        houses[h] = { num: num, suf: suf, lat: lat / 1e5, lon: lon / 1e5 };
        prevNum = num; prevLat = lat; prevLon = lon;
      }
      var kParts = key.split("\x01");
      groups[i] = {
        key: key,
        streetNorm: kParts[0] || "",
        cc: kParts[1] || "",
        admin1Norm: kParts[2] || "",
        cityNorm: kParts[3] || "",
        streetDisp: disp,
        localityId: locId,
        postcode: pc,
        lat: latE5 / 1e5,
        lon: lonE5 / 1e5,
        importance: imp,
        houses: houses
      };
    }
    return { kind: kind, groups: groups };
  }

  function decodePostcodeBlock(u8) {
    var r = new BinReader(u8);
    var count = r.u16();
    var items = new Array(count);
    for (var i = 0; i < count; i++) {
      var key = r.str8();
      var disp = r.str8();
      var locId = r.u32();
      var latE5 = r.i32();
      var lonE5 = r.i32();
      var p = key.split("\x01");
      items[i] = {
        key: key, pcNorm: p[0] || "", cc: p[1] || "",
        display: disp, localityId: locId, lat: latE5 / 1e5, lon: lonE5 / 1e5
      };
    }
    return items;
  }

  function decodeLocalityBlock(u8) {
    var r = new BinReader(u8);
    var count = r.u16();
    var items = new Array(count);
    for (var i = 0; i < count; i++) {
      items[i] = { cc: r.str8(), state: r.str8(), city: r.str8() };
    }
    return items;
  }

  // Parse user query into structured components
  function parseQuery(raw) {
    var q = (raw || "").trim();
    if (!q) return null;

    // 1. Standalone postal code? (e.g. "98109", "5210-225", "SW1A 2AA", "K1A 0B1")
    if (/^\d{4,6}(-\d{3,4})?$/.test(q) || /^[A-Za-z]{1,2}\d[A-Za-z\d]?\s?\d[A-Za-z]{2}$/.test(q) || /^[A-Za-z]\d[A-Za-z]\s?\d[A-Za-z]\d$/.test(q)) {
      return { mode: "postcode", postcode: normalizePostcode(q), raw: q };
    }

    // Extract embedded postal code if present at end or after comma
    var postcode = "";
    var cleaned = q.replace(/\b(\d{4,5}-\d{3,4}|\d{5}|[A-Za-z]{1,2}\d[A-Za-z\d]?\s\d[A-Za-z]{2}|[A-Za-z]\d[A-Za-z]\s\d[A-Za-z]\d)\b/g, function (m) {
      if (!postcode) postcode = normalizePostcode(m);
      return " ";
    }).replace(/\s+,/g, ",").replace(/\s{2,}/g, " ").trim();

    var segments = cleaned.split(",").map(function (s) { return s.trim(); }).filter(Boolean);
    var streetPart = segments[0] || "";
    var placeTokens = segments.slice(1);

    var house = null;
    // Check US/UK number-first: "400 Broad St", "221B Baker St"
    var firstToks = streetPart.split(/\s+/);
    if (firstToks.length >= 2) {
      var hFirst = parseHouseToken(firstToks[0]);
      var hLast = parseHouseToken(firstToks[firstToks.length - 1]);
      if (hFirst) {
        house = hFirst;
        streetPart = firstToks.slice(1).join(" ");
      } else if (hLast) {
        // European number-last: "Rue de Rivoli 55", "Travessa do Canto 29"
        house = hLast;
        streetPart = firstToks.slice(0, -1).join(" ");
      }
    }

    var stateHint = "";
    var cityHint = "";
    var ccHint = "";
    for (var i = 0; i < placeTokens.length; i++) {
      var pt = normalizePlace(placeTokens[i]);
      if (!pt) continue;
      // Check "City WA" combined token
      var sub = pt.split(" ");
      if (sub.length >= 2 && US_STATES[sub[sub.length - 1]]) {
        stateHint = US_STATES[sub[sub.length - 1]];
        ccHint = "us";
        if (!cityHint) cityHint = sub.slice(0, -1).join(" ");
        continue;
      }
      if (US_STATES[pt]) {
        stateHint = US_STATES[pt];
        ccHint = "us";
      } else if (pt.length === 2 && i === placeTokens.length - 1) {
        ccHint = pt;
      } else if (!cityHint) {
        cityHint = pt;
      } else if (!stateHint) {
        stateHint = pt;
      }
    }

    var streetNorm = normalizeStreet(streetPart);
    if (!streetNorm && postcode) {
      return { mode: "postcode", postcode: postcode, raw: q };
    }
    return {
      mode: "address",
      raw: q,
      house: house,
      streetNorm: streetNorm,
      cityHint: cityHint,
      stateHint: stateHint,
      ccHint: ccHint,
      postcode: postcode
    };
  }

  function create(url, opts) {
    opts = opts || {};
    var maxBytes = opts.maxRangeBytes || MAX_RANGE_BYTES;
    var fetchImpl = opts.fetch || (typeof fetch === "function" ? fetch.bind(globalThis) : null);

    var ready = false;
    var failed = false;
    var initPromise = null;
    var hdr = null;
    var streetRoot = null;
    var postcodeRoot = null;
    var locDir = null; // Uint8Array if <= 128KB, else null

    var leafCache = makeLRU(24);
    var blockCache = makeLRU(24);
    var locCache = makeLRU(24);

    async function fetchRange(offset, length, stats) {
      if (length <= 0) return new Uint8Array(0);
      if (stats) {
        if (stats.bytesRead + length > stats.budget) {
          stats.truncated = true;
          return null;
        }
      }
      var end = offset + length - 1;
      var resp = await fetchImpl(url, { headers: { Range: "bytes=" + offset + "-" + end } });
      if (resp.status !== 206 && resp.status !== 200) {
        throw new Error("HTTP " + resp.status);
      }
      var ab = await resp.arrayBuffer();
      var u8 = new Uint8Array(ab);
      if (resp.status === 200 && u8.byteLength > length) {
        u8 = u8.subarray(offset, offset + length);
      }
      if (stats) {
        stats.bytesRead += u8.byteLength;
        stats.requests += 1;
      }
      return u8;
    }

    async function init() {
      if (ready) return true;
      if (failed) return false;
      if (initPromise) return initPromise;
      initPromise = (async function () {
        try {
          if (!fetchImpl) throw new Error("fetch unavailable");
          var hBytes = await fetchRange(0, 64, null);
          if (!hBytes || hBytes.byteLength < 64) throw new Error("short header");
          if (hBytes[0] !== 71 || hBytes[1] !== 51 || hBytes[2] !== 65 || hBytes[3] !== 68) {
            throw new Error("bad magic");
          }
          var r = new BinReader(hBytes);
          r.pos = 4;
          hdr = {
            version: r.u16(),
            flags: r.u16(),
            locDirOff: r.u64(), locDirLen: r.u64(),
            streetRootOff: r.u64(), streetRootLen: r.u64(),
            pcRootOff: r.u64(), pcRootLen: r.u64(),
            numStreetGroups: r.u32(), numLocalities: r.u32()
          };
          var reqs = [
            fetchRange(hdr.streetRootOff, hdr.streetRootLen, null),
            fetchRange(hdr.pcRootOff, hdr.pcRootLen, null)
          ];
          if (hdr.locDirLen <= 131072) {
            reqs.push(fetchRange(hdr.locDirOff, hdr.locDirLen, null));
          }
          var res = await Promise.all(reqs);
          streetRoot = decodeDirPage(await inflateRaw(res[0]));
          postcodeRoot = decodeDirPage(await inflateRaw(res[1]));
          if (res[2]) locDir = res[2];
          ready = true;
          return true;
        } catch (e) {
          failed = true;
          return false;
        }
      })();
      return initPromise;
    }

    async function getLocality(locId, stats) {
      var blkIdx = locId >>> 8;
      var inBlk = locId & 255;
      var cached = locCache.get(blkIdx);
      if (cached) return cached[inBlk] || { cc: "", state: "", city: "" };

      var entryBytes;
      if (locDir) {
        entryBytes = locDir.subarray(4 + blkIdx * 12, 4 + (blkIdx + 1) * 12);
      } else {
        entryBytes = await fetchRange(hdr.locDirOff + 4 + blkIdx * 12, 12, stats);
        if (!entryBytes) return { cc: "", state: "", city: "" };
      }
      var er = new BinReader(entryBytes);
      var off = er.u64();
      var len = er.u32();
      var comp = await fetchRange(off, len, stats);
      if (!comp) return { cc: "", state: "", city: "" };
      var blk = decodeLocalityBlock(await inflateRaw(comp));
      locCache.set(blkIdx, blk);
      return blk[inBlk] || { cc: "", state: "", city: "" };
    }

    async function getLeaf(rootDir, leafIdx, cachePrefix, stats) {
      if (leafIdx < 0 || leafIdx >= rootDir.entries.length) return null;
      var ent = rootDir.entries[leafIdx];
      var ck = cachePrefix + ":" + ent.offset;
      var cached = leafCache.get(ck);
      if (cached) return cached;
      var comp = await fetchRange(ent.offset, ent.length, stats);
      if (!comp) return null;
      var page = decodeDirPage(await inflateRaw(comp));
      leafCache.set(ck, page);
      return page;
    }

    async function getStreetBlock(ent, stats) {
      var ck = "s:" + ent.offset;
      var cached = blockCache.get(ck);
      if (cached) return cached;
      var comp = await fetchRange(ent.offset, ent.length, stats);
      if (!comp) return null;
      var blk = decodeStreetBlock(await inflateRaw(comp));
      blockCache.set(ck, blk);
      return blk;
    }

    async function lookupPostcode(pcNorm, stats) {
      if (!postcodeRoot || !postcodeRoot.entries.length) return [];
      var li = floorIndex(postcodeRoot.entries, pcNorm);
      var leaf = await getLeaf(postcodeRoot, li, "pl", stats);
      if (!leaf || !leaf.entries.length) return [];
      var bi = floorIndex(leaf.entries, pcNorm);
      var matches = [];
      for (var k = bi; k < leaf.entries.length && k < bi + 2; k++) {
        var ent = leaf.entries[k];
        if (k > bi && !ent.firstKey.startsWith(pcNorm)) break;
        var ck = "p:" + ent.offset;
        var items = blockCache.get(ck);
        if (!items) {
          var comp = await fetchRange(ent.offset, ent.length, stats);
          if (!comp) break;
          items = decodePostcodeBlock(await inflateRaw(comp));
          blockCache.set(ck, items);
        }
        for (var i = 0; i < items.length; i++) {
          if (items[i].pcNorm === pcNorm) matches.push(items[i]);
        }
      }
      return matches;
    }

    function formatSublabel(loc, postcode) {
      var parts = [];
      if (loc.city) parts.push(loc.city);
      if (loc.state && loc.state !== loc.city) parts.push(loc.state);
      if (postcode) parts.push(postcode);
      if (loc.cc) parts.push(loc.cc.toUpperCase());
      return parts.join(", ");
    }

    async function search(query, sOpts) {
      sOpts = sOpts || {};
      var t0 = Date.now();
      var limit = sOpts.limit || 10;
      var stats = { bytesRead: 0, requests: 0, budget: sOpts.maxRangeBytes || maxBytes, truncated: false };

      if (!(await init())) {
        return { results: [], truncated: false, hint: "", bytesRead: 0, requests: 0, ms: Date.now() - t0 };
      }

      var pq = parseQuery(query);
      if (!pq) {
        return { results: [], truncated: false, hint: "", bytesRead: 0, requests: 0, ms: Date.now() - t0 };
      }

      // ---- Mode 1: Standalone postal code ----
      if (pq.mode === "postcode") {
        var pcHits = await lookupPostcode(pq.postcode, stats);
        var out = [];
        for (var i = 0; i < pcHits.length && out.length < limit; i++) {
          var loc = await getLocality(pcHits[i].localityId, stats);
          out.push({
            label: pcHits[i].display,
            sublabel: formatSublabel(loc, ""),
            lat: pcHits[i].lat,
            lon: pcHits[i].lon,
            kind: "postcode",
            postcode: pcHits[i].display,
            importance: 128
          });
        }
        return {
          results: out,
          truncated: stats.truncated,
          hint: "",
          bytesRead: stats.bytesRead,
          requests: stats.requests,
          ms: Date.now() - t0
        };
      }

      // ---- Mode 2: Street / House-number address ----
      var ccHint = pq.ccHint;
      var stateHint = pq.stateHint;
      var cityHint = pq.cityHint;

      // If a postal code was included alongside a street, resolve it first to narrow!
      if (pq.postcode && (!ccHint || !cityHint)) {
        var pcHints = await lookupPostcode(pq.postcode, stats);
        if (pcHints.length > 0) {
          var pcLoc = await getLocality(pcHints[0].localityId, stats);
          if (!ccHint && pcLoc.cc) ccHint = pcLoc.cc;
          if (!stateHint && pcLoc.state) stateHint = normalizePlace(pcLoc.state);
          if (!cityHint && pcLoc.city) cityHint = normalizePlace(pcLoc.city);
        }
      }

      var hasNarrowing = !!(ccHint || stateHint || cityHint || pq.postcode);
      var seekKey = pq.streetNorm;
      if (hasNarrowing) {
        seekKey += "\x01";
        if (ccHint) {
          seekKey += ccHint + "\x01";
          if (stateHint) {
            seekKey += stateHint + "\x01";
            if (cityHint) seekKey += cityHint;
          }
        }
      }

      if (!streetRoot || !streetRoot.entries.length) {
        return { results: [], truncated: false, hint: "", bytesRead: stats.bytesRead, requests: stats.requests, ms: Date.now() - t0 };
      }

      var li = floorIndex(streetRoot.entries, seekKey);
      var leaf = await getLeaf(streetRoot, li, "sl", stats);
      if (!leaf || !leaf.entries.length) {
        return { results: [], truncated: false, hint: "", bytesRead: stats.bytesRead, requests: stats.requests, ms: Date.now() - t0 };
      }

      var bi = floorIndex(leaf.entries, seekKey);
      // If seekKey has narrowing and landed slightly past a matching block because admin1 differed (e.g. city only, no state),
      // start at streetNorm + "\x01" so we scan matching street blocks up to the 256 KB cap.
      if (hasNarrowing && !ccHint) {
        var broadKey = pq.streetNorm + "\x01";
        li = floorIndex(streetRoot.entries, broadKey);
        leaf = await getLeaf(streetRoot, li, "sl", stats);
        bi = leaf ? floorIndex(leaf.entries, broadKey) : 0;
      }

      var candidates = [];
      var maxBlocks = hasNarrowing ? 10 : 3;
      var blocksScanned = 0;
      var curLi = li;
      var curLeaf = leaf;
      var curBi = bi;

      while (curLeaf && blocksScanned < maxBlocks) {
        var ent = curLeaf.entries[curBi];
        if (!ent) break;
        if (blocksScanned > 0 && !ent.firstKey.startsWith(pq.streetNorm)) break;

        var blk = await getStreetBlock(ent, stats);
        if (!blk) {
          stats.truncated = true;
          break;
        }
        blocksScanned++;

        // If broad query hit a dedicated common-street summary block (kind===1), use it and stop!
        if (blk.kind === 1 && !hasNarrowing && !pq.house) {
          for (var g = 0; g < blk.groups.length; g++) {
            if (blk.groups[g].streetNorm === pq.streetNorm) candidates.push(blk.groups[g]);
          }
          stats.truncated = true;
          break;
        }

        // Skip summary block when narrowing or searching for a specific house number
        if (blk.kind !== 1) {
          for (var j = 0; j < blk.groups.length; j++) {
            var grp = blk.groups[j];
            if (grp.streetNorm !== pq.streetNorm) {
              if (grp.streetNorm > pq.streetNorm) { blocksScanned = maxBlocks; break; }
              continue;
            }
            // Apply narrowing filters
            if (ccHint && grp.cc && grp.cc !== ccHint) continue;
            if (stateHint && grp.admin1Norm && grp.admin1Norm.indexOf(stateHint) === -1 && stateHint.indexOf(grp.admin1Norm) === -1) continue;
            if (cityHint && grp.cityNorm && grp.cityNorm.indexOf(cityHint) === -1 && cityHint.indexOf(grp.cityNorm) === -1) continue;
            if (pq.postcode && grp.postcode && normalizePostcode(grp.postcode) !== pq.postcode) continue;
            candidates.push(grp);
          }
        }

        curBi++;
        if (curBi >= curLeaf.entries.length) {
          curLi++;
          if (curLi >= streetRoot.entries.length) break;
          if (!streetRoot.entries[curLi].firstKey.startsWith(pq.streetNorm)) break;
          curLeaf = await getLeaf(streetRoot, curLi, "sl", stats);
          curBi = 0;
        }
      }

      if (blocksScanned >= maxBlocks && curLeaf && curBi < curLeaf.entries.length &&
          curLeaf.entries[curBi].firstKey.startsWith(pq.streetNorm)) {
        stats.truncated = true;
      }

      // Score & match house numbers
      var scored = [];
      for (var c = 0; c < candidates.length; c++) {
        var cg = candidates[c];
        var lat = cg.lat, lon = cg.lon;
        var label = cg.streetDisp;
        var kind = "street";
        var score = cg.importance;

        if (pq.house && cg.houses && cg.houses.length) {
          var exact = null;
          var nearest = null;
          var bestDiff = Infinity;
          for (var h = 0; h < cg.houses.length; h++) {
            var hr = cg.houses[h];
            if (hr.num === pq.house.num && hr.suf === pq.house.suf) {
              exact = hr;
              break;
            }
            if (hr.num === pq.house.num && !exact) exact = hr;
            var diff = Math.abs(hr.num - pq.house.num);
            if (diff < bestDiff) { bestDiff = diff; nearest = hr; }
          }
          if (exact) {
            lat = exact.lat; lon = exact.lon;
            label = exact.num + (exact.suf ? exact.suf.toUpperCase() : "") + " " + cg.streetDisp;
            kind = "house";
            score += 1000;
          } else if (nearest && bestDiff <= 50) {
            lat = nearest.lat; lon = nearest.lon;
            label = pq.house.num + (pq.house.suf ? pq.house.suf.toUpperCase() : "") + " " + cg.streetDisp + " (near #" + nearest.num + ")";
            kind = "house_near";
            score += 400 - bestDiff;
          }
        }

        if (cityHint && cg.cityNorm === cityHint) score += 200;
        if (stateHint && cg.admin1Norm === stateHint) score += 100;
        if (pq.postcode && cg.postcode && normalizePostcode(cg.postcode) === pq.postcode) score += 300;

        scored.push({ grp: cg, label: label, lat: lat, lon: lon, kind: kind, score: score });
      }

      scored.sort(function (a, b) { return b.score - a.score; });

      var results = [];
      for (var rIdx = 0; rIdx < scored.length && results.length < limit; rIdx++) {
        var s = scored[rIdx];
        var locObj = await getLocality(s.grp.localityId, stats);
        results.push({
          label: s.label,
          sublabel: formatSublabel(locObj, s.grp.postcode),
          lat: s.lat,
          lon: s.lon,
          kind: s.kind,
          postcode: s.grp.postcode,
          importance: s.grp.importance
        });
      }

      var hint = stats.truncated && !hasNarrowing
        ? "Showing top matches \u2014 add a city, state, or ZIP to narrow."
        : "";

      return {
        results: results,
        truncated: stats.truncated,
        hint: hint,
        bytesRead: stats.bytesRead,
        requests: stats.requests,
        ms: Date.now() - t0
      };
    }

    return { init: init, search: search, parseQuery: parseQuery };
  }

  var api = {
    create: create,
    parseQuery: parseQuery,
    normalizeStreet: normalizeStreet,
    normalizePlace: normalizePlace,
    normalizePostcode: normalizePostcode
  };

  if (typeof module !== "undefined" && module.exports) {
    module.exports = api;
  } else {
    root.G3AddressSearch = api;
  }
})(typeof window !== "undefined" ? window : globalThis);
