// build_addresses.cpp — Zero-dependency C++17 streaming packer for G^3 Offline Vault
// Reads Photon 1.0 Nominatim JSONL from stdin, writes single HTTP Range-indexed addresses.bin (G3AD v1).
//
// Compile on macOS:
//   clang++ -O3 -std=c++17 -pthread -lz build_addresses.cpp -o build_addresses
// Compile on Linux (with zlib1g-dev):
//   g++ -O3 -std=c++17 -pthread build_addresses.cpp -lz -o build_addresses
// Run:
//   zstd -dc photon-planet.jsonl.zst | ./build_addresses --out addresses.bin --tmp /tmp/addr_tmp

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <mutex>
#include <sstream>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#if __has_include(<zlib.h>)
#include <zlib.h>
#else
extern "C" {
struct z_stream_s {
  const unsigned char* next_in;
  unsigned int avail_in;
  unsigned long total_in;
  unsigned char* next_out;
  unsigned int avail_out;
  unsigned long total_out;
  const char* msg;
  void* state;
  void* (*zalloc)(void*, unsigned int, unsigned int);
  void (*zfree)(void*, void*);
  void* opaque;
  int data_type;
  unsigned long adler;
  unsigned long reserved;
};
typedef z_stream_s z_stream;
int deflateInit2_(z_stream* strm, int level, int method, int windowBits, int memLevel, int strategy,
                  const char* version, int stream_size);
int deflate(z_stream* strm, int flush);
int deflateEnd(z_stream* strm);
#define Z_DEFLATED 8
#define Z_DEFAULT_STRATEGY 0
#define Z_FINISH 4
#define Z_OK 0
#define Z_STREAM_END 1
#define deflateInit2(strm, level, method, windowBits, memLevel, strategy) \
  deflateInit2_((strm), (level), (method), (windowBits), (memLevel), (strategy), "1.3.1", (int)sizeof(z_stream))
}
#endif

namespace fs = std::filesystem;

// ===================== Binary Encoding Helpers =====================
static inline void put_u8(std::vector<uint8_t>& b, uint8_t v) { b.push_back(v); }
static inline void put_u16(std::vector<uint8_t>& b, uint16_t v) {
  b.push_back(v & 0xFF);
  b.push_back((v >> 8) & 0xFF);
}
static inline void put_u32(std::vector<uint8_t>& b, uint32_t v) {
  for (int i = 0; i < 4; ++i) b.push_back((v >> (i * 8)) & 0xFF);
}
static inline void put_i32(std::vector<uint8_t>& b, int32_t v) { put_u32(b, static_cast<uint32_t>(v)); }
static inline void put_u64(std::vector<uint8_t>& b, uint64_t v) {
  for (int i = 0; i < 8; ++i) b.push_back((v >> (i * 8)) & 0xFF);
}
static inline void put_uvarint(std::vector<uint8_t>& b, uint64_t v) {
  while (v >= 0x80) {
    b.push_back(static_cast<uint8_t>((v & 0x7F) | 0x80));
    v >>= 7;
  }
  b.push_back(static_cast<uint8_t>(v));
}
static inline void put_svarint(std::vector<uint8_t>& b, int64_t v) {
  uint64_t zz = (static_cast<uint64_t>(v) << 1) ^ static_cast<uint64_t>(v >> 63);
  put_uvarint(b, zz);
}
static inline void put_str8(std::vector<uint8_t>& b, const std::string& s) {
  size_t n = std::min<size_t>(s.size(), 255);
  b.push_back(static_cast<uint8_t>(n));
  b.insert(b.end(), s.data(), s.data() + n);
}

static std::vector<uint8_t> deflate_raw(const uint8_t* data, size_t len, int level = 6) {
  std::vector<uint8_t> out(len + (len >> 3) + 64);
  z_stream zs{};
  if (deflateInit2(&zs, level, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY) != Z_OK) {
    throw std::runtime_error("deflateInit2 failed");
  }
  zs.next_in = data;
  zs.avail_in = static_cast<unsigned int>(len);
  zs.next_out = out.data();
  zs.avail_out = static_cast<unsigned int>(out.size());
  int rc = deflate(&zs, Z_FINISH);
  size_t out_len = zs.total_out;
  deflateEnd(&zs);
  if (rc != Z_STREAM_END) {
    throw std::runtime_error("deflate failed rc=" + std::to_string(rc));
  }
  out.resize(out_len);
  return out;
}

