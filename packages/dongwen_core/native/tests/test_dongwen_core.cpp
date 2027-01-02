#include <algorithm>
#include <atomic>
#include <cassert>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iostream>
#include <string>
#include <thread>
#include <vector>

extern "C" {
#include <libavutil/dovi_meta.h>
#include <libavutil/frame.h>
}

#include "dongwen_core.h"
#include "hdr_dovi_metadata.hpp"
#include "media_info.hpp"
#include "subtitle_bitmap.hpp"

namespace {

int g_failures = 0;

#define CHECK(cond, msg)                                                                   \
  do {                                                                                     \
    if (!(cond)) {                                                                         \
      std::cerr << "[FAIL] " << __FILE__ << ":" << __LINE__ << " " << (msg) << std::endl; \
      ++g_failures;                                                                        \
    }                                                                                      \
  } while (0)

void wr_le16(uint8_t* p, uint16_t v) {
  p[0] = static_cast<uint8_t>(v & 0xFFu);
  p[1] = static_cast<uint8_t>((v >> 8) & 0xFFu);
}

void wr_le32(uint8_t* p, uint32_t v) {
  p[0] = static_cast<uint8_t>(v & 0xFFu);
  p[1] = static_cast<uint8_t>((v >> 8) & 0xFFu);
  p[2] = static_cast<uint8_t>((v >> 16) & 0xFFu);
  p[3] = static_cast<uint8_t>((v >> 24) & 0xFFu);
}

void wr_le64(uint8_t* p, uint64_t v) {
  wr_le32(p, static_cast<uint32_t>(v & 0xFFFFFFFFu));
  wr_le32(p + 4, static_cast<uint32_t>((v >> 32) & 0xFFFFFFFFu));
}

void wr_be16(uint8_t* p, uint16_t v) {
  p[0] = static_cast<uint8_t>((v >> 8) & 0xFFu);
  p[1] = static_cast<uint8_t>(v & 0xFFu);
}

void wr_be32(uint8_t* p, uint32_t v) {
  p[0] = static_cast<uint8_t>((v >> 24) & 0xFFu);
  p[1] = static_cast<uint8_t>((v >> 16) & 0xFFu);
  p[2] = static_cast<uint8_t>((v >> 8) & 0xFFu);
  p[3] = static_cast<uint8_t>(v & 0xFFu);
}

struct AudioStats {
  std::atomic<int64_t> callbacks{0};
  std::atomic<int64_t> frames{0};
  std::atomic<int64_t> last_pts_us{-1};
  std::atomic<int32_t> channels{0};
  std::atomic<int32_t> sample_rate{0};
};

struct FramePushStats {
  std::atomic<int64_t> pushes{0};
  std::atomic<int32_t> width{0};
  std::atomic<int32_t> height{0};
  std::atomic<uint64_t> seq{0};
};

void on_audio_pcm(
    const int16_t* pcm,
    int32_t frame_count,
    int32_t channels,
    int32_t sample_rate,
    int64_t pts_us,
    void* user_data) {
  auto* stats = static_cast<AudioStats*>(user_data);
  if (!stats || !pcm || frame_count <= 0) return;
  stats->callbacks.fetch_add(1);
  stats->frames.fetch_add(frame_count);
  stats->channels.store(channels);
  stats->sample_rate.store(sample_rate);
  stats->last_pts_us.store(pts_us);
  const int64_t dur_us =
      (static_cast<int64_t>(frame_count) * 1000000LL) / (sample_rate > 0 ? sample_rate : 48000);
  if (dur_us > 0) {
    std::this_thread::sleep_for(std::chrono::microseconds(dur_us));
  }
}

void on_frame_ready(
    int32_t width,
    int32_t height,
    int64_t /*pts_us*/,
    uint64_t frame_seq,
    void* user_data) {
  auto* stats = static_cast<FramePushStats*>(user_data);
  if (!stats) return;
  stats->pushes.fetch_add(1);
  stats->width.store(width);
  stats->height.store(height);
  stats->seq.store(frame_seq);
}

void test_abi_and_probe() {
  CHECK(dw_core_abi_version() == DONGWEN_CORE_ABI_VERSION, "ABI version mismatch");
  CHECK(DONGWEN_CORE_ABI_VERSION == 3u, "Expected ABI v3");
  const char* ver = dw_core_version_string();
  CHECK(ver != nullptr && std::strstr(ver, "Dongwen Core 3.") != nullptr, "Version string invalid");

  char hw_buf[256]{};
  const int32_t hw_len = dw_core_probe_hw_backends(hw_buf, sizeof(hw_buf));
  CHECK(hw_len >= 0, "HW backend probe returned error");
  std::cout << "[INFO] " << ver << " | probed HW backends: "
            << (hw_buf[0] ? hw_buf : "(none)") << std::endl;

  dw_config_t bad_cfg{};
  dw_config_init_default(&bad_cfg);
  bad_cfg.abi_version = 9999;
  CHECK(dw_player_create(&bad_cfg) == nullptr, "Bad ABI version must fail creation");
}

void test_hdr_and_dolby_vision_math() {
  // 1. Verify SMPTE ST.2084 PQ EOTF / Inverse OETF precision (1.0 = 10,000 nits)
  const double pq_100 = dongwen::st2084_linear_to_pq(100.0 / 10000.0);
  CHECK(std::abs(pq_100 - 0.508078) < 1e-4, "ST.2084 PQ(100 nits) should be ~0.508078");
  const double lin_100 = dongwen::st2084_pq_to_linear(pq_100);
  CHECK(std::abs(lin_100 * 10000.0 - 100.0) < 0.05, "ST.2084 PQ round-trip at 100 nits failed");

  const double pq_1000 = dongwen::st2084_linear_to_pq(1000.0 / 10000.0);
  CHECK(std::abs(pq_1000 - 0.751827) < 1e-4, "ST.2084 PQ(1000 nits) should be ~0.751827");
  const double nits_3079 = dongwen::dovi_pq12_to_nits(3079);
  CHECK(std::abs(nits_3079 - 1000.0) < 5.0, "Dolby 12-bit PQ code 3079 should be ~1000 nits");

  // 2. Construct Dolby Vision Profile 5 (IPTPQc2 + RPU Polynomial Reshaping + Level 1/2 DM)
  AVFrame* dv5_frame = av_frame_alloc();
  CHECK(dv5_frame != nullptr, "av_frame_alloc failed");
  if (!dv5_frame) return;

  size_t dovi_size = 0;
  AVDOVIMetadata* dovi = av_dovi_metadata_alloc(&dovi_size);
  CHECK(dovi != nullptr && dovi_size > 0, "av_dovi_metadata_alloc failed");

  AVDOVIRpuDataHeader* rpu_hdr = av_dovi_get_header(dovi);
  AVDOVIDataMapping* rpu_map = av_dovi_get_mapping(dovi);
  AVDOVIColorMetadata* rpu_col = av_dovi_get_color(dovi);

  rpu_hdr->vdr_rpu_profile = 5;
  rpu_hdr->bl_bit_depth = 10;
  rpu_hdr->coef_log2_denom = 23;
  rpu_hdr->bl_video_full_range_flag = 1;

  // Identity 10-bit RPU polynomial reshaping curve across [0..1023]
  for (int c = 0; c < 3; ++c) {
    rpu_map->curves[c].num_pivots = 2;
    rpu_map->curves[c].pivots[0] = 0;
    rpu_map->curves[c].pivots[1] = 1023;
    rpu_map->curves[c].mapping_idc[0] = AV_DOVI_MAPPING_POLYNOMIAL;
    rpu_map->curves[c].poly_order[0] = 1;
    rpu_map->curves[c].poly_coef[0][0] = 0;
    rpu_map->curves[c].poly_coef[0][1] = (1LL << 23);  // slope = 1.0
  }

  rpu_col->signal_color_space = 2;  // Dolby IPT-PQ-c2
  rpu_col->signal_full_range_flag = 1;
  rpu_col->source_max_pq = 3696;    // ~4000 nits mastering
  rpu_col->source_min_pq = 7;

  dovi->num_ext_blocks = 2;
  AVDOVIDmData* ext0 = av_dovi_get_ext(dovi, 0);
  ext0->level = 1;
  ext0->l1.max_pq = 3079;  // ~1000 nits scene MaxCLL
  ext0->l1.avg_pq = 2150;  // ~120 nits scene average
  AVDOVIDmData* ext1 = av_dovi_get_ext(dovi, 1);
  ext1->level = 2;
  ext1->l2.target_max_pq = 2851;  // ~600 nits target
  ext1->l2.trim_slope = 2148;
  ext1->l2.trim_offset = 2048;
  ext1->l2.trim_power = 2048;
  ext1->l2.trim_chroma_weight = 2048;
  ext1->l2.trim_saturation_gain = 2100;

  AVFrameSideData* sd = av_frame_new_side_data(
      dv5_frame,
      AV_FRAME_DATA_DOVI_METADATA,
      dovi_size);
  CHECK(sd != nullptr, "av_frame_new_side_data failed");
  if (sd) {
    std::memcpy(sd->data, dovi, dovi_size);
  }

  const dw_hdr_format_t detected_dv5 = dongwen::detect_hdr_format(nullptr, dv5_frame);
  CHECK(detected_dv5 == DW_HDR_DOVI_P5, "detect_hdr_format must identify DV Profile 5 from RPU");

  dongwen::StaticHdrMetadata shdr{};
  dongwen::HdrDoviFrameParams params_dv5{};
  dongwen::build_hdr_dovi_frame_params(nullptr, dv5_frame, detected_dv5, shdr, 600.0, &params_dv5);
  CHECK(params_dv5.has_dovi_rpu, "DV P5 params must mark RPU active");
  CHECK(params_dv5.is_dovi_ipt_pq, "DV P5 params must enable IPTPQc2 pipeline");
  CHECK(params_dv5.reshape_active, "DV P5 params must activate 1024-sample 16-bit RPU LUT");
  CHECK(params_dv5.has_l2_trim, "DV P5 params must parse RPU Level 2 trim");
  CHECK(std::abs(params_dv5.scene_max_nits - 1000.0) < 15.0, "DV P5 L1 scene_max_nits mismatch");

  // Verify neutral D65 203-nit white in DV P5 IPTPQc2 (I = PQ(203 nits), P = 0.5, T = 0.5)
  // reconstructs pure achromatic 203-nit linear BT.2020 RGB with ZERO purple/green tint!
  const float i_203 = static_cast<float>(dongwen::st2084_linear_to_pq(203.0 / 10000.0));
  float bt2020_rgb[3]{};
  dongwen::evaluate_hdr_dovi_to_linear_bt2020_ref(params_dv5, i_203, 0.5f, 0.5f, bt2020_rgb);
  const float r_nits = bt2020_rgb[0] * 10000.0f;
  const float g_nits = bt2020_rgb[1] * 10000.0f;
  const float b_nits = bt2020_rgb[2] * 10000.0f;
  CHECK(std::abs(r_nits - 203.0f) < 3.0f &&
        std::abs(g_nits - 203.0f) < 3.0f &&
        std::abs(b_nits - 203.0f) < 3.0f,
        "DV P5 IPTPQc2 reference white must preserve exact 203 nits without purple/green shift");

  // 3. Construct Dolby Vision Profile 8 (BT.2020 PQ + 3D MMR chroma reshaping + Level 6 MaxCLL)
  rpu_hdr->vdr_rpu_profile = 8;
  rpu_col->signal_color_space = 0;  // YCbCr BT.2020 PQ
  rpu_map->curves[1].mapping_idc[0] = AV_DOVI_MAPPING_MMR;
  rpu_map->curves[1].mmr_order[0] = 1;
  rpu_map->curves[1].mmr_constant[0] = 0;
  rpu_map->curves[1].mmr_coef[0][0][1] = (1LL << 23);  // 1.0 * c1
  ext0->level = 6;
  ext0->l6.max_luminance = 4000;
  ext0->l6.max_cll = 1450;
  ext0->l6.max_fall = 280;
  if (sd) {
    std::memcpy(sd->data, dovi, dovi_size);
  }

  const dw_hdr_format_t detected_dv8 = dongwen::detect_hdr_format(nullptr, dv5_frame);
  CHECK(detected_dv8 == DW_HDR_DOVI_P8, "detect_hdr_format must identify DV Profile 8 from RPU");

  dongwen::HdrDoviFrameParams params_dv8{};
  dongwen::build_hdr_dovi_frame_params(nullptr, dv5_frame, detected_dv8, shdr, 1000.0, &params_dv8);
  CHECK(!params_dv8.is_dovi_ipt_pq, "DV P8 must stay on BT.2020 YCbCr PQ matrix");
  CHECK(params_dv8.has_mmr_cb, "DV P8 3D MMR chroma curve must be extracted");
  CHECK(std::abs(params_dv8.scene_max_nits - 1450.0) < 1.0, "DV P8 L6 MaxCLL mismatch");

  av_free(dovi);
  av_frame_free(&dv5_frame);
  std::cout << "[INFO] Verified HDR10 ST.2084 PQ + Dolby Vision P5 (IPTPQc2) & P8 RPU math ("
            << "203-nit D65 -> R=" << r_nits << ", G=" << g_nits << ", B=" << b_nits << " nits)"
            << std::endl;
}

void test_pgs_bitmap_subtitle_compositor() {
  // Construct a synthetic 2-region Blu-ray HDMV_PGS_SUBTITLE AVSubtitle on a 3840x2160 4K canvas:
  // Rect 0: Top bilingual English line at (1200, 1820, 4x2) with semi-transparent black shadow (idx 1)
  // Rect 1: Bottom Simplified Chinese line at (1100, 1900, 6x2) with crisp white glyph (idx 2)
  uint32_t palette[256]{};
  palette[0] = 0x00000000u;  // Transparent
  palette[1] = 0x80102030u;  // 50% alpha dark shadow (A=0x80, R=0x10, G=0x20, B=0x30)
  palette[2] = 0xFFF5FAFFu;  // Opaque cinema white (A=0xFF, R=0xF5, G=0xFA, B=0xFF)

  uint8_t idx_r0[8] = {
      1, 1, 1, 1,
      0, 2, 2, 0,
  };
  uint8_t idx_r1[12] = {
      2, 2, 2, 2, 2, 2,
      1, 1, 1, 1, 1, 1,
  };

  AVSubtitleRect r0{};
  r0.type = SUBTITLE_BITMAP;
  r0.x = 1200;
  r0.y = 1820;
  r0.w = 4;
  r0.h = 2;
  r0.nb_colors = 256;
  r0.data[0] = idx_r0;
  r0.linesize[0] = 4;
  r0.data[1] = reinterpret_cast<uint8_t*>(palette);

  AVSubtitleRect r1{};
  r1.type = SUBTITLE_BITMAP;
  r1.x = 1100;
  r1.y = 1900;
  r1.w = 6;
  r1.h = 2;
  r1.nb_colors = 256;
  r1.data[0] = idx_r1;
  r1.linesize[0] = 6;
  r1.data[1] = reinterpret_cast<uint8_t*>(palette);

  AVSubtitleRect* rects[2] = {&r0, &r1};
  AVSubtitle sub{};
  sub.format = 0;
  sub.num_rects = 2;
  sub.rects = rects;

  dongwen::RgbaSubtitleBitmap bmp;
  const bool ok = dongwen::composite_subtitle_bitmaps(sub, 3840, 2160, &bmp);
  CHECK(ok, "composite_subtitle_bitmaps should succeed on multi-rect PGS subtitle");
  CHECK(bmp.canvas_width == 3840 && bmp.canvas_height == 2160, "PGS 4K canvas size mismatch");
  CHECK(bmp.x == 1100 && bmp.y == 1820, "PGS tight bounding-box origin mismatch");
  CHECK(bmp.width == 104 && bmp.height == 82, "PGS tight bounding-box dimensions mismatch");

  // Sample pixel at (1200, 1820) -> relative (100, 0) = palette[1] (R=0x10, G=0x20, B=0x30, A=0x80)
  const size_t off_shadow = (0u * static_cast<size_t>(bmp.width) + 100u) * 4u;
  CHECK(bmp.rgba[off_shadow + 0] == 0x10 &&
        bmp.rgba[off_shadow + 1] == 0x20 &&
        bmp.rgba[off_shadow + 2] == 0x30 &&
        bmp.rgba[off_shadow + 3] == 0x80,
        "PGS ARGB -> straight RGBA8888 shadow pixel conversion mismatch");

  // Sample pixel at (1100, 1900) -> relative (0, 80) = palette[2] (R=0xF5, G=0xFA, B=0xFF, A=0xFF)
  const size_t off_white = (80u * static_cast<size_t>(bmp.width) + 0u) * 4u;
  CHECK(bmp.rgba[off_white + 0] == 0xF5 &&
        bmp.rgba[off_white + 1] == 0xFA &&
        bmp.rgba[off_white + 2] == 0xFF &&
        bmp.rgba[off_white + 3] == 0xFF,
        "PGS ARGB -> straight RGBA8888 white glyph conversion mismatch");

  // Verify PGS Clear Display Set (num_rects == 0) returns false cleanly
  AVSubtitle clear_sub{};
  clear_sub.num_rects = 0;
  dongwen::RgbaSubtitleBitmap clear_bmp;
  CHECK(!dongwen::composite_subtitle_bitmaps(clear_sub, 1920, 1080, &clear_bmp),
        "PGS Clear Display Set must return empty bitmap");
  std::cout << "[INFO] Verified Blu-ray HDMV_PGS_SUBTITLE PAL8 -> RGBA8888 multi-region compositor"
            << std::endl;
}

std::vector<uint8_t> build_mpls_bytes() {
  // Valid BDMV MPLS0200 playlist referencing 00001.M2TS with 2 PlayListMark chapters (0.0s, 1.2s)
  std::vector<uint8_t> buf(140, 0);
  std::memcpy(buf.data(), "MPLS0200", 8);
  const uint32_t pl_off = 64;
  const uint32_t pm_off = 98;
  wr_be32(buf.data() + 8, pl_off);
  wr_be32(buf.data() + 12, pm_off);

  // PlayList section at 64
  wr_be32(buf.data() + pl_off, 30);      // length
  wr_be16(buf.data() + pl_off + 6, 1);   // num_items = 1
  wr_be16(buf.data() + pl_off + 8, 0);   // num_subpaths = 0

  // PlayItem at 74
  wr_be16(buf.data() + 74, 22);          // item_len = 22
  uint8_t* item = buf.data() + 76;
  std::memcpy(item, "00001M2TS", 9);
  const uint32_t in_45k = 45000;         // 1.0s
  const uint32_t out_45k = 45000 * 4;    // 4.0s -> 3.0s duration
  wr_be32(item + 12, in_45k);
  wr_be32(item + 16, out_45k);

  // PlayListMark section at 98 (2 entry-mark chapters)
  wr_be32(buf.data() + pm_off, 30);
  wr_be16(buf.data() + pm_off + 4, 2);

  uint8_t* m0 = buf.data() + pm_off + 6;
  m0[1] = 0x01;                          // Entry-mark
  wr_be16(m0 + 2, 0);                    // ref PlayItem 0
  wr_be32(m0 + 4, in_45k);               // Chapter 1 @ 0.0s

  uint8_t* m1 = buf.data() + pm_off + 20;
  m1[1] = 0x01;                          // Entry-mark
  wr_be16(m1 + 2, 0);                    // ref PlayItem 0
  wr_be32(m1 + 4, in_45k + 54000);       // Chapter 2 @ 1.2s
  return buf;
}

void append_udf_fid(
    std::vector<uint8_t>* dir_payload,
    const std::string& ascii_name,
    bool is_dir,
    uint32_t icb_lbn,
    uint16_t icb_part_ref) {
  const uint8_t len_fi = static_cast<uint8_t>(1 + ascii_name.size());  // OSTA CS0 8-bit prefix + chars
  const size_t rec_len = (38u + len_fi + 3u) & ~static_cast<size_t>(3u);
  const size_t base = dir_payload->size();
  dir_payload->resize(base + rec_len, 0);
  uint8_t* p = dir_payload->data() + base;
  wr_le16(p, 257);  // Tag 257 = File Identifier Descriptor
  p[18] = is_dir ? 0x02u : 0x00u;
  p[19] = len_fi;
  wr_le32(p + 20, 2048);
  wr_le32(p + 24, icb_lbn);
  wr_le16(p + 28, icb_part_ref);
  wr_le16(p + 36, 0);  // len_iu
  p[38] = 8;           // OSTA CS0 comp_id = 8 (uncompressed 8-bit)
  std::memcpy(p + 39, ascii_name.data(), ascii_name.size());
}

void write_udf_inline_fe(
    uint8_t* sec,
    bool is_dir,
    const std::vector<uint8_t>& inline_bytes) {
  std::memset(sec, 0, 2048);
  wr_le16(sec, 261);                       // Tag 261 = File Entry
  sec[27] = is_dir ? 4 : 5;                // 4 = Directory, 5 = Regular File
  wr_le16(sec + 34, 3);                    // ad_type = 3 (inline data)
  wr_le64(sec + 56, inline_bytes.size());  // info_len
  wr_le32(sec + 168, 0);                   // len_ea
  wr_le32(sec + 172, static_cast<uint32_t>(inline_bytes.size()));
  std::memcpy(sec + 176, inline_bytes.data(), inline_bytes.size());
}

bool build_synthetic_udf250_bluray_iso(
    const std::string& m2ts_path,
    const std::string& out_iso_path) {
  std::ifstream in(m2ts_path, std::ios::binary);
  if (!in) return false;
  const std::vector<uint8_t> m2ts((std::istreambuf_iterator<char>(in)),
                                  std::istreambuf_iterator<char>());
  if (m2ts.empty()) return false;

  const uint32_t m2ts_sectors = static_cast<uint32_t>((m2ts.size() + 2047u) / 2048u);
  const uint32_t total_sectors = std::max<uint32_t>(320u, 120u + m2ts_sectors + 16u);
  std::vector<uint8_t> iso(static_cast<size_t>(total_sectors) * 2048u, 0);
  auto sector = [&](uint32_t lba) -> uint8_t* {
    return iso.data() + static_cast<size_t>(lba) * 2048u;
  };

  // AVDP (Tag 2) at LBA 256 -> MVDS at LBA 32 (4 sectors)
  wr_le16(sector(256), 2);
  wr_le32(sector(256) + 16, 4 * 2048);
  wr_le32(sector(256) + 20, 32);

  // Partition Descriptor (Tag 5) at LBA 32 -> Physical Partition #0 starts at LBA 64
  wr_le16(sector(32), 5);
  wr_le16(sector(32) + 22, 0);
  wr_le32(sector(32) + 188, 64);
  wr_le32(sector(32) + 192, total_sectors - 64);

  // Logical Volume Descriptor (Tag 6) at LBA 33 with UDF 2.50 Metadata Partition (part_ref = 1)
  uint8_t* lvd = sector(33);
  wr_le16(lvd, 6);
  wr_le32(lvd + 212, 2048);
  wr_le32(lvd + 252, 0);   // FSD at virtual LBN 0
  wr_le16(lvd + 256, 1);   // FSD on Metadata Partition (part_ref = 1)
  wr_le32(lvd + 264, 70);  // map_table_len = 6 + 64
  wr_le32(lvd + 268, 2);   // num_maps = 2
  // Map 0: Type 1 physical partition 0
  lvd[440] = 1;
  lvd[441] = 6;
  wr_le16(lvd + 444, 0);
  // Map 1: Type 2 "*UDF Metadata Partition" -> Metadata File at phys LBN 1 (LBA 65)
  uint8_t* pm1 = lvd + 446;
  pm1[0] = 2;
  pm1[1] = 64;
  std::memcpy(pm1 + 5, "*UDF Metadata Partition", 23);
  wr_le16(pm1 + 38, 0);    // phys_part_num = 0
  wr_le32(pm1 + 40, 1);    // metadata_file_lbn = 1 (LBA 64 + 1 = 65)

  // Terminating Descriptor (Tag 8) at LBA 34
  wr_le16(sector(34), 8);

  // Metadata File Extended File Entry (Tag 266) at LBA 65 -> extent of 16 sectors at phys LBN 10 (LBA 74)
  uint8_t* mfe = sector(65);
  wr_le16(mfe, 266);
  mfe[27] = 250;
  wr_le16(mfe + 34, 0);             // short_ad
  wr_le64(mfe + 56, 16 * 2048);     // info_len
  wr_le32(mfe + 208, 0);            // len_ea
  wr_le32(mfe + 212, 8);            // len_ad
  wr_le32(mfe + 216, 16 * 2048);    // short_ad length
  wr_le32(mfe + 220, 10);           // short_ad LBN = 10 -> LBA 74..89

  // Virtual Metadata Partition (vLBN k = LBA 74 + k):
  // vLBN 0 (LBA 74): FSD (Tag 256) -> Root Dir at vLBN 1, part_ref 1
  wr_le16(sector(74), 256);
  wr_le32(sector(74) + 404, 1);
  wr_le16(sector(74) + 408, 1);

  // vLBN 1 (LBA 75): Root Dir -> BDMV (vLBN 2)
  std::vector<uint8_t> root_fids;
  append_udf_fid(&root_fids, "BDMV", true, 2, 1);
  write_udf_inline_fe(sector(75), true, root_fids);

  // vLBN 2 (LBA 76): BDMV Dir -> PLAYLIST (vLBN 3), STREAM (vLBN 4)
  std::vector<uint8_t> bdmv_fids;
  append_udf_fid(&bdmv_fids, "PLAYLIST", true, 3, 1);
  append_udf_fid(&bdmv_fids, "STREAM", true, 4, 1);
  write_udf_inline_fe(sector(76), true, bdmv_fids);

  // vLBN 3 (LBA 77): PLAYLIST Dir -> 00800.MPLS (vLBN 5)
  std::vector<uint8_t> pl_fids;
  append_udf_fid(&pl_fids, "00800.MPLS", false, 5, 1);
  write_udf_inline_fe(sector(77), true, pl_fids);

  // vLBN 4 (LBA 78): STREAM Dir -> 00001.M2TS (vLBN 6)
  std::vector<uint8_t> st_fids;
  append_udf_fid(&st_fids, "00001.M2TS", false, 6, 1);
  write_udf_inline_fe(sector(78), true, st_fids);

  // vLBN 5 (LBA 79): 00800.MPLS File Entry (inline)
  write_udf_inline_fe(sector(79), false, build_mpls_bytes());

  // vLBN 6 (LBA 80): 00001.M2TS File Entry (long_ad -> phys part_ref 0, phys LBN 40 = LBA 104)
  uint8_t* sfe = sector(80);
  wr_le16(sfe, 261);
  sfe[27] = 5;
  wr_le16(sfe + 34, 1);  // ad_type = 1 (long_ad, 16 bytes)
  wr_le64(sfe + 56, m2ts.size());
  wr_le32(sfe + 168, 0);
  wr_le32(sfe + 172, 16);
  wr_le32(sfe + 176, static_cast<uint32_t>(m2ts.size()));
  wr_le32(sfe + 180, 40);  // phys LBN 40 -> LBA 64 + 40 = 104
  wr_le16(sfe + 184, 0);   // part_ref = 0 (physical partition)

  std::memcpy(sector(104), m2ts.data(), m2ts.size());

  std::ofstream out(out_iso_path, std::ios::binary | std::ios::trunc);
  if (!out) return false;
  out.write(reinterpret_cast<const char*>(iso.data()), static_cast<std::streamsize>(iso.size()));
  return out.good();
}

void test_bluray_iso_playback(const char* m2ts_path) {
  const std::string iso_path = std::string(m2ts_path) + ".udf250_test.iso";
  const bool built = build_synthetic_udf250_bluray_iso(m2ts_path, iso_path);
  CHECK(built, "Failed to synthesize UDF 2.50 Blu-ray .iso test image");
  if (!built) return;

  dw_config_t cfg{};
  dw_config_init_default(&cfg);
  cfg.hw_mode = DW_HW_FORCE_SW;
  cfg.max_output_width = 640;
  cfg.max_output_height = 360;

  dw_player_t* p = dw_player_create(&cfg);
  CHECK(p != nullptr, "dw_player_create for ISO failed");
  if (!p) return;

  FramePushStats frame_stats;
  AudioStats audio_stats;
  dw_player_set_frame_ready_callback(p, &on_frame_ready, &frame_stats);
  dw_player_set_audio_callback(p, &on_audio_pcm, &audio_stats);

  CHECK(dw_player_open_async(p, iso_path.c_str(), nullptr, 0, 1) == 0,
        "dw_player_open_async on UDF 2.50 .iso failed");

  bool opened = false;
  for (int i = 0; i < 100 && !opened; ++i) {
    dw_event_t ev{};
    while (dw_player_poll_event(p, &ev) == 1) {
      if (ev.type == DW_EVENT_OPENED) opened = true;
    }
    if (!opened) std::this_thread::sleep_for(std::chrono::milliseconds(15));
  }
  CHECK(opened, "UDF 2.50 Blu-ray .iso failed to emit DW_EVENT_OPENED");

  if (opened) {
    CHECK(dw_player_get_title_count(p) == 1, "Expected 1 MPLS title in Blu-ray ISO");
    dw_title_info_t ti{};
    CHECK(dw_player_get_title_info(p, 0, &ti) == 0, "dw_player_get_title_info failed");
    CHECK(ti.playlist_id == 800, "Expected playlist_id == 800 (00800.mpls)");
    CHECK(ti.chapter_count == 2, "Expected 2 PlayListMark chapters in 00800.mpls");

    CHECK(dw_player_get_chapter_count(p) == 2, "Expected 2 chapters exposed by player");
    dw_chapter_info_t ch1{};
    CHECK(dw_player_get_chapter_info(p, 1, &ch1) == 0, "dw_player_get_chapter_info(1) failed");
    CHECK(std::abs(ch1.start_us - 1200000) < 50000, "Chapter 2 start timestamp should be ~1.2s");

    for (int i = 0; i < 80 && frame_stats.pushes.load() == 0; ++i) {
      std::this_thread::sleep_for(std::chrono::milliseconds(20));
    }
    CHECK(frame_stats.pushes.load() >= 1, "Expected decoded video frames from UDF 2.50 Blu-ray .iso");

    dw_video_info_t vi{};
    CHECK(dw_player_get_video_info(p, &vi) == 0, "video_info on Blu-ray ISO failed");
    CHECK(vi.is_iso_disc == 1, "dw_video_info_t.is_iso_disc must be 1 for .iso playback");
    std::cout << "[INFO] Played UDF 2.50 Blu-ray ISO: title='" << ti.name
              << "' | chapters=" << ti.chapter_count
              << " | frames_pushed=" << frame_stats.pushes.load() << std::endl;
  }

  dw_player_close(p);
  dw_player_destroy(p);
  std::remove(iso_path.c_str());
}

void test_media_playback(const char* media_path) {
  dw_config_t cfg{};
  dw_config_init_default(&cfg);
  cfg.hw_mode = DW_HW_FORCE_SW;
  cfg.buffer_budget_mb = 32;
  cfg.max_output_width = 640;
  cfg.max_output_height = 360;

  dw_player_t* p = dw_player_create(&cfg);
  CHECK(p != nullptr, "dw_player_create failed");
  if (!p) return;

  AudioStats audio_stats;
  FramePushStats frame_stats;
  dw_player_set_audio_callback(p, &on_audio_pcm, &audio_stats);
  dw_player_set_frame_ready_callback(p, &on_frame_ready, &frame_stats);

  CHECK(dw_player_has_first_frame(p) == 0, "has_first_frame must be 0 before opening media");
  CHECK(dw_player_set_display_hdr_capabilities(p, 1, 1200.0, 0.005, 203.0) == 0,
        "set_display_hdr_capabilities failed");
  dw_subtitle_bitmap_t empty_bmp{};
  CHECK(dw_player_copy_active_subtitle_bitmap(p, nullptr, 0, &empty_bmp) == 0,
        "copy_active_subtitle_bitmap must return 0 when no PGS bitmap is active");

  CHECK(dw_player_set_hdr_output_mode(p, DW_HDR_OUTPUT_AUTO_PASSTHROUGH) == 0,
        "set_hdr_output_mode failed");
  CHECK(dw_player_set_tone_map_curve(p, DW_TONEMAP_SPLINE) == 0,
        "set_tone_map_curve failed");

  CHECK(dw_player_open(p, "/nonexistent/dongwen_missing.mkv", nullptr, 0, 1) < 0,
        "Missing file should return error");
  CHECK(dw_player_get_state(p) == DW_STATE_ERROR, "State should be ERROR on missing file");

  const auto t0 = std::chrono::steady_clock::now();
  const int32_t async_rc = dw_player_open_async(p, media_path, nullptr, 0, 1);
  const auto open_call_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                                std::chrono::steady_clock::now() - t0)
                                .count();
  CHECK(async_rc == 0, "dw_player_open_async failed");
  CHECK(open_call_ms < 200, "dw_player_open_async must not block caller");

