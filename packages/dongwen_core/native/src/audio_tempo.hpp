#ifndef DONGWEN_CORE_AUDIO_TEMPO_HPP_
#define DONGWEN_CORE_AUDIO_TEMPO_HPP_

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <vector>

namespace dongwen {

/**
 * Self-owned WSOLA (Waveform Similarity Overlap-Add) pitch-preserving time-stretcher
 * for interleaved signed 16-bit PCM.
 * - Zero overhead pass-through when |rate - 1.0| < 0.01.
 * - Preserves natural vocal pitch across 0.25x .. 4.0x playback speeds.
 */
class AudioTempo {
 public:
  AudioTempo(int32_t sample_rate = 48000, int32_t channels = 2) {
    configure(sample_rate, channels);
  }

  void configure(int32_t sample_rate, int32_t channels) {
    sample_rate_ = std::max(8000, sample_rate);
    channels_ = std::clamp(channels, 1, 8);
    // 24ms synthesis window, 12ms overlap, +-5ms similarity search
    win_frames_ = std::max(256, (sample_rate_ * 24) / 1000);
    overlap_frames_ = win_frames_ / 2;
    search_frames_ = std::max(32, (sample_rate_ * 5) / 1000);
    win_frames_ = overlap_frames_ * 2;
    build_hann_table();
    reset();
  }

  void reset() {
    in_buf_.clear();
    prev_tail_.assign(static_cast<size_t>(overlap_frames_) * static_cast<size_t>(channels_), 0);
    has_prev_tail_ = false;
    input_pos_frac_ = 0.0;
  }

  void set_rate(double rate) {
    const double clamped = std::clamp(rate, 0.25, 4.0);
    if (std::abs(clamped - rate_) > 0.005) {
      rate_ = clamped;
      if (std::abs(rate_ - 1.0) < 0.01) {
        reset();
      }
    }
  }

  double rate() const { return rate_; }

  void process(
      const int16_t* in_pcm,
      int32_t in_frames,
      std::vector<int16_t>* out_pcm) {
    out_pcm->clear();
    if (!in_pcm || in_frames <= 0) return;

    if (std::abs(rate_ - 1.0) < 0.01) {
      const size_t total = static_cast<size_t>(in_frames) * static_cast<size_t>(channels_);
      out_pcm->assign(in_pcm, in_pcm + total);
      return;
    }

    const size_t ch = static_cast<size_t>(channels_);
    const size_t in_samples = static_cast<size_t>(in_frames) * ch;
    in_buf_.insert(in_buf_.end(), in_pcm, in_pcm + in_samples);

    const int32_t synthesis_hop = overlap_frames_;
    const double analysis_hop = static_cast<double>(synthesis_hop) * rate_;
    const int32_t min_needed = win_frames_ + search_frames_ * 2 + 4;

    while (true) {
      const int32_t avail_frames = static_cast<int32_t>(in_buf_.size() / ch);
      const int32_t nominal_pos = static_cast<int32_t>(std::floor(input_pos_frac_));
      if (nominal_pos + min_needed > avail_frames) {
        break;
      }

      int32_t best_pos = nominal_pos;
      if (has_prev_tail_) {
        best_pos = find_best_overlap(nominal_pos, avail_frames);
      }

      if (!has_prev_tail_) {
        // First grain: copy first half directly, save second half as tail.
        const size_t out_offset = out_pcm->size();
        out_pcm->resize(out_offset + static_cast<size_t>(overlap_frames_) * ch);
        std::memcpy(
            out_pcm->data() + out_offset,
            in_buf_.data() + static_cast<size_t>(best_pos) * ch,
            static_cast<size_t>(overlap_frames_) * ch * sizeof(int16_t));
        std::memcpy(
            prev_tail_.data(),
            in_buf_.data() + static_cast<size_t>(best_pos + overlap_frames_) * ch,
            static_cast<size_t>(overlap_frames_) * ch * sizeof(int16_t));
        has_prev_tail_ = true;
      } else {
        // Overlap-add previous tail with current grain's first half using raised cosine fade.
        const size_t out_offset = out_pcm->size();
        out_pcm->resize(out_offset + static_cast<size_t>(overlap_frames_) * ch);
        const int16_t* cur = in_buf_.data() + static_cast<size_t>(best_pos) * ch;
        int16_t* dst = out_pcm->data() + out_offset;
        for (int32_t i = 0; i < overlap_frames_; ++i) {
          const float w_in = fade_in_[static_cast<size_t>(i)];
          const float w_out = 1.0f - w_in;
          for (size_t c = 0; c < ch; ++c) {
            const size_t idx = static_cast<size_t>(i) * ch + c;
            const float mixed = prev_tail_[idx] * w_out + cur[idx] * w_in;
            dst[idx] = static_cast<int16_t>(std::clamp<int32_t>(
                static_cast<int32_t>(std::lrint(mixed)), -32768, 32767));
          }
        }
        // Save current grain's second half as next tail.
        std::memcpy(
            prev_tail_.data(),
            in_buf_.data() + static_cast<size_t>(best_pos + overlap_frames_) * ch,
            static_cast<size_t>(overlap_frames_) * ch * sizeof(int16_t));
      }

      input_pos_frac_ += analysis_hop;
      const int32_t consume = std::max(0, static_cast<int32_t>(std::floor(input_pos_frac_)) - search_frames_);
      if (consume > 0) {
        in_buf_.erase(in_buf_.begin(), in_buf_.begin() + static_cast<ptrdiff_t>(consume * ch));
        input_pos_frac_ -= static_cast<double>(consume);
      }
    }
  }

