#include "iso_bluray.hpp"

#include <algorithm>
#include <cctype>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <set>
#include <sstream>

extern "C" {
#include <libavutil/dict.h>
#include <libavutil/mem.h>
}

namespace dongwen {

namespace {

uint16_t rd_le16(const uint8_t* p) {
  return static_cast<uint16_t>(p[0]) | (static_cast<uint16_t>(p[1]) << 8);
}

uint32_t rd_le32(const uint8_t* p) {
  return static_cast<uint32_t>(p[0]) |
         (static_cast<uint32_t>(p[1]) << 8) |
         (static_cast<uint32_t>(p[2]) << 16) |
         (static_cast<uint32_t>(p[3]) << 24);
}

uint64_t rd_le64(const uint8_t* p) {
  return static_cast<uint64_t>(rd_le32(p)) |
         (static_cast<uint64_t>(rd_le32(p + 4)) << 32);
}

uint16_t rd_be16(const uint8_t* p) {
  return (static_cast<uint16_t>(p[0]) << 8) | static_cast<uint16_t>(p[1]);
}

uint32_t rd_be32(const uint8_t* p) {
  return (static_cast<uint32_t>(p[0]) << 24) |
         (static_cast<uint32_t>(p[1]) << 16) |
         (static_cast<uint32_t>(p[2]) << 8) |
         static_cast<uint32_t>(p[3]);
}

std::string to_upper_ascii(std::string s) {
  for (char& c : s) {
    if (c >= 'a' && c <= 'z') c = static_cast<char>(c - 'a' + 'A');
  }
  return s;
}

bool iequals(const std::string& a, const std::string& b) {
  if (a.size() != b.size()) return false;
  for (size_t i = 0; i < a.size(); ++i) {
    if (std::toupper(static_cast<unsigned char>(a[i])) !=
        std::toupper(static_cast<unsigned char>(b[i]))) {
      return false;
    }
  }
  return true;
}

bool ends_with_ci(const std::string& s, const std::string& suffix) {
  if (s.size() < suffix.size()) return false;
  return iequals(s.substr(s.size() - suffix.size()), suffix);
}

void append_utf8(std::string* out, uint32_t cp) {
  if (cp <= 0x7Fu) {
    out->push_back(static_cast<char>(cp));
  } else if (cp <= 0x7FFu) {
    out->push_back(static_cast<char>(0xC0u | (cp >> 6)));
    out->push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
  } else if (cp <= 0xFFFFu) {
    out->push_back(static_cast<char>(0xE0u | (cp >> 12)));
    out->push_back(static_cast<char>(0x80u | ((cp >> 6) & 0x3Fu)));
    out->push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
  } else {
    out->push_back('?');
  }
}

std::string decode_osta_cs0(const uint8_t* data, size_t len) {
  if (!data || len == 0) return {};
  const uint8_t comp_id = data[0];
  std::string out;
  if (comp_id == 8 || comp_id == 254) {
    for (size_t i = 1; i < len; ++i) {
      if (data[i] != 0) append_utf8(&out, data[i]);
    }
  } else if (comp_id == 16 || comp_id == 255) {
    for (size_t i = 1; i + 1 < len; i += 2) {
      const uint16_t ch = rd_be16(data + i);
      if (ch != 0) append_utf8(&out, ch);
    }
  } else {
    // Fallback raw ASCII
    for (size_t i = 0; i < len; ++i) {
      if (data[i] != 0) out.push_back(static_cast<char>(data[i]));
    }
  }
  return out;
}

std::string decode_utf16be(const uint8_t* data, size_t len) {
  std::string out;
  for (size_t i = 0; i + 1 < len; i += 2) {
    const uint16_t ch = rd_be16(data + i);
    if (ch != 0) append_utf8(&out, ch);
  }
  return out;
}

std::string format_hms(int64_t duration_us) {
  const int64_t total_sec = std::max<int64_t>(0, duration_us / 1000000LL);
  const int64_t h = total_sec / 3600;
  const int64_t m = (total_sec % 3600) / 60;
  const int64_t s = total_sec % 60;
  char buf[32]{};
  if (h > 0) {
    std::snprintf(buf, sizeof(buf), "%02lld:%02lld:%02lld",
                  static_cast<long long>(h),
                  static_cast<long long>(m),
                  static_cast<long long>(s));
  } else {
    std::snprintf(buf, sizeof(buf), "%02lld:%02lld",
                  static_cast<long long>(m),
                  static_cast<long long>(s));
  }
  return std::string(buf);
}

struct VirtualExtentSpan {
  uint64_t virtual_start = 0;
  uint64_t iso_offset = 0;
  uint64_t length = 0;
};

struct TitleStreamState {
  IsoBlurayDisc* disc = nullptr;
  std::vector<VirtualExtentSpan> spans;
  uint64_t total_bytes = 0;
  uint64_t pos = 0;

  // 256KB sequential stream read-ahead window to coalesce HTTP/disk reads
  static constexpr size_t kAheadCap = 256 * 1024;
  std::vector<uint8_t> ahead_buf;
  uint64_t ahead_start = 0;
  size_t ahead_len = 0;

  int read_raw(uint64_t vpos, uint8_t* dst, size_t len) {
    if (vpos >= total_bytes || len == 0) return AVERROR_EOF;
    const uint64_t clamp_len = std::min<uint64_t>(len, total_bytes - vpos);

    // Binary search virtual span
    auto it = std::upper_bound(
        spans.begin(), spans.end(), vpos,
        [](uint64_t value, const VirtualExtentSpan& s) { return value < s.virtual_start; });
    if (it == spans.begin()) return AVERROR_EOF;
    --it;

    size_t copied = 0;
    uint64_t cur_v = vpos;
    while (copied < clamp_len && it != spans.end()) {
      if (cur_v < it->virtual_start || cur_v >= it->virtual_start + it->length) {
        ++it;
        continue;
      }
      const uint64_t in_span_off = cur_v - it->virtual_start;
      const uint64_t avail_in_span = it->length - in_span_off;
      const size_t chunk = static_cast<size_t>(
          std::min<uint64_t>(clamp_len - copied, avail_in_span));
      const int64_t got = disc->read_at(it->iso_offset + in_span_off, dst + copied, chunk);
      if (got <= 0) break;
      copied += static_cast<size_t>(got);
      cur_v += static_cast<uint64_t>(got);
      if (static_cast<size_t>(got) < chunk) break;
      if (cur_v >= it->virtual_start + it->length) ++it;
    }
    return copied > 0 ? static_cast<int>(copied) : AVERROR_EOF;
  }