  bool opened_event = false;
  for (int i = 0; i < 80 && !opened_event; ++i) {
    dw_event_t ev{};
    while (dw_player_poll_event(p, &ev) == 1) {
      if (ev.type == DW_EVENT_OPENED) opened_event = true;
    }
    if (!opened_event) std::this_thread::sleep_for(std::chrono::milliseconds(15));
  }
  CHECK(opened_event, "Expected DW_EVENT_OPENED from async open");
  if (!opened_event) {
    dw_player_destroy(p);
    return;
  }

  const int64_t dur_us = dw_player_get_duration_us(p);
  CHECK(dur_us >= 1500000, "Expected duration >= 1.5s");
  std::cout << "[INFO] Async-opened " << media_path << " in " << open_call_ms
            << "ms (call time) | duration_ms=" << (dur_us / 1000) << std::endl;

  const int32_t tc = dw_player_get_track_count(p);
  CHECK(tc >= 2, "Expected at least video + audio tracks");
  int video_tracks = 0;
  int audio_tracks = 0;
  int sub_tracks = 0;
  int first_sub_idx = -1;
  int second_audio_idx = -1;
  for (int32_t i = 0; i < tc; ++i) {
    dw_track_info_t t{};
    CHECK(dw_player_get_track_info(p, i, &t) == 0, "track_info failed");
    if (t.type == DW_TRACK_VIDEO) ++video_tracks;
    if (t.type == DW_TRACK_AUDIO) {
      ++audio_tracks;
      if (audio_tracks == 2) second_audio_idx = t.stream_index;
    }
    if (t.type == DW_TRACK_SUBTITLE) {
      ++sub_tracks;
      if (first_sub_idx < 0) first_sub_idx = t.stream_index;
    }
  }
  CHECK(video_tracks >= 1, "Expected >= 1 video track");
  CHECK(audio_tracks >= 1, "Expected >= 1 audio track");