 private:
  void build_hann_table() {
    fade_in_.resize(static_cast<size_t>(overlap_frames_));
    constexpr double kPi = 3.14159265358979323846;
    for (int32_t i = 0; i < overlap_frames_; ++i) {
      const double phase = static_cast<double>(i) / static_cast<double>(overlap_frames_);
      fade_in_[static_cast<size_t>(i)] = static_cast<float>(0.5 - 0.5 * std::cos(kPi * phase));
    }
  }

  int32_t find_best_overlap(int32_t nominal_pos, int32_t avail_frames) const {
    const int32_t lo = std::max(0, nominal_pos - search_frames_);
    const int32_t hi = std::min(avail_frames - win_frames_, nominal_pos + search_frames_);
    if (lo >= hi) return std::clamp(nominal_pos, 0, std::max(0, avail_frames - win_frames_));

    const size_t ch = static_cast<size_t>(channels_);
    int32_t best_pos = nominal_pos;
    int64_t best_corr = INT64_MIN;

    // Decimated search (step 4 frames) for fast similarity correlation (~0.1% CPU at 48kHz).
    const int32_t cmp_len = std::min(overlap_frames_, 256);
    for (int32_t cand = lo; cand <= hi; cand += 2) {
      int64_t corr = 0;
      const int16_t* a = prev_tail_.data();
      const int16_t* b = in_buf_.data() + static_cast<size_t>(cand) * ch;
      for (int32_t i = 0; i < cmp_len; i += 4) {
        const int32_t va = a[static_cast<size_t>(i) * ch];
        const int32_t vb = b[static_cast<size_t>(i) * ch];
        corr += static_cast<int64_t>(va) * static_cast<int64_t>(vb);
      }
      if (corr > best_corr) {
        best_corr = corr;
        best_pos = cand;
      }
    }
    return best_pos;
  }

  int32_t sample_rate_{48000};
  int32_t channels_{2};
  int32_t win_frames_{1152};
  int32_t overlap_frames_{576};
  int32_t search_frames_{240};
  double rate_{1.0};
  double input_pos_frac_{0.0};
  bool has_prev_tail_{false};

  std::vector<float> fade_in_;
  std::vector<int16_t> in_buf_;
  std::vector<int16_t> prev_tail_;
};

}  // namespace dongwen

#endif  // DONGWEN_CORE_AUDIO_TEMPO_HPP_