// ===================== Normalization (matches address-search.js) =====================
static std::string fold_utf8_lower(const std::string& in) {
  std::string out;
  out.reserve(in.size());
  const uint8_t* s = reinterpret_cast<const uint8_t*>(in.data());
  size_t n = in.size();
  for (size_t i = 0; i < n;) {
    uint8_t c = s[i];
    if (c < 0x80) {
      if (c >= 'A' && c <= 'Z') out.push_back(static_cast<char>(c + 32));
      else if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) out.push_back(static_cast<char>(c));
      else out.push_back(' ');
      ++i;
    } else if ((c & 0xE0) == 0xC0 && i + 1 < n) {
      uint32_t cp = ((c & 0x1F) << 6) | (s[i + 1] & 0x3F);
      char mapped = 0;
      if ((cp >= 0xC0 && cp <= 0xC5) || (cp >= 0xE0 && cp <= 0xE5)) mapped = 'a';
      else if (cp == 0xC7 || cp == 0xE7) mapped = 'c';
      else if ((cp >= 0xC8 && cp <= 0xCB) || (cp >= 0xE8 && cp <= 0xEB)) mapped = 'e';
      else if ((cp >= 0xCC && cp <= 0xCF) || (cp >= 0xEC && cp <= 0xEF)) mapped = 'i';
      else if (cp == 0xD1 || cp == 0xF1) mapped = 'n';
      else if ((cp >= 0xD2 && cp <= 0xD6) || cp == 0xD8 || (cp >= 0xF2 && cp <= 0xF6) || cp == 0xF8) mapped = 'o';
      else if ((cp >= 0xD9 && cp <= 0xDC) || (cp >= 0xF9 && cp <= 0xFC)) mapped = 'u';
      else if (cp == 0xDD || cp == 0xFD || cp == 0xFF) mapped = 'y';
      else if (cp == 0xDF) { out += "ss"; i += 2; continue; }
      else if (cp == 0x141 || cp == 0x142) mapped = 'l';
      else if (cp == 0x106 || cp == 0x107 || cp == 0x10C || cp == 0x10D) mapped = 'c';
      else if (cp == 0x160 || cp == 0x161 || cp == 0x15A || cp == 0x15B) mapped = 's';
      else if (cp == 0x17D || cp == 0x17E || cp == 0x179 || cp == 0x17A || cp == 0x17B || cp == 0x17C) mapped = 'z';
      else if (cp == 0x110 || cp == 0x111) mapped = 'd';
      else if (cp == 0x152 || cp == 0x153) { out += "oe"; i += 2; continue; }
      else if (cp == 0xC6 || cp == 0xE6) { out += "ae"; i += 2; continue; }
      if (mapped) {
        out.push_back(mapped);
      } else {
        out.push_back(static_cast<char>(s[i]));
        out.push_back(static_cast<char>(s[i + 1]));
      }
      i += 2;
    } else {
      // Preserve 3-byte / 4-byte UTF-8 (Cyrillic/Arabic/CJK/etc.)
      size_t step = ((c & 0xF0) == 0xE0) ? 3 : (((c & 0xF8) == 0xF0) ? 4 : 1);
      if (i + step > n) step = 1;
      for (size_t k = 0; k < step; ++k) out.push_back(static_cast<char>(s[i + k]));
      i += step;
    }
  }
  // Collapse whitespace
  std::string collapsed;
  collapsed.reserve(out.size());
  bool prev_sp = true;
  for (char ch : out) {
    if (ch == ' ') {
      if (!prev_sp) { collapsed.push_back(' '); prev_sp = true; }
    } else {
      collapsed.push_back(ch);
      prev_sp = false;
    }
  }
  if (!collapsed.empty() && collapsed.back() == ' ') collapsed.pop_back();
  return collapsed;
}

static std::string normalize_street(const std::string& raw) {
  static const std::unordered_map<std::string, std::string> kAbbr = {
      {"street", "st"},    {"avenue", "ave"},   {"boulevard", "blvd"}, {"road", "rd"},
      {"drive", "dr"},     {"lane", "ln"},      {"court", "ct"},       {"place", "pl"},
      {"parkway", "pkwy"}, {"terrace", "ter"},  {"circle", "cir"},     {"highway", "hwy"},
      {"trail", "trl"},    {"square", "sq"},    {"north", "n"},        {"south", "s"},
      {"east", "e"},       {"west", "w"},       {"northeast", "ne"},   {"northwest", "nw"},
      {"southeast", "se"}, {"southwest", "sw"}, {"saint", "st"},       {"mount", "mt"},
      {"str", "st"},       {"strasse", "st"},   {"strase", "st"},
  };
  std::string folded = fold_utf8_lower(raw);
  std::string out;
  out.reserve(folded.size());
  size_t i = 0, n = folded.size();
  while (i < n) {
    size_t j = folded.find(' ', i);
    if (j == std::string::npos) j = n;
    std::string tok = folded.substr(i, j - i);
    auto it = kAbbr.find(tok);
    if (!out.empty()) out.push_back(' ');
    out += (it != kAbbr.end()) ? it->second : tok;
    i = j + 1;
  }
  if (out.size() > 120) out.resize(120);
  return out;
}

static std::string normalize_place(const std::string& raw) {
  std::string s = fold_utf8_lower(raw);
  if (s.size() > 60) s.resize(60);
  return s;
}

static std::string normalize_postcode(const std::string& raw) {
  std::string out;
  out.reserve(raw.size());
  for (unsigned char c : raw) {
    if (c >= 'A' && c <= 'Z') out.push_back(static_cast<char>(c + 32));
    else if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) out.push_back(static_cast<char>(c));
  }
  if (out.size() > 16) out.resize(16);
  return out;
}

static void parse_housenumber(const std::string& raw, uint32_t& num_out, std::string& suf_out) {
  size_t i = 0;
  while (i < raw.size() && raw[i] == ' ') ++i;
  uint64_t val = 0;
  size_t digits = 0;
  while (i < raw.size() && raw[i] >= '0' && raw[i] <= '9') {
    val = val * 10 + (raw[i] - '0');
    ++digits;
    ++i;
    if (val > 0x7FFFFFFFULL) break;
  }
  if (digits == 0) {
    num_out = 0;
    suf_out = raw.substr(0, std::min<size_t>(raw.size(), 16));
  } else {
    num_out = static_cast<uint32_t>(std::min<uint64_t>(val, 0xFFFFFFFFULL));
    while (i < raw.size() && raw[i] == ' ') ++i;
    suf_out.clear();
    for (; i < raw.size() && suf_out.size() < 16; ++i) {
      unsigned char c = static_cast<unsigned char>(raw[i]);
      if (c >= 'A' && c <= 'Z') suf_out.push_back(static_cast<char>(c + 32));
      else if (c != ' ') suf_out.push_back(static_cast<char>(c));
    }
  }
}