  for (int i = 0; i < 60 && frame_stats.pushes.load() == 0; ++i) {
    std::this_thread::sleep_for(std::chrono::milliseconds(20));
  }
  CHECK(frame_stats.pushes.load() >= 1, "Expected frame_ready push callback");
  CHECK(dw_player_has_first_frame(p) == 1, "has_first_frame must turn 1 once first video frame renders");
  CHECK(frame_stats.width.load() == 640 && frame_stats.height.load() == 360,
        "Unexpected pushed frame dimensions");

  std::vector<uint8_t> rgba(640 * 360 * 4);
  dw_frame_view_t meta{};
  CHECK(dw_player_copy_video_frame(p, rgba.data(), static_cast<int32_t>(rgba.size()), &meta) == 1,
        "copy_video_frame failed");
  std::vector<uint8_t> low_res(256 * 144 * 4);
  CHECK(dw_player_capture_low_res_rgba(p, 256, 144, low_res.data(),
                                       static_cast<int32_t>(low_res.size())) == 1,
        "Low-res RGBA capture failed");
  CHECK(low_res[3] == 255, "Low-res RGBA alpha must be opaque");

  dw_video_info_t vi{};
  CHECK(dw_player_get_video_info(p, &vi) == 0, "video_info failed");
  CHECK(std::strstr(vi.pipeline_label, "Dongwen Core 3.0") != nullptr,
        "pipeline_label should be branded Dongwen Core 3.0");