  static int avio_read_cb(void* opaque, uint8_t* buf, int buf_size) {
    auto* st = static_cast<TitleStreamState*>(opaque);
    if (!st || !st->disc || buf_size <= 0) return AVERROR_EOF;
    if (st->pos >= st->total_bytes) return AVERROR_EOF;

    size_t want = static_cast<size_t>(
        std::min<uint64_t>(static_cast<uint64_t>(buf_size), st->total_bytes - st->pos));
    size_t out_done = 0;

    while (out_done < want) {
      const uint64_t cur = st->pos;
      if (st->ahead_len > 0 && cur >= st->ahead_start &&
          cur < st->ahead_start + st->ahead_len) {
        const size_t off = static_cast<size_t>(cur - st->ahead_start);
        const size_t take = std::min(want - out_done, st->ahead_len - off);
        std::memcpy(buf + out_done, st->ahead_buf.data() + off, take);
        st->pos += take;
        out_done += take;
        continue;
      }

      // Refill sequential read-ahead buffer
      if (st->ahead_buf.size() != kAheadCap) {
        st->ahead_buf.resize(kAheadCap);
      }
      const int got = st->read_raw(cur, st->ahead_buf.data(), kAheadCap);
      if (got <= 0) {
        return out_done > 0 ? static_cast<int>(out_done) : AVERROR_EOF;
      }
      st->ahead_start = cur;
      st->ahead_len = static_cast<size_t>(got);
    }
    return static_cast<int>(out_done);
  }

