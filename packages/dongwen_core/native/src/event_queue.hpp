#ifndef DONGWEN_CORE_EVENT_QUEUE_HPP_
#define DONGWEN_CORE_EVENT_QUEUE_HPP_

#include <cstring>
#include <deque>
#include <mutex>
#include <string>

#include "dongwen_core.h"

namespace dongwen {

class EventQueue {
 public:
  explicit EventQueue(size_t capacity = 256) : capacity_(capacity) {}

  void push(dw_event_type_t type, int32_t code, int64_t timestamp_us, const std::string& msg) {
    std::lock_guard<std::mutex> lock(mu_);
    if (queue_.size() >= capacity_) {
      queue_.pop_front();
    }
    dw_event_t ev{};
    ev.type = static_cast<int32_t>(type);
    ev.code = code;
    ev.timestamp_us = timestamp_us;
    std::snprintf(ev.message, sizeof(ev.message), "%s", msg.c_str());
    queue_.push_back(ev);
  }

  bool pop(dw_event_t* out) {
    if (!out) return false;
    std::lock_guard<std::mutex> lock(mu_);
    if (queue_.empty()) return false;
    *out = queue_.front();
    queue_.pop_front();
    return true;
  }

  void clear() {
    std::lock_guard<std::mutex> lock(mu_);
    queue_.clear();
  }

 private:
  mutable std::mutex mu_;
  std::deque<dw_event_t> queue_;
  size_t capacity_;
};

}  // namespace dongwen

#endif  // DONGWEN_CORE_EVENT_QUEUE_HPP_