  for (int i = 0; i < 40 && audio_stats.callbacks.load() == 0; ++i) {
    std::this_thread::sleep_for(std::chrono::milliseconds(25));
  }
  CHECK(audio_stats.callbacks.load() > 0, "Expected audio PCM callbacks");
  CHECK(dw_player_set_rate(p, 2.0) == 0, "set_rate(2.0) failed");
  const int64_t frames_before = audio_stats.frames.load();
  std::this_thread::sleep_for(std::chrono::milliseconds(160));
  CHECK(audio_stats.frames.load() > frames_before, "WSOLA 2.0x tempo should continue emitting PCM");
  CHECK(dw_player_set_rate(p, 1.0) == 0, "set_rate(1.0) failed");

  if (sub_tracks > 0) {
    char sub_buf[512]{};
    bool got_sub = false;
    for (int i = 0; i < 40; ++i) {
      if (dw_player_get_active_subtitle(p, sub_buf, sizeof(sub_buf)) > 0) {
        got_sub = true;
        break;
      }
      std::this_thread::sleep_for(std::chrono::milliseconds(25));
    }
    CHECK(got_sub, "Expected decoded embedded subtitle cue");
    std::cout << "[INFO] Decoded subtitle: " << sub_buf << std::endl;
  }

  CHECK(dw_player_pause(p) == 0, "pause failed");
  CHECK(dw_player_get_state(p) == DW_STATE_PAUSED, "Expected PAUSED state");
  const int64_t paused_pos_a = dw_player_get_position_us(p);
  std::this_thread::sleep_for(std::chrono::milliseconds(120));
  CHECK(dw_player_get_position_us(p) == paused_pos_a, "Clock must not advance while paused");

