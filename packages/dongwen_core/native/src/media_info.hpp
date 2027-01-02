#ifndef DONGWEN_CORE_MEDIA_INFO_HPP_
#define DONGWEN_CORE_MEDIA_INFO_HPP_

#include <cstdint>
#include <string>
#include <vector>

extern "C" {
#include <libavformat/avformat.h>
}

#include "dongwen_core.h"

namespace dongwen {

bool is_bitmap_subtitle_codec_id(AVCodecID codec_id);
int32_t detect_bit_depth(const AVCodecParameters* par);
dw_hdr_format_t detect_hdr_format(const AVStream* stream, const AVFrame* frame = nullptr);
std::string format_hdr_label(dw_hdr_format_t fmt, int32_t bit_depth);
std::vector<dw_track_info_t> extract_tracks(const AVFormatContext* fmt_ctx);
std::vector<dw_chapter_info_t> extract_chapters(
    const AVFormatContext* fmt_ctx,
    int64_t start_offset_us = 0);
double compute_stream_fps(const AVStream* stream);

}  // namespace dongwen

#endif  // DONGWEN_CORE_MEDIA_INFO_HPP_
