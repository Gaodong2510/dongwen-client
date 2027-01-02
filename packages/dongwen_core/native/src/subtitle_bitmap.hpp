#ifndef DONGWEN_CORE_SUBTITLE_BITMAP_HPP_
#define DONGWEN_CORE_SUBTITLE_BITMAP_HPP_

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <vector>

extern "C" {
#include <libavcodec/avcodec.h>
}

namespace dongwen {

struct RgbaSubtitleBitmap {
  int32_t canvas_width = 0;
  int32_t canvas_height = 0;
  int32_t x = 0;
  int32_t y = 0;
  int32_t width = 0;
  int32_t height = 0;
  std::vector<uint8_t> rgba;  // Packed straight RGBA8888 (width * height * 4)

  bool empty() const { return width <= 0 || height <= 0 || rgba.empty(); }
};

/**
 * Composites all SUBTITLE_BITMAP rectangles from an FFmpeg AVSubtitle (HDMV PGS,
 * DVD VobSub, DVB, XSUB) into a tight bounding-box straight-alpha RGBA8888 buffer.
 * FFmpeg PAL8 stores palette entries as native-endian 0xAARRGGBB uint32_t values.
 */
inline bool composite_subtitle_bitmaps(
    const AVSubtitle& sub,
    int32_t hint_canvas_w,
    int32_t hint_canvas_h,
    RgbaSubtitleBitmap* out_bmp) {
  if (!out_bmp) return false;
  *out_bmp = RgbaSubtitleBitmap{};
  if (sub.num_rects == 0 || !sub.rects) return false;

  int32_t canvas_w = hint_canvas_w > 0 ? hint_canvas_w : 1920;
  int32_t canvas_h = hint_canvas_h > 0 ? hint_canvas_h : 1080;

  for (unsigned int i = 0; i < sub.num_rects; ++i) {
    const AVSubtitleRect* r = sub.rects[i];
    if (!r || r->type != SUBTITLE_BITMAP || r->w <= 0 || r->h <= 0 || !r->data[0] || !r->data[1]) {
      continue;
    }
    const int32_t rx_end = std::max<int32_t>(0, r->x) + r->w;
    const int32_t ry_end = std::max<int32_t>(0, r->y) + r->h;
    if (rx_end > canvas_w) {
      canvas_w = (rx_end <= 1920) ? 1920 : ((rx_end <= 3840) ? 3840 : rx_end);
    }
    if (ry_end > canvas_h) {
      canvas_h = (ry_end <= 1080) ? 1080 : ((ry_end <= 2160) ? 2160 : ry_end);
    }
  }

  canvas_w = std::clamp<int32_t>(canvas_w, 64, 7680);
  canvas_h = std::clamp<int32_t>(canvas_h, 64, 4320);

  int32_t min_x = canvas_w;
  int32_t min_y = canvas_h;
  int32_t max_x = 0;
  int32_t max_y = 0;
  bool any_rect = false;

  for (unsigned int i = 0; i < sub.num_rects; ++i) {
    const AVSubtitleRect* r = sub.rects[i];
    if (!r || r->type != SUBTITLE_BITMAP || r->w <= 0 || r->h <= 0 || !r->data[0] || !r->data[1]) {
      continue;
    }
    const int32_t x0 = std::clamp<int32_t>(r->x, 0, canvas_w);
    const int32_t y0 = std::clamp<int32_t>(r->y, 0, canvas_h);
    const int32_t x1 = std::clamp<int32_t>(r->x + r->w, 0, canvas_w);
    const int32_t y1 = std::clamp<int32_t>(r->y + r->h, 0, canvas_h);
    if (x1 <= x0 || y1 <= y0) continue;

    min_x = std::min(min_x, x0);
    min_y = std::min(min_y, y0);
    max_x = std::max(max_x, x1);
    max_y = std::max(max_y, y1);
    any_rect = true;
  }

  if (!any_rect || max_x <= min_x || max_y <= min_y) return false;

  const int32_t out_w = max_x - min_x;
  const int32_t out_h = max_y - min_y;
  const size_t total_bytes =
      static_cast<size_t>(out_w) * static_cast<size_t>(out_h) * 4u;
  if (total_bytes == 0 || total_bytes > 64u * 1024u * 1024u) return false;

  out_bmp->canvas_width = canvas_w;
  out_bmp->canvas_height = canvas_h;
  out_bmp->x = min_x;
  out_bmp->y = min_y;
  out_bmp->width = out_w;
  out_bmp->height = out_h;
  out_bmp->rgba.assign(total_bytes, 0);

  bool has_visible_pixel = false;
  for (unsigned int i = 0; i < sub.num_rects; ++i) {
    const AVSubtitleRect* r = sub.rects[i];
    if (!r || r->type != SUBTITLE_BITMAP || r->w <= 0 || r->h <= 0 || !r->data[0] || !r->data[1]) {
      continue;
    }

    const uint8_t* indices = r->data[0];
    const int src_stride = r->linesize[0] > 0 ? r->linesize[0] : r->w;
    const auto* palette = reinterpret_cast<const uint32_t*>(r->data[1]);
    const int max_colors = (r->nb_colors > 0 && r->nb_colors <= 256) ? r->nb_colors : 256;

    const int32_t x0 = std::clamp<int32_t>(r->x, 0, canvas_w);
    const int32_t y0 = std::clamp<int32_t>(r->y, 0, canvas_h);
    const int32_t x1 = std::clamp<int32_t>(r->x + r->w, 0, canvas_w);
    const int32_t y1 = std::clamp<int32_t>(r->y + r->h, 0, canvas_h);
    const int32_t src_off_x = x0 - r->x;
    const int32_t src_off_y = y0 - r->y;
    const int32_t copy_w = x1 - x0;
    const int32_t copy_h = y1 - y0;

    for (int32_t row = 0; row < copy_h; ++row) {
      const uint8_t* src_row = indices + static_cast<size_t>(src_off_y + row) * src_stride + src_off_x;
      uint8_t* dst_row = out_bmp->rgba.data() +
                         (static_cast<size_t>(y0 - min_y + row) * static_cast<size_t>(out_w) +
                          static_cast<size_t>(x0 - min_x)) *
                             4u;

      for (int32_t col = 0; col < copy_w; ++col) {
        const uint8_t idx = src_row[col];
        if (idx >= max_colors) continue;
        const uint32_t argb = palette[idx];
        const uint8_t sa = static_cast<uint8_t>((argb >> 24) & 0xFFu);
        if (sa == 0) continue;

        const uint8_t sr = static_cast<uint8_t>((argb >> 16) & 0xFFu);
        const uint8_t sg = static_cast<uint8_t>((argb >> 8) & 0xFFu);
        const uint8_t sb = static_cast<uint8_t>(argb & 0xFFu);

        uint8_t* px = dst_row + static_cast<size_t>(col) * 4u;
        if (px[3] == 0 || sa == 255) {
          px[0] = sr;
          px[1] = sg;
          px[2] = sb;
          px[3] = sa;
        } else {
          // Straight-alpha Porter-Duff source-over for overlapping PGS composition objects
          const uint32_t inv_sa = 255u - sa;
          const uint32_t out_a = sa + (px[3] * inv_sa + 127u) / 255u;
          if (out_a > 0) {
            px[0] = static_cast<uint8_t>(
                (sr * sa * 255u + px[0] * px[3] * inv_sa) / (out_a * 255u));
            px[1] = static_cast<uint8_t>(
                (sg * sa * 255u + px[1] * px[3] * inv_sa) / (out_a * 255u));
            px[2] = static_cast<uint8_t>(
                (sb * sa * 255u + px[2] * px[3] * inv_sa) / (out_a * 255u));
            px[3] = static_cast<uint8_t>(std::min<uint32_t>(255u, out_a));
          }
        }
        has_visible_pixel = true;
      }
    }
  }

  if (!has_visible_pixel) {
    *out_bmp = RgbaSubtitleBitmap{};
    return false;
  }
  return true;
}

}  // namespace dongwen

#endif  // DONGWEN_CORE_SUBTITLE_BITMAP_HPP_