  const int64_t seek_target = dur_us / 2;
  CHECK(dw_player_seek(p, seek_target) == 0, "seek failed");
  std::this_thread::sleep_for(std::chrono::milliseconds(150));
  const int64_t after_seek = dw_player_get_position_us(p);
  CHECK(after_seek >= seek_target - 500000 && after_seek <= seek_target + 500000,
        "Position after seek out of range");

  if (first_sub_idx >= 0) {
    CHECK(dw_player_select_track(p, DW_TRACK_SUBTITLE, first_sub_idx) == 0, "select sub failed");
    CHECK(dw_player_select_track(p, DW_TRACK_SUBTITLE, -1) == 0, "disable sub failed");
  }
  if (second_audio_idx >= 0) {
    CHECK(dw_player_select_track(p, DW_TRACK_AUDIO, second_audio_idx) == 0, "select audio 2 failed");
  }

  dw_player_close(p);
  CHECK(dw_player_has_first_frame(p) == 0, "has_first_frame must reset to 0 after close");
  CHECK(dw_player_get_state(p) == DW_STATE_IDLE, "State should be IDLE after close");
  dw_player_destroy(p);
}

}  // namespace

int main(int argc, char** argv) {
  test_abi_and_probe();
  test_hdr_and_dolby_vision_math();
  test_pgs_bitmap_subtitle_compositor();

  const char* sample = (argc >= 2) ? argv[1] : std::getenv("DONGWEN_TEST_MEDIA");
  if (sample && sample[0] != '\0') {
    test_media_playback(sample);
  } else {
    std::cout << "[WARN] No DONGWEN_TEST_MEDIA provided; skipping MKV playback test" << std::endl;
  }

  const char* sample_m2ts = std::getenv("DONGWEN_TEST_M2TS");
  if (sample_m2ts && sample_m2ts[0] != '\0') {
    test_bluray_iso_playback(sample_m2ts);
  } else {
    std::cout << "[WARN] No DONGWEN_TEST_M2TS provided; skipping Blu-ray ISO test" << std::endl;
  }

  if (g_failures == 0) {
    std::cout << "[PASS] All Dongwen Core v3 tests passed!" << std::endl;
    return 0;
  }
  std::cerr << "[FAIL] " << g_failures << " check(s) failed." << std::endl;
  return 1;
}