  static int64_t avio_seek_cb(void* opaque, int64_t offset, int whence) {
    auto* st = static_cast<TitleStreamState*>(opaque);
    if (!st) return -1;
    if (whence == AVSEEK_SIZE) {
      return static_cast<int64_t>(st->total_bytes);
    }
    const int base_whence = whence & ~AVSEEK_FORCE;
    int64_t target = -1;
    if (base_whence == SEEK_SET) {
      target = offset;
    } else if (base_whence == SEEK_CUR) {
      target = static_cast<int64_t>(st->pos) + offset;
    } else if (base_whence == SEEK_END) {
      target = static_cast<int64_t>(st->total_bytes) + offset;
    }
    if (target < 0) return -1;
    if (static_cast<uint64_t>(target) > st->total_bytes) {
      target = static_cast<int64_t>(st->total_bytes);
    }
    st->pos = static_cast<uint64_t>(target);
    return target;
  }
};

}  // namespace

bool is_iso_media_uri(const char* uri) {
  if (!uri || uri[0] == '\0') return false;
  std::string s(uri);
  const size_t q = s.find_first_of("?#");
  if (q != std::string::npos) s.resize(q);
  return ends_with_ci(s, ".iso");
}

IsoBlurayDisc::~IsoBlurayDisc() { close(); }

void IsoBlurayDisc::close() {
  std::lock_guard<std::mutex> lock(io_mu_);
  if (io_) {
    avio_closep(&io_);
  }
  iso_size_ = 0;
  io_pos_ = 0;
  cache_.clear();
  udf_phys_parts_.clear();
  udf_part_maps_.clear();
  titles_.clear();
}

int64_t IsoBlurayDisc::read_uncached_locked(uint64_t offset, uint8_t* dst, size_t len) {
  if (!io_ || offset >= iso_size_ || len == 0) return 0;
  const size_t clamp_len = static_cast<size_t>(std::min<uint64_t>(len, iso_size_ - offset));
  if (io_pos_ != offset) {
    const int64_t sk = avio_seek(io_, static_cast<int64_t>(offset), SEEK_SET);
    if (sk < 0) return sk;
    io_pos_ = static_cast<uint64_t>(sk);
  }
  size_t total = 0;
  while (total < clamp_len) {
    const int r = avio_read(io_, dst + total, static_cast<int>(clamp_len - total));
    if (r <= 0) break;
    total += static_cast<size_t>(r);
    io_pos_ += static_cast<uint64_t>(r);
  }
  return static_cast<int64_t>(total);
}

int64_t IsoBlurayDisc::read_at(uint64_t offset, uint8_t* dst, size_t len) {
  std::lock_guard<std::mutex> lock(io_mu_);
  if (!io_ || offset >= iso_size_ || len == 0) return 0;
  const size_t clamp_len = static_cast<size_t>(std::min<uint64_t>(len, iso_size_ - offset));

  // Large sequential M2TS reads (>= 128KB) bypass the 64KB metadata block cache so
  // streaming doesn't evict UDF/MPLS metadata blocks.
  if (clamp_len >= 128 * 1024) {
    return read_uncached_locked(offset, dst, clamp_len);
  }

  size_t done = 0;
  while (done < clamp_len) {
    const uint64_t cur = offset + done;
    const uint64_t blk_idx = cur / kCacheBlockBytes;
    const size_t blk_off = static_cast<size_t>(cur % kCacheBlockBytes);

    BlockCacheEntry* hit = nullptr;
    for (auto& e : cache_) {
      if (e.block_index == blk_idx) {
        hit = &e;
        break;
      }
    }

    if (!hit) {
      if (cache_.size() < kCacheSlots) {
        cache_.emplace_back();
        hit = &cache_.back();
      } else {
        auto oldest = std::min_element(
            cache_.begin(), cache_.end(),
            [](const BlockCacheEntry& a, const BlockCacheEntry& b) {
              return a.last_used < b.last_used;
            });
        hit = &(*oldest);
      }
      const uint64_t blk_byte_start = blk_idx * kCacheBlockBytes;
      const size_t to_read = static_cast<size_t>(
          std::min<uint64_t>(kCacheBlockBytes, iso_size_ - blk_byte_start));
      hit->data.resize(to_read);
      const int64_t got = read_uncached_locked(blk_byte_start, hit->data.data(), to_read);
      if (got <= 0) {
        hit->block_index = UINT64_MAX;
        hit->data.clear();
        break;
      }
      hit->data.resize(static_cast<size_t>(got));
      hit->block_index = blk_idx;
    }

    hit->last_used = ++cache_clock_;
    if (blk_off >= hit->data.size()) break;
    const size_t take = std::min(clamp_len - done, hit->data.size() - blk_off);
    std::memcpy(dst + done, hit->data.data() + blk_off, take);
    done += take;
  }

  return static_cast<int64_t>(done);
}

bool IsoBlurayDisc::read_exact(uint64_t offset, uint8_t* dst, size_t len) {
  return read_at(offset, dst, len) == static_cast<int64_t>(len);
}

std::vector<uint8_t> IsoBlurayDisc::read_node_bytes(const UdfFileNode& node, size_t max_bytes) {
  if (!node.inline_data.empty()) {
    const size_t n = std::min(node.inline_data.size(), max_bytes);
    return std::vector<uint8_t>(node.inline_data.begin(),
                                node.inline_data.begin() + static_cast<ptrdiff_t>(n));
  }
  const size_t target = static_cast<size_t>(std::min<uint64_t>(node.size, max_bytes));
  std::vector<uint8_t> out(target);
  size_t pos = 0;
  for (const auto& ext : node.extents) {
    if (pos >= target) break;
    const size_t take = static_cast<size_t>(std::min<uint64_t>(ext.length, target - pos));
    if (take == 0) continue;
    const int64_t got = read_at(ext.iso_offset, out.data() + pos, take);
    if (got <= 0) break;
    pos += static_cast<size_t>(got);
  }
  out.resize(pos);
  return out;
}

bool IsoBlurayDisc::open(
    const char* uri,
    const char* headers_crlf,
    AVIOInterruptCB interrupt_cb,
    std::string* out_error) {
  close();
  if (!uri || uri[0] == '\0') {
    if (out_error) *out_error = "Empty ISO URI";
    return false;
  }

  AVDictionary* opts = nullptr;
  av_dict_set(&opts, "reconnect", "1", 0);
  av_dict_set(&opts, "reconnect_streamed", "1", 0);
  av_dict_set(&opts, "reconnect_delay_max", "5", 0);
  av_dict_set(&opts, "rw_timeout", "15000000", 0);
  if (headers_crlf && headers_crlf[0] != '\0') {
    av_dict_set(&opts, "headers", headers_crlf, 0);
  }

  AVIOContext* opened = nullptr;
  const int rc = avio_open2(&opened, uri, AVIO_FLAG_READ, &interrupt_cb, &opts);
  av_dict_free(&opts);
  if (rc < 0 || !opened) {
    if (out_error) *out_error = "无法打开 ISO 镜像流";
    return false;
  }

  const int64_t sz = avio_size(opened);
  if (sz <= 64 * 2048) {
    avio_closep(&opened);
    if (out_error) *out_error = "ISO 镜像体积异常或服务器不支持 HTTP Range 随机读取";
    return false;
  }

  {
    std::lock_guard<std::mutex> lock(io_mu_);
    io_ = opened;
    iso_size_ = static_cast<uint64_t>(sz);
    io_pos_ = 0;
  }

  // 1. Primary path: UDF 1.02 / 2.01 / 2.50 / 2.60 (4K UHD Blu-ray & standard Blu-ray).
  if (parse_udf() && !titles_.empty()) {
    return true;
  }

  // 2. Fallback path: ISO-9660 / Joliet bridge filesystem.
  titles_.clear();
  if (parse_iso9660() && !titles_.empty()) {
    return true;
  }

  close();
  if (out_error) {
    *out_error = "未能从 ISO 原盘中解析出未加密的 BDMV/M2TS 蓝光播放列表（若为 AACS/BD+ 加密光盘需先解密）";
  }
  return false;
}

bool IsoBlurayDisc::translate_udf_lbn(
    uint32_t lbn, uint16_t part_ref, uint64_t* out_iso_offset) const {
  if (part_ref >= udf_part_maps_.size()) return false;
  const auto& pm = udf_part_maps_[part_ref];

  const PhysPart* phys = nullptr;
  for (const auto& p : udf_phys_parts_) {
    if (p.part_num == pm.phys_part_num) {
      phys = &p;
      break;
    }
  }
  if (!phys && !udf_phys_parts_.empty()) {
    phys = &udf_phys_parts_[0];
  }
  if (!phys) return false;

  if (!pm.is_metadata) {
    *out_iso_offset = (phys->start_lba + static_cast<uint64_t>(lbn)) * udf_block_size_;
    return *out_iso_offset < iso_size_;
  }

  // UDF 2.50 Metadata Partition: virtual LBN maps into metadata_extents byte offsets!
  uint64_t virtual_byte = static_cast<uint64_t>(lbn) * udf_block_size_;
  for (const auto& ext : pm.metadata_extents) {
    if (virtual_byte < ext.length) {
      *out_iso_offset = ext.iso_offset + virtual_byte;
      return *out_iso_offset < iso_size_;
    }
    virtual_byte -= ext.length;
  }
  return false;
}

bool IsoBlurayDisc::read_udf_file_entry(
    uint64_t entry_iso_offset,
    uint16_t self_part_ref,
    bool raw_phys,
    UdfFileNode* out_node) {
  std::vector<uint8_t> sec(udf_block_size_);
  if (!read_exact(entry_iso_offset, sec.data(), sec.size())) return false;

  const uint16_t tag_id = rd_le16(sec.data());
  if (tag_id != 261 && tag_id != 266) return false;

  const uint8_t file_type = sec[27];
  const uint16_t icb_flags = rd_le16(sec.data() + 34);
  const uint8_t ad_type = static_cast<uint8_t>(icb_flags & 0x07u);
  const uint64_t info_len = rd_le64(sec.data() + 56);

  uint32_t len_ea = 0;
  uint32_t len_ad = 0;
  size_t ad_off = 0;
  if (tag_id == 261) {
    len_ea = rd_le32(sec.data() + 168);
    len_ad = rd_le32(sec.data() + 172);
    ad_off = 176u + len_ea;
  } else {
    len_ea = rd_le32(sec.data() + 208);
    len_ad = rd_le32(sec.data() + 212);
    ad_off = 216u + len_ea;
  }
  if (ad_off > sec.size() || len_ad > sec.size() - ad_off) return false;

  out_node->is_dir = (file_type == 4);
  out_node->size = info_len;
  out_node->extents.clear();
  out_node->inline_data.clear();

  if (ad_type == 3) {
    out_node->inline_data.assign(
        sec.begin() + static_cast<ptrdiff_t>(ad_off),
        sec.begin() + static_cast<ptrdiff_t>(ad_off + std::min<size_t>(len_ad, static_cast<size_t>(info_len))));
    return true;
  }

  auto resolve_lbn = [&](uint32_t lbn, uint16_t pref, uint64_t* out_off) -> bool {
    if (raw_phys) {
      // Metadata File itself resides directly on physical partition |pref|.
      for (const auto& p : udf_phys_parts_) {
        if (p.part_num == pref) {
          *out_off = (p.start_lba + static_cast<uint64_t>(lbn)) * udf_block_size_;
          return *out_off < iso_size_;
        }
      }
      if (!udf_phys_parts_.empty()) {
        *out_off = (udf_phys_parts_[0].start_lba + static_cast<uint64_t>(lbn)) * udf_block_size_;
        return *out_off < iso_size_;
      }
      return false;
    }
    return translate_udf_lbn(lbn, pref, out_off);
  };

  std::vector<uint8_t> ad_buf(
      sec.begin() + static_cast<ptrdiff_t>(ad_off),
      sec.begin() + static_cast<ptrdiff_t>(ad_off + len_ad));

  uint64_t remaining_file = info_len;
  int chain_guard = 0;
  while (!ad_buf.empty() && remaining_file > 0 && chain_guard++ < 64) {
    std::vector<uint8_t> next_ad_buf;
    const size_t stride = (ad_type == 0) ? 8 : (ad_type == 1 ? 16 : 0);
    if (stride == 0) break;

    for (size_t pos = 0; pos + stride <= ad_buf.size() && remaining_file > 0; pos += stride) {
      const uint8_t* p = ad_buf.data() + pos;
      const uint32_t raw_len = rd_le32(p);
      const uint8_t ext_type = static_cast<uint8_t>((raw_len >> 30) & 0x03u);
      const uint32_t byte_len = raw_len & 0x3FFFFFFFu;
      if (byte_len == 0) break;

      const uint32_t lbn = rd_le32(p + 4);
      const uint16_t pref = (ad_type == 1) ? rd_le16(p + 8) : self_part_ref;

      if (ext_type == 3) {
        // Allocation Extent Descriptor (Tag 258) continuation block!
        uint64_t cont_off = 0;
        if (resolve_lbn(lbn, pref, &cont_off)) {
          std::vector<uint8_t> cont_sec(udf_block_size_);
          if (read_exact(cont_off, cont_sec.data(), cont_sec.size()) &&
              rd_le16(cont_sec.data()) == 258) {
            const uint32_t next_len_ad = rd_le32(cont_sec.data() + 20);
            if (24u + next_len_ad <= cont_sec.size()) {
              next_ad_buf.assign(
                  cont_sec.begin() + 24,
                  cont_sec.begin() + static_cast<ptrdiff_t>(24u + next_len_ad));
            }
          }
        }
        break;
      }

      const uint64_t valid_len = std::min<uint64_t>(byte_len, remaining_file);
      if (ext_type == 0) {
        uint64_t phys_off = 0;
        if (!resolve_lbn(lbn, pref, &phys_off)) return false;
        if (!out_node->extents.empty() &&
            out_node->extents.back().iso_offset + out_node->extents.back().length == phys_off) {
          out_node->extents.back().length += valid_len;
        } else {
          out_node->extents.push_back(IsoExtent{phys_off, valid_len});
        }
      }
      remaining_file -= valid_len;
    }
    ad_buf = std::move(next_ad_buf);
  }

  return true;
}

bool IsoBlurayDisc::list_udf_directory(
    const UdfFileNode& dir_node, std::vector<UdfFileNode>* out_entries) {
  out_entries->clear();
  if (!dir_node.is_dir) return false;
  const std::vector<uint8_t> data = read_node_bytes(dir_node, 4 * 1024 * 1024);
  size_t pos = 0;
  while (pos + 38 <= data.size()) {
    const uint8_t* p = data.data() + pos;
    const uint16_t tag_id = rd_le16(p);
    if (tag_id != 257) break;

    const uint8_t characteristics = p[18];
    const uint8_t len_fi = p[19];
    const uint32_t icb_lbn = rd_le32(p + 24);
    const uint16_t icb_part_ref = rd_le16(p + 28);
    const uint16_t len_iu = rd_le16(p + 36);

    const size_t rec_len = (38u + len_iu + len_fi + 3u) & ~static_cast<size_t>(3u);
    if (rec_len == 0 || pos + 38u + len_iu + len_fi > data.size()) break;

    const bool is_deleted = (characteristics & 0x04u) != 0;
    const bool is_parent = (characteristics & 0x08u) != 0;
    if (!is_deleted && !is_parent && len_fi > 0) {
      const std::string name = decode_osta_cs0(p + 38 + len_iu, len_fi);
      uint64_t entry_off = 0;
      if (!name.empty() && translate_udf_lbn(icb_lbn, icb_part_ref, &entry_off)) {
        UdfFileNode child;
        if (read_udf_file_entry(entry_off, icb_part_ref, false, &child)) {
          child.name = name;
          if ((characteristics & 0x02u) != 0) child.is_dir = true;
          out_entries->push_back(std::move(child));
        }
      }
    }

    pos += rec_len;
  }
  return true;
}

bool IsoBlurayDisc::find_udf_path(
    const UdfFileNode& root, const std::string& rel_path, UdfFileNode* out_node) {
  UdfFileNode cur = root;
  std::stringstream ss(rel_path);
  std::string part;
  while (std::getline(ss, part, '/')) {
    if (part.empty()) continue;
    std::vector<UdfFileNode> children;
    if (!list_udf_directory(cur, &children)) return false;
    bool found = false;
    for (auto& c : children) {
      if (iequals(c.name, part)) {
        cur = std::move(c);
        found = true;
        break;
      }
    }
    if (!found) return false;
  }
  *out_node = std::move(cur);
  return true;
}

bool IsoBlurayDisc::parse_udf() {
  udf_block_size_ = 2048;
  udf_phys_parts_.clear();
  udf_part_maps_.clear();

  const uint64_t total_sectors = iso_size_ / 2048;
  const uint64_t avdp_candidates[3] = {
      256,
      total_sectors > 256 ? (total_sectors - 256) : 0,
      total_sectors > 1 ? (total_sectors - 1) : 0,
  };

  uint8_t sec[2048]{};
  uint32_t mvds_len_bytes = 0;
  uint32_t mvds_lba = 0;
  bool got_avdp = false;
  for (uint64_t lba : avdp_candidates) {
    if (lba == 0) continue;
    if (read_exact(lba * 2048, sec, sizeof(sec)) && rd_le16(sec) == 2) {
      mvds_len_bytes = rd_le32(sec + 16);
      mvds_lba = rd_le32(sec + 20);
      if (mvds_len_bytes >= 2048 && mvds_lba > 0) {
        got_avdp = true;
        break;
      }
    }
  }
  if (!got_avdp) return false;

  uint32_t fsd_lbn = 0;
  uint16_t fsd_part_ref = 0;
  bool got_lvd = false;

  const uint32_t mvds_sectors = std::min<uint32_t>(mvds_len_bytes / 2048, 128);
  for (uint32_t i = 0; i < mvds_sectors; ++i) {
    if (!read_exact(static_cast<uint64_t>(mvds_lba + i) * 2048, sec, sizeof(sec))) break;
    const uint16_t tag_id = rd_le16(sec);
    if (tag_id == 8) break;  // Terminating Descriptor

    if (tag_id == 5) {
      PhysPart pp;
      pp.part_num = rd_le16(sec + 22);
      pp.start_lba = rd_le32(sec + 188);
      pp.length_blocks = rd_le32(sec + 192);
      udf_phys_parts_.push_back(pp);
    } else if (tag_id == 6 && !got_lvd) {
      const uint32_t lbs = rd_le32(sec + 212);
      if (lbs == 2048) udf_block_size_ = lbs;
      fsd_lbn = rd_le32(sec + 252);
      fsd_part_ref = rd_le16(sec + 256);

      const uint32_t map_table_len = rd_le32(sec + 264);
      const uint32_t num_maps = rd_le32(sec + 268);
      size_t moff = 440;
      for (uint32_t m = 0; m < num_maps && moff + 2 <= sizeof(sec) && moff < 440u + map_table_len; ++m) {
        const uint8_t mtype = sec[moff];
        const uint8_t mlen = sec[moff + 1];
        if (mlen == 0 || moff + mlen > sizeof(sec)) break;
        UdfPartitionMap pm;
        if (mtype == 1 && mlen >= 6) {
          pm.is_metadata = false;
          pm.phys_part_num = rd_le16(sec + moff + 4);
        } else if (mtype == 2 && mlen >= 64) {
          const char* ident = reinterpret_cast<const char*>(sec + moff + 5);
          pm.phys_part_num = rd_le16(sec + moff + 38);
          if (std::strncmp(ident, "*UDF Metadata Partition", 23) == 0) {
            pm.is_metadata = true;
            pm.metadata_file_lbn = rd_le32(sec + moff + 40);
          }
        }
        udf_part_maps_.push_back(std::move(pm));
        moff += mlen;
      }
      got_lvd = true;
    }
  }

  if (!got_lvd || udf_phys_parts_.empty()) return false;
  if (udf_part_maps_.empty()) {
    UdfPartitionMap pm;
    pm.phys_part_num = udf_phys_parts_[0].part_num;
    udf_part_maps_.push_back(pm);
  }

  // Hydrate any UDF 2.50 Metadata Partitions by reading their Metadata File Entry.
  for (auto& pm : udf_part_maps_) {
    if (!pm.is_metadata) continue;
    uint64_t phys_start = udf_phys_parts_[0].start_lba;
    for (const auto& pp : udf_phys_parts_) {
      if (pp.part_num == pm.phys_part_num) {
        phys_start = pp.start_lba;
        break;
      }
    }
    const uint64_t meta_fe_off =
        (phys_start + static_cast<uint64_t>(pm.metadata_file_lbn)) * udf_block_size_;
    UdfFileNode meta_node;
    if (!read_udf_file_entry(meta_fe_off, pm.phys_part_num, true, &meta_node) ||
        meta_node.extents.empty()) {
      return false;
    }
    pm.metadata_extents = std::move(meta_node.extents);
  }

  // Read File Set Descriptor (Tag 256) -> Root Directory ICB.
  uint64_t fsd_off = 0;
  if (!translate_udf_lbn(fsd_lbn, fsd_part_ref, &fsd_off)) return false;
  if (!read_exact(fsd_off, sec, sizeof(sec)) || rd_le16(sec) != 256) return false;

  const uint32_t root_lbn = rd_le32(sec + 404);
  const uint16_t root_part_ref = rd_le16(sec + 408);
  uint64_t root_off = 0;
  if (!translate_udf_lbn(root_lbn, root_part_ref, &root_off)) return false;

  UdfFileNode root_dir;
  if (!read_udf_file_entry(root_off, root_part_ref, false, &root_dir)) return false;
  root_dir.is_dir = true;

  UdfFileNode stream_dir;
  if (!find_udf_path(root_dir, "BDMV/STREAM", &stream_dir)) {
    // Check DVD VIDEO_TS fallback
    UdfFileNode video_ts;
    if (find_udf_path(root_dir, "VIDEO_TS", &video_ts)) {
      std::vector<UdfFileNode> vobs;
      list_udf_directory(video_ts, &vobs);
      std::vector<UdfFileNode> empty_pl;
      return build_bdmv_titles_from_dirs(empty_pl, vobs);
    }
    return false;
  }

  std::vector<UdfFileNode> stream_files;
  list_udf_directory(stream_dir, &stream_files);

  std::vector<UdfFileNode> playlist_files;
  UdfFileNode playlist_dir;
  if (find_udf_path(root_dir, "BDMV/PLAYLIST", &playlist_dir)) {
    list_udf_directory(playlist_dir, &playlist_files);
  }

  return build_bdmv_titles_from_dirs(playlist_files, stream_files);
}

bool IsoBlurayDisc::list_iso9660_directory(
    uint64_t extent_lba,
    uint64_t data_len,
    bool joliet,
    std::vector<UdfFileNode>* out_entries) {
  out_entries->clear();
  const size_t cap = static_cast<size_t>(std::min<uint64_t>(data_len, 2 * 1024 * 1024));
  std::vector<uint8_t> buf(cap);
  if (read_at(extent_lba * 2048, buf.data(), cap) <= 0) return false;

  size_t pos = 0;
  while (pos < buf.size()) {
    const uint8_t rec_len = buf[pos];
    if (rec_len == 0) {
      // Directory records do not cross 2048-byte sector boundaries; advance to next sector.
      const size_t next_sec = ((pos / 2048) + 1) * 2048;
      if (next_sec <= pos || next_sec >= buf.size()) break;
      pos = next_sec;
      continue;
    }
    if (rec_len < 34 || pos + rec_len > buf.size()) break;

    const uint8_t* p = buf.data() + pos;
    const uint32_t child_lba = rd_le32(p + 2);
    const uint32_t child_len = rd_le32(p + 10);
    const uint8_t flags = p[25];
    const uint8_t name_len = p[32];
    if (33u + name_len <= rec_len && name_len > 0) {
      const bool is_special = (name_len == 1 && (p[33] == 0x00 || p[33] == 0x01));
      if (!is_special) {
        std::string name = joliet
                               ? decode_utf16be(p + 33, name_len)
                               : std::string(reinterpret_cast<const char*>(p + 33), name_len);
        const size_t semi = name.find(';');
        if (semi != std::string::npos) name.resize(semi);
        if (!name.empty() && name.back() == '.') name.pop_back();
        if (!name.empty()) {
          UdfFileNode node;
          node.name = name;
          node.is_dir = (flags & 0x02u) != 0;
          node.size = child_len;
          node.extents.push_back(IsoExtent{static_cast<uint64_t>(child_lba) * 2048, child_len});
          out_entries->push_back(std::move(node));
        }
      }
    }
    pos += rec_len;
  }
  return true;
}

bool IsoBlurayDisc::find_iso9660_path(
    uint64_t root_lba,
    uint64_t root_len,
    bool joliet,
    const std::string& rel_path,
    UdfFileNode* out_node) {
  UdfFileNode cur;
  cur.is_dir = true;
  cur.size = root_len;
  cur.extents.push_back(IsoExtent{root_lba * 2048, root_len});

  std::stringstream ss(rel_path);
  std::string part;
  while (std::getline(ss, part, '/')) {
    if (part.empty()) continue;
    if (cur.extents.empty()) return false;
    std::vector<UdfFileNode> children;
    if (!list_iso9660_directory(cur.extents[0].iso_offset / 2048, cur.size, joliet, &children)) {
      return false;
    }
    bool found = false;
    for (auto& c : children) {
      if (iequals(c.name, part)) {
        cur = std::move(c);
        found = true;
        break;
      }
    }
    if (!found) return false;
  }
  *out_node = std::move(cur);
  return true;
}

bool IsoBlurayDisc::parse_iso9660() {
  uint8_t sec[2048]{};
  uint64_t root_lba = 0;
  uint64_t root_len = 0;
  bool joliet = false;

  for (uint32_t s = 16; s < 32; ++s) {
    if (!read_exact(static_cast<uint64_t>(s) * 2048, sec, sizeof(sec))) break;
    if (std::memcmp(sec + 1, "CD001", 5) != 0) break;
    const uint8_t vd_type = sec[0];
    if (vd_type == 255) break;
    if (vd_type == 1 && root_lba == 0) {
      root_lba = rd_le32(sec + 156 + 2);
      root_len = rd_le32(sec + 156 + 10);
    } else if (vd_type == 2) {
      // Supplementary Volume Descriptor (Joliet UCS-2)
      if (sec[88] == 0x25 && sec[89] == 0x2F &&
          (sec[90] == 0x40 || sec[90] == 0x43 || sec[90] == 0x45)) {
        root_lba = rd_le32(sec + 156 + 2);
        root_len = rd_le32(sec + 156 + 10);
        joliet = true;
      }
    }
  }
  if (root_lba == 0 || root_len == 0) return false;

  UdfFileNode stream_dir;
  if (!find_iso9660_path(root_lba, root_len, joliet, "BDMV/STREAM", &stream_dir) ||
      stream_dir.extents.empty()) {
    UdfFileNode video_ts;
    if (find_iso9660_path(root_lba, root_len, joliet, "VIDEO_TS", &video_ts) &&
        !video_ts.extents.empty()) {
      std::vector<UdfFileNode> vobs;
      list_iso9660_directory(video_ts.extents[0].iso_offset / 2048, video_ts.size, joliet, &vobs);
      return build_bdmv_titles_from_dirs({}, vobs);
    }
    return false;
  }

  std::vector<UdfFileNode> stream_files;
  list_iso9660_directory(stream_dir.extents[0].iso_offset / 2048, stream_dir.size, joliet, &stream_files);

  std::vector<UdfFileNode> playlist_files;
  UdfFileNode playlist_dir;
  if (find_iso9660_path(root_lba, root_len, joliet, "BDMV/PLAYLIST", &playlist_dir) &&
      !playlist_dir.extents.empty()) {
    list_iso9660_directory(
        playlist_dir.extents[0].iso_offset / 2048, playlist_dir.size, joliet, &playlist_files);
  }

  return build_bdmv_titles_from_dirs(playlist_files, stream_files);
}

bool IsoBlurayDisc::parse_mpls_title(
    const UdfFileNode& mpls_node,
    const std::vector<UdfFileNode>& stream_files,
    IsoTitle* out_title) {
  const std::vector<uint8_t> buf = read_node_bytes(mpls_node, 2 * 1024 * 1024);
  if (buf.size() < 64) return false;
  if (std::memcmp(buf.data(), "MPLS0100", 8) != 0 &&
      std::memcmp(buf.data(), "MPLS0200", 8) != 0 &&
      std::memcmp(buf.data(), "MPLS0300", 8) != 0) {
    return false;
  }

  const uint32_t pl_off = rd_be32(buf.data() + 8);
  const uint32_t pm_off = rd_be32(buf.data() + 12);
  if (pl_off + 10 > buf.size()) return false;

  const uint16_t num_items = rd_be16(buf.data() + pl_off + 6);
  if (num_items == 0 || num_items > 512) return false;

  int32_t playlist_num = 0;
  for (char c : mpls_node.name) {
    if (c >= '0' && c <= '9') {
      playlist_num = playlist_num * 10 + (c - '0');
    } else {
      break;
    }
  }

  std::vector<IsoClipSegment> clips;
  std::vector<int64_t> item_start_offset_us;
  std::vector<uint32_t> item_in_45k;
  std::set<std::string> unique_clips;
  int duplicate_clips = 0;

  size_t item_pos = pl_off + 10;
  int64_t accum_us = 0;
  uint64_t accum_bytes = 0;

  for (uint16_t i = 0; i < num_items; ++i) {
    if (item_pos + 2 > buf.size()) break;
    const uint16_t item_len = rd_be16(buf.data() + item_pos);
    if (item_len < 20 || item_pos + 2u + item_len > buf.size()) break;

    const uint8_t* p = buf.data() + item_pos + 2;
    const std::string clip_id(reinterpret_cast<const char*>(p), 5);
    const uint32_t in_45k = rd_be32(p + 12);
    const uint32_t out_45k = rd_be32(p + 16);
    item_pos += 2u + item_len;

    const std::string target_m2ts = clip_id + ".M2TS";
    const UdfFileNode* matched_stream = nullptr;
    for (const auto& sf : stream_files) {
      if (!sf.is_dir && iequals(sf.name, target_m2ts) && sf.size > 0) {
        matched_stream = &sf;
        break;
      }
    }
    if (!matched_stream) continue;

    if (!unique_clips.insert(to_upper_ascii(clip_id)).second) {
      ++duplicate_clips;
    }

    const int64_t seg_dur_us = (out_45k > in_45k)
                                   ? ((static_cast<int64_t>(out_45k - in_45k) * 1000000LL) / 45000LL)
                                   : 0;

    item_start_offset_us.push_back(accum_us);
    item_in_45k.push_back(in_45k);

    IsoClipSegment seg;
    seg.clip_id = clip_id;
    seg.in_time_us = (static_cast<int64_t>(in_45k) * 1000000LL) / 45000LL;
    seg.out_time_us = (static_cast<int64_t>(out_45k) * 1000000LL) / 45000LL;
    seg.byte_length = matched_stream->size;
    seg.extents = matched_stream->extents;
    clips.push_back(std::move(seg));

    accum_us += seg_dur_us;
    accum_bytes += matched_stream->size;
  }

  if (clips.empty() || accum_bytes == 0) return false;
  // Filter obvious fake playlist obfuscation (dozens of repeated clips).
  if (duplicate_clips > 4 && clips.size() > 8) return false;

  // Parse PlayListMark chapters (mark_type == 0x01 = Entry-mark).
  std::vector<IsoChapter> chapters;
  if (pm_off > 0 && pm_off + 6 <= buf.size()) {
    const uint16_t num_marks = rd_be16(buf.data() + pm_off + 4);
    size_t mpos = pm_off + 6;
    for (uint16_t m = 0; m < num_marks && mpos + 14 <= buf.size(); ++m, mpos += 14) {
      const uint8_t* mp = buf.data() + mpos;
      const uint8_t mark_type = mp[1];
      const uint16_t ref_item = rd_be16(mp + 2);
      const uint32_t mark_45k = rd_be32(mp + 4);
      if (mark_type != 0x01) continue;
      if (ref_item >= item_start_offset_us.size()) continue;

      const uint32_t base_45k = item_in_45k[ref_item];
      const int64_t delta_us =
          (mark_45k >= base_45k)
              ? ((static_cast<int64_t>(mark_45k - base_45k) * 1000000LL) / 45000LL)
              : 0;
      const int64_t ch_start = std::clamp<int64_t>(
          item_start_offset_us[ref_item] + delta_us, 0, std::max<int64_t>(0, accum_us));

      if (!chapters.empty() && std::abs(ch_start - chapters.back().start_us) < 500000) {
        continue;  // Deduplicate sub-0.5s duplicate marks
      }
      IsoChapter ch;
      ch.index = static_cast<int32_t>(chapters.size());
      ch.start_us = ch_start;
      char ctitle[64]{};
      std::snprintf(ctitle, sizeof(ctitle), "第 %d 章", ch.index + 1);
      ch.title = ctitle;
      chapters.push_back(std::move(ch));
    }
  }
  for (size_t i = 0; i < chapters.size(); ++i) {
    chapters[i].end_us = (i + 1 < chapters.size()) ? chapters[i + 1].start_us : accum_us;
  }

  out_title->playlist_id = playlist_num;
  out_title->duration_us = accum_us;
  out_title->total_bytes = accum_bytes;
  out_title->clips = std::move(clips);
  out_title->chapters = std::move(chapters);
  return true;
}

bool IsoBlurayDisc::build_bdmv_titles_from_dirs(
    const std::vector<UdfFileNode>& playlist_files,
    const std::vector<UdfFileNode>& stream_files) {
  titles_.clear();

  std::vector<IsoTitle> parsed;
  for (const auto& pf : playlist_files) {
    if (pf.is_dir || !ends_with_ci(pf.name, ".mpls")) continue;
    IsoTitle t;
    if (parse_mpls_title(pf, stream_files, &t)) {
      parsed.push_back(std::move(t));
    }
  }

  // Deduplicate playlists that point to the exact same clip chain & duration.
  std::sort(parsed.begin(), parsed.end(), [](const IsoTitle& a, const IsoTitle& b) {
    if (a.duration_us != b.duration_us) return a.duration_us > b.duration_us;
    if (a.total_bytes != b.total_bytes) return a.total_bytes > b.total_bytes;
    return a.playlist_id < b.playlist_id;
  });

  std::set<std::string> seen_chains;
  for (auto& t : parsed) {
    std::ostringstream sig;
    sig << t.duration_us / 1000000LL << ":";
    for (const auto& c : t.clips) sig << to_upper_ascii(c.clip_id) << ",";
    if (!seen_chains.insert(sig.str()).second) continue;
    titles_.push_back(std::move(t));
    if (titles_.size() >= 24) break;
  }

  // Fallback: if no MPLS playlists exist, expose largest .m2ts / .vob streams directly!
  if (titles_.empty()) {
    std::vector<const UdfFileNode*> media_streams;
    for (const auto& sf : stream_files) {
      if (sf.is_dir || sf.size == 0) continue;
      if (ends_with_ci(sf.name, ".m2ts") || ends_with_ci(sf.name, ".mts") ||
          ends_with_ci(sf.name, ".vob")) {
        media_streams.push_back(&sf);
      }
    }
    std::sort(media_streams.begin(), media_streams.end(),
              [](const UdfFileNode* a, const UdfFileNode* b) { return a->size > b->size; });
    for (const auto* sf : media_streams) {
      IsoTitle t;
      t.playlist_id = static_cast<int32_t>(titles_.size() + 1);
      t.total_bytes = sf->size;
      IsoClipSegment seg;
      seg.clip_id = sf->name;
      seg.byte_length = sf->size;
      seg.extents = sf->extents;
      t.clips.push_back(std::move(seg));
      titles_.push_back(std::move(t));
      if (titles_.size() >= 16) break;
    }
  }

  for (size_t i = 0; i < titles_.size(); ++i) {
    titles_[i].index = static_cast<int32_t>(i);
    char label[128]{};
    const double gb = static_cast<double>(titles_[i].total_bytes) / (1024.0 * 1024.0 * 1024.0);
    if (titles_[i].duration_us > 0) {
      std::snprintf(
          label, sizeof(label), "%s #%d · %05d.mpls (%s · %.1f GB)",
          i == 0 ? "主正片" : "标题",
          static_cast<int>(i + 1),
          titles_[i].playlist_id,
          format_hms(titles_[i].duration_us).c_str(),
          gb);
    } else {
      std::snprintf(
          label, sizeof(label), "%s #%d · %.2f GB",
          i == 0 ? "主正片" : "视频流",
          static_cast<int>(i + 1),
          gb);
    }
    titles_[i].name = label;
  }

  return !titles_.empty();
}

AVIOContext* IsoBlurayDisc::create_title_avio(int32_t title_index) {
  if (title_index < 0 || static_cast<size_t>(title_index) >= titles_.size()) {
    return nullptr;
  }
  const IsoTitle& title = titles_[static_cast<size_t>(title_index)];

  auto state = std::make_unique<TitleStreamState>();
  state->disc = this;
  uint64_t v_cur = 0;
  for (const auto& clip : title.clips) {
    for (const auto& ext : clip.extents) {
      if (ext.length == 0) continue;
      if (!state->spans.empty() &&
          state->spans.back().iso_offset + state->spans.back().length == ext.iso_offset) {
        state->spans.back().length += ext.length;
      } else {
        state->spans.push_back(VirtualExtentSpan{v_cur, ext.iso_offset, ext.length});
      }
      v_cur += ext.length;
    }
  }
  state->total_bytes = v_cur;
  if (state->total_bytes == 0 || state->spans.empty()) return nullptr;

  constexpr int kAvioBufSize = 64 * 1024;
  auto* avio_buf = static_cast<unsigned char*>(av_malloc(kAvioBufSize));
  if (!avio_buf) return nullptr;

  TitleStreamState* raw_state = state.release();
  AVIOContext* pb = avio_alloc_context(
      avio_buf,
      kAvioBufSize,
      0,
      raw_state,
      &TitleStreamState::avio_read_cb,
      nullptr,
      &TitleStreamState::avio_seek_cb);
  if (!pb) {
    av_free(avio_buf);
    delete raw_state;
    return nullptr;
  }
  pb->seekable = AVIO_SEEKABLE_NORMAL;
  return pb;
}

void IsoBlurayDisc::close_title_avio(AVIOContext** pb) {
  if (!pb || !*pb) return;
  auto* st = static_cast<TitleStreamState*>((*pb)->opaque);
  (*pb)->opaque = nullptr;
  delete st;
  if ((*pb)->buffer) {
    av_freep(&(*pb)->buffer);
  }
  avio_context_free(pb);
}

}  // namespace dongwen