// Order-preserving shard bucket 0..255 from street_norm (so shards 0..255 are globally sorted!)
static int street_shard_bucket(const std::string& s) {
  if (s.empty()) return 0;
  unsigned char c0 = static_cast<unsigned char>(s[0]);
  unsigned char c1 = s.size() > 1 ? static_cast<unsigned char>(s[1]) : 0;
  if (c0 < '0') return 0;
  if (c0 <= '9') return 1 + (c0 - '0'); // 1..10
  if (c0 < 'a') return 11;
  if (c0 <= 'z') {
    // 26 letters * 8 sub-buckets = 208 buckets (12..219)
    int sub = 0;
    if (c1 >= 'a' && c1 <= 'z') sub = ((c1 - 'a') * 8) / 26;
    else if (c1 > 'z') sub = 7;
    return 12 + (c0 - 'a') * 8 + sub;
  }
  // > 'z' (UTF-8 non-ASCII): buckets 220..255 (36 buckets)
  int rem = static_cast<int>(c0) - ('z' + 1); // 0..132
  int b = 220 + (rem * 36) / 133;
  return std::min(255, std::max(220, b));
}

// ===================== Minimal Fast JSON Parser for Photon 1.0 =====================
struct JsonScanner {
  const char* p;
  const char* end;

  void skip_ws() {
    while (p < end && (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n')) ++p;
  }

  bool parse_string(std::string& out) {
    skip_ws();
    if (p >= end || *p != '"') return false;
    ++p;
    out.clear();
    while (p < end) {
      char c = *p++;
      if (c == '"') return true;
      if (c == '\\' && p < end) {
        char e = *p++;
        switch (e) {
          case '"': case '\\': case '/': out.push_back(e); break;
          case 'b': out.push_back('\b'); break;
          case 'f': out.push_back('\f'); break;
          case 'n': out.push_back('\n'); break;
          case 'r': out.push_back('\r'); break;
          case 't': out.push_back('\t'); break;
          case 'u': {
            if (p + 4 <= end) {
              uint32_t cp = 0;
              for (int k = 0; k < 4; ++k) {
                char h = p[k];
                cp <<= 4;
                if (h >= '0' && h <= '9') cp |= (h - '0');
                else if (h >= 'a' && h <= 'f') cp |= (h - 'a' + 10);
                else if (h >= 'A' && h <= 'F') cp |= (h - 'A' + 10);
              }
              p += 4;
              if (cp < 0x80) out.push_back(static_cast<char>(cp));
              else if (cp < 0x800) {
                out.push_back(static_cast<char>(0xC0 | (cp >> 6)));
                out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
              } else {
                out.push_back(static_cast<char>(0xE0 | (cp >> 12)));
                out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
                out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
              }
            }
            break;
          }
          default: out.push_back(e); break;
        }
      } else {
        out.push_back(c);
      }
    }
    return false;
  }

  bool parse_number(double& out) {
    skip_ws();
    if (p >= end) return false;
    char* ep = nullptr;
    out = std::strtod(p, &ep);
    if (ep == p) return false;
    p = ep;
    return true;
  }

  void skip_value() {
    skip_ws();
    if (p >= end) return;
    char c = *p;
    if (c == '"') {
      ++p;
      while (p < end) {
        if (*p == '\\') { p += 2; continue; }
        if (*p == '"') { ++p; return; }
        ++p;
      }
    } else if (c == '{' || c == '[') {
      char open = c, close = (c == '{') ? '}' : ']';
      int depth = 1;
      ++p;
      while (p < end && depth > 0) {
        char ch = *p++;
        if (ch == '"') {
          while (p < end) {
            if (*p == '\\') { p += 2; continue; }
            if (*p == '"') { ++p; break; }
            ++p;
          }
        } else if (ch == open) ++depth;
        else if (ch == close) --depth;
      }
    } else {
      while (p < end && *p != ',' && *p != '}' && *p != ']' && *p != ' ' && *p != '\n' && *p != '\r' && *p != '\t') ++p;
    }
  }

  // Parse string OR first string of an array of strings
  bool parse_string_or_first(std::string& out) {
    skip_ws();
    if (p >= end) return false;
    if (*p == '"') return parse_string(out);
    if (*p == '[') {
      ++p;
      skip_ws();
      bool ok = false;
      if (p < end && *p == '"') ok = parse_string(out);
      // skip rest of array
      int depth = 1;
      while (p < end && depth > 0) {
        char ch = *p++;
        if (ch == '"') {
          while (p < end) {
            if (*p == '\\') { p += 2; continue; }
            if (*p == '"') { ++p; break; }
            ++p;
          }
        } else if (ch == '[') ++depth;
        else if (ch == ']') --depth;
      }
      return ok;
    }
    skip_value();
    return false;
  }
};

struct ParsedPlace {
  std::string address_type;
  std::string name;
  std::string name_en;
  std::string housenumber;
  std::string addr_street;
  std::string addr_city;
  std::string addr_city_en;
  std::string addr_suburb;
  std::string addr_district;
  std::string addr_county;
  std::string addr_state;
  std::string addr_state_en;
  std::string postcode;
  std::string country_code;
  double importance = 0.0;
  double lon = 0.0;
  double lat = 0.0;
  bool has_centroid = false;
};

static bool parse_place_object(JsonScanner& js, ParsedPlace& pl) {
  js.skip_ws();
  if (js.p >= js.end || *js.p != '{') return false;
  ++js.p;
  std::string key, val;
  while (js.p < js.end) {
    js.skip_ws();
    if (js.p >= js.end) return false;
    if (*js.p == '}') { ++js.p; return true; }
    if (*js.p == ',') { ++js.p; continue; }
    if (!js.parse_string(key)) return false;
    js.skip_ws();
    if (js.p < js.end && *js.p == ':') ++js.p;
    js.skip_ws();

    if (key == "address_type") {
      js.parse_string(pl.address_type);
    } else if (key == "housenumber") {
      js.parse_string(pl.housenumber);
    } else if (key == "postcode") {
      js.parse_string(pl.postcode);
    } else if (key == "country_code") {
      js.parse_string(pl.country_code);
    } else if (key == "importance") {
      js.parse_number(pl.importance);
    } else if (key == "centroid") {
      if (js.p < js.end && *js.p == '[') {
        ++js.p;
        bool ok1 = js.parse_number(pl.lon);
        js.skip_ws();
        if (js.p < js.end && *js.p == ',') ++js.p;
        bool ok2 = js.parse_number(pl.lat);
        js.skip_ws();
        while (js.p < js.end && *js.p != ']') ++js.p;
        if (js.p < js.end) ++js.p;
        pl.has_centroid = ok1 && ok2;
      } else {
        js.skip_value();
      }
    } else if (key == "name") {
      if (js.p < js.end && *js.p == '{') {
        ++js.p;
        std::string nk;
        while (js.p < js.end) {
          js.skip_ws();
          if (js.p >= js.end) break;
          if (*js.p == '}') { ++js.p; break; }
          if (*js.p == ',') { ++js.p; continue; }
          if (!js.parse_string(nk)) break;
          js.skip_ws();
          if (js.p < js.end && *js.p == ':') ++js.p;
          if (nk == "name") js.parse_string_or_first(pl.name);
          else if (nk == "name:en") js.parse_string_or_first(pl.name_en);
          else js.skip_value();
        }
      } else {
        js.skip_value();
      }
    } else if (key == "address") {
      if (js.p < js.end && *js.p == '{') {
        ++js.p;
        std::string ak;
        while (js.p < js.end) {
          js.skip_ws();
          if (js.p >= js.end) break;
          if (*js.p == '}') { ++js.p; break; }
          if (*js.p == ',') { ++js.p; continue; }
          if (!js.parse_string(ak)) break;
          js.skip_ws();
          if (js.p < js.end && *js.p == ':') ++js.p;
          if (ak == "street") js.parse_string_or_first(pl.addr_street);
          else if (ak == "city") js.parse_string_or_first(pl.addr_city);
          else if (ak == "city:en") js.parse_string_or_first(pl.addr_city_en);
          else if (ak == "suburb") js.parse_string_or_first(pl.addr_suburb);
          else if (ak == "district") js.parse_string_or_first(pl.addr_district);
          else if (ak == "county") js.parse_string_or_first(pl.addr_county);
          else if (ak == "state") js.parse_string_or_first(pl.addr_state);
          else if (ak == "state:en") js.parse_string_or_first(pl.addr_state_en);
          else js.skip_value();
        }
      } else {
        js.skip_value();
      }
    } else {
      js.skip_value();
    }
  }
  return false;
}

// ===================== Temp Record Structures =====================
struct Locality {
  std::string cc;
  std::string state;
  std::string city;
};

struct ShardRec {
  std::string key;         // street_norm \x01 cc \x01 admin1_norm \x01 city_norm
  std::string street_norm;
  std::string street_disp;
  std::string postcode;
  uint32_t locality_id = 0;
  int32_t lat_e5 = 0;
  int32_t lon_e5 = 0;
  uint8_t importance = 0;
  uint8_t is_house = 0;
  uint32_t house_num = 0;
  std::string house_suf;
};

struct HouseRec {
  uint32_t num = 0;
  std::string suf;
  int32_t lat_e5 = 0;
  int32_t lon_e5 = 0;
};

struct StreetGroup {
  std::string key;
  std::string street_norm;
  std::string street_disp;
  std::string postcode;
  uint32_t locality_id = 0;
  int32_t lat_e5 = 0;
  int32_t lon_e5 = 0;
  uint8_t importance = 0;
  bool has_street_centroid = false;
  std::vector<HouseRec> houses;
};

struct PostcodeRec {
  std::string key;      // pc_norm \x01 cc
  std::string display;
  uint32_t locality_id = 0;
  int32_t lat_e5 = 0;
  int32_t lon_e5 = 0;
};

struct DirEntry {
  std::string first_key;
  uint64_t offset = 0;
  uint32_t length = 0;
};

// Write/read ShardRec to temp shard file
static void write_shard_rec(FILE* f, const ShardRec& r) {
  auto wr_u8 = [&](uint8_t v) { std::fwrite(&v, 1, 1, f); };
  auto wr_u32 = [&](uint32_t v) { std::fwrite(&v, 4, 1, f); };
  auto wr_i32 = [&](int32_t v) { std::fwrite(&v, 4, 1, f); };
  auto wr_str = [&](const std::string& s) {
    uint8_t n = static_cast<uint8_t>(std::min<size_t>(s.size(), 255));
    wr_u8(n);
    if (n) std::fwrite(s.data(), 1, n, f);
  };
  wr_str(r.key);
  wr_str(r.street_norm);
  wr_str(r.street_disp);
  wr_str(r.postcode);
  wr_u32(r.locality_id);
  wr_i32(r.lat_e5);
  wr_i32(r.lon_e5);
  wr_u8(r.importance);
  wr_u8(r.is_house);
  if (r.is_house) {
    wr_u32(r.house_num);
    wr_str(r.house_suf);
  }
}

static bool read_shard_rec(FILE* f, ShardRec& r) {
  auto rd_u8 = [&](uint8_t& v) { return std::fread(&v, 1, 1, f) == 1; };
  auto rd_u32 = [&](uint32_t& v) { return std::fread(&v, 4, 1, f) == 1; };
  auto rd_i32 = [&](int32_t& v) { return std::fread(&v, 4, 1, f) == 1; };
  auto rd_str = [&](std::string& s) {
    uint8_t n = 0;
    if (!rd_u8(n)) return false;
    s.resize(n);
    return n == 0 || std::fread(s.data(), 1, n, f) == n;
  };
  if (!rd_str(r.key)) return false;
  if (!rd_str(r.street_norm)) return false;
  if (!rd_str(r.street_disp)) return false;
  if (!rd_str(r.postcode)) return false;
  if (!rd_u32(r.locality_id)) return false;
  if (!rd_i32(r.lat_e5)) return false;
  if (!rd_i32(r.lon_e5)) return false;
  if (!rd_u8(r.importance)) return false;
  if (!rd_u8(r.is_house)) return false;
  if (r.is_house) {
    if (!rd_u32(r.house_num)) return false;
    if (!rd_str(r.house_suf)) return false;
  } else {
    r.house_num = 0;
    r.house_suf.clear();
  }
  return true;
}

static void serialize_group(std::vector<uint8_t>& buf, const StreetGroup& g, bool include_houses) {
  put_str8(buf, g.key);
  put_str8(buf, g.street_disp);
  put_u32(buf, g.locality_id);
  put_str8(buf, g.postcode);
  put_i32(buf, g.lat_e5);
  put_i32(buf, g.lon_e5);
  put_u8(buf, g.importance);
  if (!include_houses || g.houses.empty()) {
    put_uvarint(buf, 0);
    return;
  }
  put_uvarint(buf, g.houses.size());
  uint32_t prev_num = 0;
  int32_t prev_lat = g.lat_e5;
  int32_t prev_lon = g.lon_e5;
  for (const auto& h : g.houses) {
    uint32_t dnum = h.num - prev_num;
    put_uvarint(buf, dnum);
    put_str8(buf, h.suf);
    put_svarint(buf, static_cast<int64_t>(h.lat_e5) - prev_lat);
    put_svarint(buf, static_cast<int64_t>(h.lon_e5) - prev_lon);
    prev_num = h.num;
    prev_lat = h.lat_e5;
    prev_lon = h.lon_e5;
  }
}

static std::vector<uint8_t> build_dir_page(uint8_t level, const std::vector<DirEntry>& entries, size_t start,
                                           size_t count) {
  std::vector<uint8_t> raw;
  raw.reserve(count * 40 + 8);
  put_u8(raw, level);
  put_u32(raw, static_cast<uint32_t>(count));
  for (size_t i = 0; i < count; ++i) {
    const auto& e = entries[start + i];
    put_str8(raw, e.first_key);
    put_u64(raw, e.offset);
    put_u32(raw, e.length);
  }
  return deflate_raw(raw.data(), raw.size(), 6);
}

static std::pair<uint64_t, uint64_t> write_two_level_dir(FILE* out, const std::vector<DirEntry>& data_entries) {
  const size_t kLeafTargetBytes = 24 * 1024;
  std::vector<DirEntry> leaf_entries;
  size_t i = 0;
  while (i < data_entries.size()) {
    size_t j = i;
    size_t est = 5;
    while (j < data_entries.size() && (j == i || est < kLeafTargetBytes)) {
      est += 1 + data_entries[j].first_key.size() + 12;
      ++j;
    }
    auto comp = build_dir_page(0, data_entries, i, j - i);
    uint64_t off = static_cast<uint64_t>(std::ftell(out));
    std::fwrite(comp.data(), 1, comp.size(), out);
    leaf_entries.push_back({data_entries[i].first_key, off, static_cast<uint32_t>(comp.size())});
    i = j;
  }
  auto root_comp = build_dir_page(1, leaf_entries, 0, leaf_entries.size());
  uint64_t root_off = static_cast<uint64_t>(std::ftell(out));
  std::fwrite(root_comp.data(), 1, root_comp.size(), out);
  return {root_off, static_cast<uint64_t>(root_comp.size())};
}

// ===================== Main =====================
int main(int argc, char** argv) {
  std::string out_path = "addresses.bin";
  std::string tmp_dir = "/tmp/g3_addr_tmp";
  int threads = static_cast<int>(std::max<unsigned>(1, std::thread::hardware_concurrency()));

  for (int i = 1; i < argc; ++i) {
    std::string a = argv[i];
    if (a == "--out" && i + 1 < argc) out_path = argv[++i];
    else if (a == "--tmp" && i + 1 < argc) tmp_dir = argv[++i];
    else if (a == "--threads" && i + 1 < argc) threads = std::max(1, std::atoi(argv[++i]));
  }

  fs::create_directories(tmp_dir);
  std::cerr << "[G3AD] Streaming Photon JSONL from stdin -> " << out_path
            << " (tmp=" << tmp_dir << ", threads=" << threads << ")\n";

  // Open 256 temp shard files + postcode temp file
  std::vector<FILE*> shards(256, nullptr);
  std::vector<std::string> shard_paths(256);
  for (int b = 0; b < 256; ++b) {
    char name[64];
    std::snprintf(name, sizeof(name), "shard_%03d.bin", b);
    shard_paths[b] = (fs::path(tmp_dir) / name).string();
    shards[b] = std::fopen(shard_paths[b].c_str(), "wb");
    if (!shards[b]) {
      std::cerr << "Failed to open shard " << shard_paths[b] << "\n";
      return 1;
    }
  }

  std::vector<Locality> localities;
  std::unordered_map<std::string, uint32_t> loc_map;
  auto get_locality = [&](const std::string& cc, const std::string& state, const std::string& city) -> uint32_t {
    std::string k = cc + '\x01' + normalize_place(state) + '\x01' + normalize_place(city);
    auto it = loc_map.find(k);
    if (it != loc_map.end()) return it->second;
    uint32_t id = static_cast<uint32_t>(localities.size());
    loc_map.emplace(std::move(k), id);
    localities.push_back({cc, state.substr(0, 64), city.substr(0, 64)});
    return id;
  };

  // Dedupe postcodes in-memory (<= ~3M worldwide)
  std::unordered_map<std::string, PostcodeRec> postcode_map;

  uint64_t lines_read = 0;
  uint64_t street_recs = 0;
  uint64_t house_recs = 0;

  std::ios::sync_with_stdio(false);
  std::cin.tie(nullptr);
  std::string line;
  line.reserve(65536);

  while (std::getline(std::cin, line)) {
    ++lines_read;
    if ((lines_read & 0x3FFFF) == 0) {
      std::cerr << "[Pass 1] lines=" << lines_read << " streets=" << street_recs
                << " houses=" << house_recs << " localities=" << localities.size()
                << " postcodes=" << postcode_map.size() << "\n";
    }
    if (line.find("\"Place\"") == std::string::npos) continue;
    size_t cpos = line.find("\"content\"");
    if (cpos == std::string::npos) continue;
    size_t arr = line.find('[', cpos);
    if (arr == std::string::npos) continue;

    JsonScanner js{line.data() + arr + 1, line.data() + line.size()};
    while (js.p < js.end) {
      js.skip_ws();
      if (js.p >= js.end || *js.p == ']') break;
      if (*js.p == ',') { ++js.p; continue; }
      if (*js.p != '{') break;

      ParsedPlace pl;
      if (!parse_place_object(js, pl)) break;
      if (!pl.has_centroid) continue;

      int32_t lat_e5 = static_cast<int32_t>(std::llround(pl.lat * 100000.0));
      int32_t lon_e5 = static_cast<int32_t>(std::llround(pl.lon * 100000.0));
      if (lat_e5 < -9000000 || lat_e5 > 9000000 || lon_e5 < -18000000 || lon_e5 > 18000000) continue;

      std::string cc = fold_utf8_lower(pl.country_code);
      if (cc.size() > 2) cc.resize(2);

      const std::string& city_disp = !pl.addr_city.empty() ? pl.addr_city
                                   : !pl.addr_city_en.empty() ? pl.addr_city_en
                                   : !pl.addr_suburb.empty() ? pl.addr_suburb
                                   : !pl.addr_district.empty() ? pl.addr_district
                                   : pl.addr_county;
      const std::string& state_disp = !pl.addr_state.empty() ? pl.addr_state
                                    : !pl.addr_state_en.empty() ? pl.addr_state_en
                                    : pl.addr_county;

      uint32_t loc_id = get_locality(cc, state_disp, city_disp);

      // Record postcode if present
      if (!pl.postcode.empty()) {
        std::string pc_norm = normalize_postcode(pl.postcode);
        if (pc_norm.size() >= 3) {
          std::string pk = pc_norm + '\x01' + cc;
          if (postcode_map.find(pk) == postcode_map.end()) {
            postcode_map.emplace(pk, PostcodeRec{pk, pl.postcode.substr(0, 20), loc_id, lat_e5, lon_e5});
          }
        }
      }

      uint8_t imp = static_cast<uint8_t>(std::max(0.0, std::min(1.0, pl.importance)) * 255.0);
      std::string admin1_norm = normalize_place(state_disp);
      std::string city_norm = normalize_place(city_disp);

      // Case 1: House number record (regardless of address_type)
      if (!pl.housenumber.empty()) {
        const std::string& st_raw = !pl.addr_street.empty() ? pl.addr_street
                                  : (pl.address_type == "house" ? pl.name : std::string());
        if (!st_raw.empty()) {
          std::string st_norm = normalize_street(st_raw);
          if (!st_norm.empty()) {
            ShardRec r;
            r.street_norm = st_norm;
            r.key = st_norm + '\x01' + cc + '\x01' + admin1_norm + '\x01' + city_norm;
            r.street_disp = st_raw.substr(0, 120);
            r.postcode = pl.postcode.substr(0, 20);
            r.locality_id = loc_id;
            r.lat_e5 = lat_e5;
            r.lon_e5 = lon_e5;
            r.importance = imp;
            r.is_house = 1;
            parse_housenumber(pl.housenumber, r.house_num, r.house_suf);
            write_shard_rec(shards[street_shard_bucket(st_norm)], r);
            ++house_recs;
          }
        }
      }

      // Case 2: Named street record
      if (pl.address_type == "street") {
        const std::string& st_raw = !pl.name.empty() ? pl.name : pl.name_en;
        if (!st_raw.empty()) {
          std::string st_norm = normalize_street(st_raw);
          if (!st_norm.empty()) {
            ShardRec r;
            r.street_norm = st_norm;
            r.key = st_norm + '\x01' + cc + '\x01' + admin1_norm + '\x01' + city_norm;
            r.street_disp = st_raw.substr(0, 120);
            r.postcode = pl.postcode.substr(0, 20);
            r.locality_id = loc_id;
            r.lat_e5 = lat_e5;
            r.lon_e5 = lon_e5;
            r.importance = imp;
            r.is_house = 0;
            write_shard_rec(shards[street_shard_bucket(st_norm)], r);
            ++street_recs;
          }
        }
      }
    }
  }

  for (FILE* f : shards) std::fclose(f);
  std::cerr << "[Pass 1 DONE] lines=" << lines_read << " streets=" << street_recs
            << " houses=" << house_recs << " localities=" << localities.size()
            << " postcodes=" << postcode_map.size() << "\n";

  // Open output addresses.bin
  FILE* out = std::fopen(out_path.c_str(), "wb");
  if (!out) {
    std::cerr << "Failed to open output " << out_path << "\n";
    return 1;
  }
  uint8_t header_placeholder[64] = {0};
  std::fwrite(header_placeholder, 1, 64, out);

  // ---- Section 1: Locality blocks (256 localities per deflate-raw block) + LocalityDir ----
  std::vector<std::pair<uint64_t, uint32_t>> loc_dir;
  for (size_t i = 0; i < localities.size(); i += 256) {
    size_t cnt = std::min<size_t>(256, localities.size() - i);
    std::vector<uint8_t> raw;
    raw.reserve(cnt * 32 + 4);
    put_u16(raw, static_cast<uint16_t>(cnt));
    for (size_t k = 0; k < cnt; ++k) {
      const auto& l = localities[i + k];
      put_str8(raw, l.cc);
      put_str8(raw, l.state);
      put_str8(raw, l.city);
    }
    auto comp = deflate_raw(raw.data(), raw.size(), 6);
    uint64_t off = static_cast<uint64_t>(std::ftell(out));
    std::fwrite(comp.data(), 1, comp.size(), out);
    loc_dir.push_back({off, static_cast<uint32_t>(comp.size())});
  }
  uint64_t locality_dir_off = static_cast<uint64_t>(std::ftell(out));
  {
    std::vector<uint8_t> ldb;
    ldb.reserve(4 + loc_dir.size() * 12);
    put_u32(ldb, static_cast<uint32_t>(loc_dir.size()));
    for (auto& [off, len] : loc_dir) {
      put_u64(ldb, off);
      put_u32(ldb, len);
    }
    std::fwrite(ldb.data(), 1, ldb.size(), out);
  }
  uint64_t locality_dir_len = static_cast<uint64_t>(std::ftell(out)) - locality_dir_off;
  loc_map.clear();

  // ---- Section 2: StreetData blocks (sorted shard by shard, compressed in parallel) ----
  const size_t kStreetBlockTarget = 36 * 1024;
  std::vector<DirEntry> street_block_entries;
  uint32_t total_street_groups = 0;

  struct RawBlock {
    std::string first_key;
    std::vector<uint8_t> raw;
    std::vector<uint8_t> comp;
  };

  for (int b = 0; b < 256; ++b) {
    FILE* sf = std::fopen(shard_paths[b].c_str(), "rb");
    if (!sf) continue;
    std::vector<ShardRec> recs;
    ShardRec tmp;
    while (read_shard_rec(sf, tmp)) recs.push_back(std::move(tmp));
    std::fclose(sf);
    fs::remove(shard_paths[b]);
    if (recs.empty()) continue;

    std::sort(recs.begin(), recs.end(), [](const ShardRec& a, const ShardRec& b) {
      if (a.key != b.key) return a.key < b.key;
      if (a.is_house != b.is_house) return a.is_house < b.is_house;
      if (a.house_num != b.house_num) return a.house_num < b.house_num;
      return a.house_suf < b.house_suf;
    });

    // Group by key
    std::vector<StreetGroup> groups;
    for (const auto& r : recs) {
      if (groups.empty() || groups.back().key != r.key) {
        StreetGroup g;
        g.key = r.key;
        g.street_norm = r.street_norm;
        g.street_disp = r.street_disp;
        g.postcode = r.postcode;
        g.locality_id = r.locality_id;
        g.lat_e5 = r.lat_e5;
        g.lon_e5 = r.lon_e5;
        g.importance = r.importance;
        g.has_street_centroid = !r.is_house;
        groups.push_back(std::move(g));
      }
      auto& g = groups.back();
      if (r.importance > g.importance) g.importance = r.importance;
      if (g.postcode.empty() && !r.postcode.empty()) g.postcode = r.postcode;
      if (!r.is_house && !g.has_street_centroid) {
        g.lat_e5 = r.lat_e5;
        g.lon_e5 = r.lon_e5;
        g.has_street_centroid = true;
      }
      if (r.is_house) {
        if (g.houses.empty() || g.houses.back().num != r.house_num || g.houses.back().suf != r.house_suf) {
          g.houses.push_back({r.house_num, r.house_suf, r.lat_e5, r.lon_e5});
        }
      }
    }
    recs.clear();
    recs.shrink_to_fit();
    total_street_groups += static_cast<uint32_t>(groups.size());

    // Build blocks, prepending top-128 summary block for any street_norm with > 64 groups
    std::vector<RawBlock> blocks;
    std::vector<uint8_t> cur_raw;
    std::string cur_first_key;
    uint16_t cur_count = 0;

    auto flush_block = [&]() {
      if (cur_count == 0) return;
      cur_raw[1] = cur_count & 0xFF;
      cur_raw[2] = (cur_count >> 8) & 0xFF;
      blocks.push_back({cur_first_key, std::move(cur_raw), {}});
      cur_raw.clear();
      cur_first_key.clear();
      cur_count = 0;
    };

    size_t gi = 0;
    while (gi < groups.size()) {
      // Find span of identical street_norm
      size_t gj = gi + 1;
      while (gj < groups.size() && groups[gj].street_norm == groups[gi].street_norm) ++gj;

      // If common street (> 48 groups), emit dedicated summary block keyed at street_norm + "\x00"
      if (gj - gi > 48) {
        flush_block();
        std::vector<size_t> idxs(gj - gi);
        for (size_t k = 0; k < idxs.size(); ++k) idxs[k] = gi + k;
        size_t top_n = std::min<size_t>(128, idxs.size());
        std::partial_sort(idxs.begin(), idxs.begin() + top_n, idxs.end(),
                          [&](size_t a, size_t b) { return groups[a].importance > groups[b].importance; });
        std::vector<uint8_t> sraw;
        sraw.reserve(top_n * 48 + 4);
        put_u8(sraw, 1); // block_kind = 1 (summary)
        put_u16(sraw, static_cast<uint16_t>(top_n));
        for (size_t k = 0; k < top_n; ++k) {
          serialize_group(sraw, groups[idxs[k]], false);
        }
        blocks.push_back({groups[gi].street_norm + '\x00', std::move(sraw), {}});
      }

      for (size_t k = gi; k < gj; ++k) {
        std::vector<uint8_t> gbuf;
        serialize_group(gbuf, groups[k], true);
        if (cur_count > 0 && (cur_raw.size() + gbuf.size() > kStreetBlockTarget || cur_count >= 4000)) {
          flush_block();
        }
        if (cur_count == 0) {
          cur_raw.reserve(kStreetBlockTarget + 1024);
          put_u8(cur_raw, 0); // block_kind = 0 (normal)
          put_u16(cur_raw, 0); // count placeholder
          cur_first_key = groups[k].key;
        }
        cur_raw.insert(cur_raw.end(), gbuf.begin(), gbuf.end());
        ++cur_count;
      }
      gi = gj;
    }
    flush_block();

    // Parallel deflate-raw compression across threads
    std::atomic<size_t> next_blk{0};
    int nt = std::min<int>(threads, static_cast<int>(blocks.size()));
    std::vector<std::thread> pool;
    for (int t = 0; t < nt; ++t) {
      pool.emplace_back([&]() {
        while (true) {
          size_t idx = next_blk.fetch_add(1);
          if (idx >= blocks.size()) break;
          blocks[idx].comp = deflate_raw(blocks[idx].raw.data(), blocks[idx].raw.size(), 6);
          blocks[idx].raw.clear();
          blocks[idx].raw.shrink_to_fit();
        }
      });
    }
    for (auto& th : pool) th.join();

    for (const auto& blk : blocks) {
      uint64_t off = static_cast<uint64_t>(std::ftell(out));
      std::fwrite(blk.comp.data(), 1, blk.comp.size(), out);
      street_block_entries.push_back({blk.first_key, off, static_cast<uint32_t>(blk.comp.size())});
    }
  }

  auto [street_root_off, street_root_len] = write_two_level_dir(out, street_block_entries);

  // ---- Section 3: PostcodeData blocks + 2-level directory ----
  std::vector<PostcodeRec> pcs;
  pcs.reserve(postcode_map.size());
  for (auto& kv : postcode_map) pcs.push_back(std::move(kv.second));
  postcode_map.clear();
  std::sort(pcs.begin(), pcs.end(), [](const PostcodeRec& a, const PostcodeRec& b) { return a.key < b.key; });

  std::vector<DirEntry> pc_block_entries;
  const size_t kPcBlockTarget = 24 * 1024;
  size_t pi = 0;
  while (pi < pcs.size()) {
    std::vector<uint8_t> raw;
    raw.reserve(kPcBlockTarget + 512);
    put_u16(raw, 0);
    size_t pj = pi;
    while (pj < pcs.size() && (pj == pi || raw.size() < kPcBlockTarget) && (pj - pi) < 4000) {
      put_str8(raw, pcs[pj].key);
      put_str8(raw, pcs[pj].display);
      put_u32(raw, pcs[pj].locality_id);
      put_i32(raw, pcs[pj].lat_e5);
      put_i32(raw, pcs[pj].lon_e5);
      ++pj;
    }
    uint16_t cnt = static_cast<uint16_t>(pj - pi);
    raw[0] = cnt & 0xFF;
    raw[1] = (cnt >> 8) & 0xFF;
    auto comp = deflate_raw(raw.data(), raw.size(), 6);
    uint64_t off = static_cast<uint64_t>(std::ftell(out));
    std::fwrite(comp.data(), 1, comp.size(), out);
    pc_block_entries.push_back({pcs[pi].key, off, static_cast<uint32_t>(comp.size())});
    pi = pj;
  }
  auto [pc_root_off, pc_root_len] = write_two_level_dir(out, pc_block_entries);

  uint64_t final_size = static_cast<uint64_t>(std::ftell(out));

  // ---- Write final 64-byte Header ----
  std::vector<uint8_t> hdr;
  hdr.reserve(64);
  hdr.insert(hdr.end(), {'G', '3', 'A', 'D'});
  put_u16(hdr, 1); // version
  put_u16(hdr, 0); // flags
  put_u64(hdr, locality_dir_off);
  put_u64(hdr, locality_dir_len);
  put_u64(hdr, street_root_off);
  put_u64(hdr, street_root_len);
  put_u64(hdr, pc_root_off);
  put_u64(hdr, pc_root_len);
  put_u32(hdr, total_street_groups);
  put_u32(hdr, static_cast<uint32_t>(localities.size()));
  std::fseek(out, 0, SEEK_SET);
  std::fwrite(hdr.data(), 1, 64, out);
  std::fclose(out);

  std::error_code ec;
  fs::remove_all(tmp_dir, ec);

  std::cerr << "[G3AD DONE] file=" << out_path << " bytes=" << final_size
            << " street_groups=" << total_street_groups
            << " houses=" << house_recs
            << " postcodes=" << pcs.size()
            << " localities=" << localities.size()
            << " street_blocks=" << street_block_entries.size() << "\n";
  return 0;
}
