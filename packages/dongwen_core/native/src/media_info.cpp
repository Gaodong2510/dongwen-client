#include "media_info.hpp"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>

extern "C" {
#include <libavcodec/codec_desc.h>
#include <libavcodec/packet.h>
#include <libavutil/dovi_meta.h>
#include <libavutil/pixdesc.h>
}

namespace dongwen {

namespace {

void copy_cstr(char* dst, size_t dst_size, const char* src) {
  if (!dst || dst_size == 0) return;
  if (!src) {
    dst[0] = '\0';
    return;
  }
  std::snprintf(dst, dst_size, "%s", src);
}

const char* dict_get_str(const AVDictionary* dict, const char* key) {
  if (!dict || !key) return nullptr;
  const AVDictionaryEntry* e = av_dict_get(dict, key, nullptr, 0);
  return (e && e->value && e->value[0] != '\0') ? e->value : nullptr;
}

}  // namespace

bool is_bitmap_subtitle_codec_id(AVCodecID codec_id) {
  switch (codec_id) {
    case AV_CODEC_ID_HDMV_PGS_SUBTITLE:
    case AV_CODEC_ID_DVD_SUBTITLE:
    case AV_CODEC_ID_DVB_SUBTITLE:
    case AV_CODEC_ID_XSUB:
    case AV_CODEC_ID_DVB_TELETEXT:
      return true;
    default:
      return false;
  }
}

int32_t detect_bit_depth(const AVCodecParameters* par) {
  if (!par) return 8;
  if (par->bits_per_raw_sample > 0) {
    return par->bits_per_raw_sample;
  }
  const AVPixFmtDescriptor* desc = av_pix_fmt_desc_get(static_cast<AVPixelFormat>(par->format));
  if (desc && desc->nb_components > 0 && desc->comp[0].depth > 0) {
    return desc->comp[0].depth;
  }
  return 8;
}

dw_hdr_format_t detect_hdr_format(const AVStream* stream, const AVFrame* frame) {
  if (frame) {
    if (const AVFrameSideData* f_dovi = av_frame_get_side_data(frame, AV_FRAME_DATA_DOVI_METADATA)) {
      if (f_dovi->data) {
        const auto* dovi_meta = reinterpret_cast<const AVDOVIMetadata*>(f_dovi->data);
        const AVDOVIRpuDataHeader* hdr = av_dovi_get_header(dovi_meta);
        const AVDOVIColorMetadata* col = av_dovi_get_color(dovi_meta);
        if (hdr) {
          if (hdr->vdr_rpu_profile == 5) return DW_HDR_DOVI_P5;
          if (hdr->vdr_rpu_profile == 7) return DW_HDR_DOVI_P7;
          if (hdr->vdr_rpu_profile == 8) return DW_HDR_DOVI_P8;
        }
        if (col && col->signal_color_space == 2) {
          return DW_HDR_DOVI_P5;
        }
      }
      if (stream && stream->codecpar) {
        const AVPacketSideData* sd = av_packet_side_data_get(
            stream->codecpar->coded_side_data,
            stream->codecpar->nb_coded_side_data,
            AV_PKT_DATA_DOVI_CONF);
        if (sd && sd->data && sd->size >= sizeof(AVDOVIDecoderConfigurationRecord)) {
          const auto* dovi = reinterpret_cast<const AVDOVIDecoderConfigurationRecord*>(sd->data);
          if (dovi->dv_profile == 5) return DW_HDR_DOVI_P5;
          if (dovi->dv_profile == 7) return DW_HDR_DOVI_P7;
          if (dovi->dv_profile == 8) return DW_HDR_DOVI_P8;
        }
      }
      // Fallback check: if frame TRC is PQ or BT.2020, default to DV P8; if unspecified/proprietary, DV P5.
      const AVColorTransferCharacteristic trc =
          (frame->color_trc != AVCOL_TRC_UNSPECIFIED)
              ? frame->color_trc
              : (stream && stream->codecpar ? stream->codecpar->color_trc : AVCOL_TRC_UNSPECIFIED);
      if (trc == AVCOL_TRC_SMPTE2084 || trc == AVCOL_TRC_ARIB_STD_B67) {
        return DW_HDR_DOVI_P8;
      }
      return DW_HDR_DOVI_OTHER;
    }
    if (av_frame_get_side_data(frame, AV_FRAME_DATA_DYNAMIC_HDR_PLUS)) {
      return DW_HDR_HDR10_PLUS;
    }
  }

  if (stream && stream->codecpar) {
    const AVCodecParameters* par = stream->codecpar;
    const AVPacketSideData* dovi_sd = av_packet_side_data_get(
        par->coded_side_data, par->nb_coded_side_data, AV_PKT_DATA_DOVI_CONF);
    if (dovi_sd && dovi_sd->data && dovi_sd->size >= sizeof(AVDOVIDecoderConfigurationRecord)) {
      const auto* dovi = reinterpret_cast<const AVDOVIDecoderConfigurationRecord*>(dovi_sd->data);
      if (dovi->dv_profile == 5) return DW_HDR_DOVI_P5;
      if (dovi->dv_profile == 7) return DW_HDR_DOVI_P7;
      if (dovi->dv_profile == 8) return DW_HDR_DOVI_P8;
      return DW_HDR_DOVI_OTHER;
    }
    if (av_packet_side_data_get(
            par->coded_side_data, par->nb_coded_side_data, AV_PKT_DATA_DYNAMIC_HDR10_PLUS)) {
      return DW_HDR_HDR10_PLUS;
    }
    const AVColorTransferCharacteristic trc =
        (frame && frame->color_trc != AVCOL_TRC_UNSPECIFIED) ? frame->color_trc : par->color_trc;
    if (trc == AVCOL_TRC_ARIB_STD_B67) {
      return DW_HDR_HLG;
    }
    if (trc == AVCOL_TRC_SMPTE2084) {
      return DW_HDR_HDR10;
    }
  }

  return DW_HDR_NONE;
}

std::string format_hdr_label(dw_hdr_format_t fmt, int32_t bit_depth) {
  switch (fmt) {
    case DW_HDR_DOVI_P5:
      return "Dolby Vision P5";
    case DW_HDR_DOVI_P7:
      return "Dolby Vision P7";
    case DW_HDR_DOVI_P8:
      return "Dolby Vision P8";
    case DW_HDR_DOVI_OTHER:
      return "Dolby Vision";
    case DW_HDR_HDR10_PLUS:
      return "HDR10+";
    case DW_HDR_HDR10:
      return "HDR10";
    case DW_HDR_HLG:
      return "HLG";
    case DW_HDR_NONE:
    default:
      return bit_depth >= 10 ? "SDR 10-bit" : "SDR";
  }
}

double compute_stream_fps(const AVStream* stream) {
  if (!stream) return 0.0;
  AVRational r = stream->avg_frame_rate;
  if (r.num <= 0 || r.den <= 0) {
    r = stream->r_frame_rate;
  }
  if (r.num <= 0 || r.den <= 0) return 0.0;
  const double fps = av_q2d(r);
  if (!std::isfinite(fps) || fps <= 0.0 || fps > 240.0) return 0.0;
  return fps;
}

std::vector<dw_track_info_t> extract_tracks(const AVFormatContext* fmt_ctx) {
  std::vector<dw_track_info_t> out;
  if (!fmt_ctx) return out;
  out.reserve(fmt_ctx->nb_streams);

  for (unsigned int i = 0; i < fmt_ctx->nb_streams; ++i) {
    const AVStream* st = fmt_ctx->streams[i];
    if (!st || !st->codecpar) continue;
    const AVCodecParameters* par = st->codecpar;

    dw_track_info_t info{};
    if (par->codec_type == AVMEDIA_TYPE_VIDEO) {
      if (st->disposition & AV_DISPOSITION_ATTACHED_PIC) continue;
      info.type = DW_TRACK_VIDEO;
      info.width = par->width;
      info.height = par->height;
      info.bit_depth = detect_bit_depth(par);
    } else if (par->codec_type == AVMEDIA_TYPE_AUDIO) {
      info.type = DW_TRACK_AUDIO;
      info.channels = par->ch_layout.nb_channels;
      info.sample_rate = par->sample_rate;
    } else if (par->codec_type == AVMEDIA_TYPE_SUBTITLE) {
      info.type = DW_TRACK_SUBTITLE;
      info.is_bitmap = is_bitmap_subtitle_codec_id(par->codec_id) ? 1 : 0;
    } else {
      continue;
    }

    info.stream_index = static_cast<int32_t>(i);
    info.is_default = (st->disposition & AV_DISPOSITION_DEFAULT) ? 1 : 0;
    copy_cstr(info.title, sizeof(info.title), dict_get_str(st->metadata, "title"));
    copy_cstr(info.language, sizeof(info.language), dict_get_str(st->metadata, "language"));

    const AVCodecDescriptor* desc = avcodec_descriptor_get(par->codec_id);
    if (desc && desc->name) {
      copy_cstr(info.codec, sizeof(info.codec), desc->name);
    } else {
      copy_cstr(info.codec, sizeof(info.codec), avcodec_get_name(par->codec_id));
    }

    out.push_back(info);
  }

  return out;
}

std::vector<dw_chapter_info_t> extract_chapters(
    const AVFormatContext* fmt_ctx,
    int64_t start_offset_us) {
  std::vector<dw_chapter_info_t> out;
  if (!fmt_ctx || fmt_ctx->nb_chapters == 0 || !fmt_ctx->chapters) return out;
  out.reserve(fmt_ctx->nb_chapters);

  for (unsigned int i = 0; i < fmt_ctx->nb_chapters; ++i) {
    const AVChapter* ch = fmt_ctx->chapters[i];
    if (!ch || ch->time_base.den <= 0) continue;
    dw_chapter_info_t info{};
    info.index = static_cast<int32_t>(out.size());
    const int64_t s_us = av_rescale_q(ch->start, ch->time_base, AVRational{1, 1000000});
    const int64_t e_us = av_rescale_q(ch->end, ch->time_base, AVRational{1, 1000000});
    info.start_us = std::max<int64_t>(0, s_us - start_offset_us);
    info.end_us = std::max<int64_t>(info.start_us, e_us - start_offset_us);
    const char* name = dict_get_str(ch->metadata, "title");
    if (name) {
      copy_cstr(info.title, sizeof(info.title), name);
    } else {
      std::snprintf(info.title, sizeof(info.title), "第 %d 章", info.index + 1);
    }
    out.push_back(info);
  }
  return out;
}

}  // namespace dongwen
