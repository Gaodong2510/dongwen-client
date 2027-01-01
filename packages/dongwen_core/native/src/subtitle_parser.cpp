#include "subtitle_parser.hpp"

#include <cctype>

namespace dongwen {

std::string clean_subtitle_markup(const std::string& raw) {
  std::string out;
  out.reserve(raw.size());

  bool in_brace = false;
  bool in_angle = false;
  for (size_t i = 0; i < raw.size(); ++i) {
    const char c = raw[i];
    if (c == '{') {
      in_brace = true;
      continue;
    }
    if (c == '}' && in_brace) {
      in_brace = false;
      continue;
    }
    if (in_brace) continue;

    if (c == '<') {
      in_angle = true;
      continue;
    }
    if (c == '>' && in_angle) {
      in_angle = false;
      continue;
    }
    if (in_angle) continue;

    if (c == '\\' && i + 1 < raw.size()) {
      const char next = raw[i + 1];
      if (next == 'N' || next == 'n') {
        out.push_back('\n');
        ++i;
        continue;
      }
      if (next == 'h') {
        out.push_back(' ');
        ++i;
        continue;
      }
    }

    if (c == '\r') {
      if (i + 1 < raw.size() && raw[i + 1] == '\n') continue;
      out.push_back('\n');
      continue;
    }

    out.push_back(c);
  }

  // Trim leading/trailing whitespace & blank lines.
  size_t start = 0;
  while (start < out.size() && std::isspace(static_cast<unsigned char>(out[start]))) {
    ++start;
  }
  size_t end = out.size();
  while (end > start && std::isspace(static_cast<unsigned char>(out[end - 1]))) {
    --end;
  }
  return out.substr(start, end - start);
}

std::string extract_ass_dialogue_text(const std::string& ass_line) {
  // FFmpeg avcodec_decode_subtitle2 often emits:
  // "ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text"
  // or "Dialogue: Marked,Start,End,Style,Name,MarginL,MarginR,MarginV,Effect,Text".
  const bool has_prefix = ass_line.rfind("Dialogue:", 0) == 0;
  const int target_commas = has_prefix ? 9 : 8;

  int commas = 0;
  size_t pos = 0;
  while (pos < ass_line.size() && commas < target_commas) {
    if (ass_line[pos] == ',') ++commas;
    ++pos;
  }

  if (commas == target_commas && pos < ass_line.size()) {
    return clean_subtitle_markup(ass_line.substr(pos));
  }
  return clean_subtitle_markup(ass_line);
}

}  // namespace dongwen
