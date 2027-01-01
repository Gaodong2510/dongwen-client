#ifndef DONGWEN_CORE_PACKET_QUEUE_HPP_
#define DONGWEN_CORE_PACKET_QUEUE_HPP_

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <mutex>

extern "C" {
#include <libavcodec/packet.h>
}

namespace dongwen {

struct QueuedPacket {
  AVPacket* pkt = nullptr;
  uint64_t serial = 0;
  bool is_flush = false;
  bool is_eof = false;
};

/**
 * Bounded byte-budget packet queue with serial invalidation.
 * Supports instantaneous flush on seek and clean shutdown wakeup.
 */
class PacketQueue {
 public:
  explicit PacketQueue(size_t max_bytes = 32u * 1024u * 1024u)
      : max_bytes_(max_bytes) {}

  ~PacketQueue() { clear(); }

  PacketQueue(const PacketQueue&) = delete;
  PacketQueue& operator=(const PacketQueue&) = delete;

  void set_max_bytes(size_t max_bytes) {
    std::lock_guard<std::mutex> lock(mu_);
    max_bytes_ = max_bytes > 0 ? max_bytes : (16u * 1024u * 1024u);
    cv_space_.notify_all();
  }

  void abort() {
    std::lock_guard<std::mutex> lock(mu_);
    aborted_ = true;
    cv_data_.notify_all();
    cv_space_.notify_all();
  }

  void reset_abort() {
    std::lock_guard<std::mutex> lock(mu_);
    aborted_ = false;
  }

  void clear() {
    std::lock_guard<std::mutex> lock(mu_);
    clear_locked();
    cv_space_.notify_all();
  }

  uint64_t flush(bool push_marker) {
    std::lock_guard<std::mutex> lock(mu_);
    clear_locked();
    ++serial_;
    if (push_marker) {
      QueuedPacket marker;
      marker.serial = serial_;
      marker.is_flush = true;
      queue_.push_back(marker);
    }
    cv_data_.notify_all();
    cv_space_.notify_all();
    return serial_;
  }

  bool push_packet(AVPacket* src, uint64_t expected_serial, bool wait_for_space = true) {
    std::unique_lock<std::mutex> lock(mu_);
    if (wait_for_space) {
      cv_space_.wait(lock, [this, expected_serial] {
        return aborted_ || serial_ != expected_serial ||
               (bytes_ < max_bytes_ && queue_.size() < max_packets_);
      });
    }
    if (aborted_ || serial_ != expected_serial) {
      return false;
    }

    AVPacket* clone = av_packet_alloc();
    if (!clone) return false;
    if (av_packet_ref(clone, src) < 0) {
      av_packet_free(&clone);
      return false;
    }

    QueuedPacket item;
    item.pkt = clone;
    item.serial = serial_;
    const size_t sz = static_cast<size_t>(clone->size > 0 ? clone->size : 0);
    queue_.push_back(item);
    bytes_ += sz;
    if (clone->pts != AV_NOPTS_VALUE) {
      last_pts_ = clone->pts;
    } else if (clone->dts != AV_NOPTS_VALUE) {
      last_pts_ = clone->dts;
    }
    cv_data_.notify_one();
    return true;
  }

  void push_eof(uint64_t expected_serial) {
    std::lock_guard<std::mutex> lock(mu_);
    if (aborted_ || serial_ != expected_serial) return;
    QueuedPacket marker;
    marker.serial = serial_;
    marker.is_eof = true;
    queue_.push_back(marker);
    cv_data_.notify_all();
  }

  bool pop(QueuedPacket* out, bool block = true) {
    std::unique_lock<std::mutex> lock(mu_);
    if (block) {
      cv_data_.wait(lock, [this] { return aborted_ || !queue_.empty(); });
    }
    if (queue_.empty()) return false;

    *out = queue_.front();
    queue_.pop_front();
    if (out->pkt) {
      const size_t sz = static_cast<size_t>(out->pkt->size > 0 ? out->pkt->size : 0);
      bytes_ = (sz <= bytes_) ? (bytes_ - sz) : 0;
    }
    cv_space_.notify_one();
    return true;
  }

  size_t bytes() const {
    std::lock_guard<std::mutex> lock(mu_);
    return bytes_;
  }

  size_t size() const {
    std::lock_guard<std::mutex> lock(mu_);
    return queue_.size();
  }

  uint64_t serial() const {
    std::lock_guard<std::mutex> lock(mu_);
    return serial_;
  }

  int64_t last_pts() const {
    std::lock_guard<std::mutex> lock(mu_);
    return last_pts_;
  }

 private:
  void clear_locked() {
    while (!queue_.empty()) {
      auto& item = queue_.front();
      if (item.pkt) {
        av_packet_free(&item.pkt);
      }
      queue_.pop_front();
    }
    bytes_ = 0;
    last_pts_ = AV_NOPTS_VALUE;
  }

  mutable std::mutex mu_;
  std::condition_variable cv_data_;
  std::condition_variable cv_space_;
  std::deque<QueuedPacket> queue_;
  size_t max_bytes_{32u * 1024u * 1024u};
  size_t max_packets_{2048};
  size_t bytes_{0};
  int64_t last_pts_{AV_NOPTS_VALUE};
  uint64_t serial_{1};
  bool aborted_{false};
};

}  // namespace dongwen

#endif  // DONGWEN_CORE_PACKET_QUEUE_HPP_
