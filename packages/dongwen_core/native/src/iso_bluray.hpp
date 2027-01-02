#ifndef DONGWEN_CORE_ISO_BLURAY_HPP_
#define DONGWEN_CORE_ISO_BLURAY_HPP_

#include <cstddef>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

extern "C" {
#include <libavformat/avformat.h>
#include <libavformat/avio.h>
}

namespace dongwen {

struct IsoExtent {
  uint64_t iso_offset = 0;  // Physical byte offset inside the .iso image
  uint64_t length = 0;      // Length in bytes
};

struct IsoChapter {
  int32_t index = 0;
  int64_t start_us = 0;
  int64_t end_us = 0;
  std::string title;
};

struct IsoClipSegment {
  std::string clip_id;  // e.g. "00001"
  int64_t in_time_us = 0;
  int64_t out_time_us = 0;
  uint64_t byte_length = 0;
  std::vector<IsoExtent> extents;
};

struct IsoTitle {
  int32_t index = 0;
  int32_t playlist_id = 0;  // e.g. 800 for 00800.mpls
  int64_t duration_us = 0;
  uint64_t total_bytes = 0;
  std::string name;
  std::vector<IsoClipSegment> clips;
  std::vector<IsoChapter> chapters;
};

/**
 * Returns true if the URI path or filename ends with ".iso" (ignoring query/fragment).
 */
bool is_iso_media_uri(const char* uri);

/**
 * Self-owned Blu-ray / 4K UHD ISO Disc Parser & Virtual M2TS Streamer:
 * - Parses UDF 1.02 / 2.01 / 2.50 / 2.60 (including UDF 2.50 Metadata Partition) and ISO-9660.
 * - Supports both local .iso files and remote HTTP(S) Range URLs via an internal 64KB LRU block cache
 *   plus 256KB sequential stream read-ahead buffer (opens 80GB remote ISOs in ~1s without downloading).
 * - Parses BDMV/PLAYLIST/<id>.mpls titles, multi-clip M2TS chains, and PlayListMark chapters.
 * - Creates a seekable FFmpeg AVIOContext concatenating the selected Title's M2TS extents seamlessly.
 */
class IsoBlurayDisc {
 public:
  IsoBlurayDisc() = default;
  ~IsoBlurayDisc();

  IsoBlurayDisc(const IsoBlurayDisc&) = delete;
  IsoBlurayDisc& operator=(const IsoBlurayDisc&) = delete;

  bool open(
      const char* uri,
      const char* headers_crlf,
      AVIOInterruptCB interrupt_cb,
      std::string* out_error);

  void close();

  bool is_open() const { return io_ != nullptr && !titles_.empty(); }
  const std::vector<IsoTitle>& titles() const { return titles_; }
  int32_t default_title_index() const { return 0; }

  /**
   * Allocates a seekable AVIOContext reading the concatenated M2TS extents of |title_index|.
   * Caller takes ownership of the returned AVIOContext* (free via close_title_avio).
   */
  AVIOContext* create_title_avio(int32_t title_index);
  static void close_title_avio(AVIOContext** pb);

  int64_t read_at(uint64_t offset, uint8_t* dst, size_t len);
  uint64_t iso_size() const { return iso_size_; }

 private:
  struct BlockCacheEntry {
    uint64_t block_index = UINT64_MAX;
    uint64_t last_used = 0;
    std::vector<uint8_t> data;
  };

  struct UdfPartitionMap {
    bool is_metadata = false;
    uint16_t phys_part_num = 0;
    uint32_t metadata_file_lbn = 0;
    std::vector<IsoExtent> metadata_extents;
  };

  struct UdfFileNode {
    std::string name;
    bool is_dir = false;
    uint64_t size = 0;
    std::vector<IsoExtent> extents;
    std::vector<uint8_t> inline_data;
  };

  int64_t read_uncached_locked(uint64_t offset, uint8_t* dst, size_t len);
  bool read_exact(uint64_t offset, uint8_t* dst, size_t len);
  std::vector<uint8_t> read_node_bytes(const UdfFileNode& node, size_t max_bytes = 16 * 1024 * 1024);

  bool parse_udf();
  bool translate_udf_lbn(uint32_t lbn, uint16_t part_ref, uint64_t* out_iso_offset) const;
  bool read_udf_file_entry(uint64_t entry_iso_offset, uint16_t self_part_ref, bool raw_phys, UdfFileNode* out_node);
  bool list_udf_directory(const UdfFileNode& dir_node, std::vector<UdfFileNode>* out_entries);
  bool find_udf_path(const UdfFileNode& root, const std::string& rel_path, UdfFileNode* out_node);

  bool parse_iso9660();
  bool list_iso9660_directory(uint64_t extent_lba, uint64_t data_len, bool joliet, std::vector<UdfFileNode>* out_entries);
  bool find_iso9660_path(uint64_t root_lba, uint64_t root_len, bool joliet, const std::string& rel_path, UdfFileNode* out_node);

  bool build_bdmv_titles_from_dirs(
      const std::vector<UdfFileNode>& playlist_files,
      const std::vector<UdfFileNode>& stream_files);
  bool parse_mpls_title(
      const UdfFileNode& mpls_node,
      const std::vector<UdfFileNode>& stream_files,
      IsoTitle* out_title);

  mutable std::mutex io_mu_;
  AVIOContext* io_{nullptr};
  uint64_t iso_size_{0};
  uint64_t io_pos_{0};

  // 32 x 64KB = 2MB LRU random-access sector cache
  static constexpr size_t kCacheBlockBytes = 64 * 1024;
  static constexpr size_t kCacheSlots = 32;
  uint64_t cache_clock_{0};
  std::vector<BlockCacheEntry> cache_;

  // UDF state
  uint32_t udf_block_size_{2048};
  struct PhysPart {
    uint16_t part_num = 0;
    uint64_t start_lba = 0;
    uint64_t length_blocks = 0;
  };
  std::vector<PhysPart> udf_phys_parts_;
  std::vector<UdfPartitionMap> udf_part_maps_;

  std::vector<IsoTitle> titles_;
};

}  // namespace dongwen

#endif  // DONGWEN_CORE_ISO_BLURAY_HPP_
