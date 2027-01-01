#ifndef DONGWEN_CORE_SUBTITLE_PARSER_HPP_
#define DONGWEN_CORE_SUBTITLE_PARSER_HPP_

#include <string>

namespace dongwen {

/**
 * Strips ASS/SSA override blocks ({...}), basic HTML/SRT tags (<...>),
 * normalizes line breaks (\N, \n, \r\n -> \n), and trims blank edges.
 */
std::string clean_subtitle_markup(const std::string& raw);

/**
 * Extracts text payload from an ASS dialogue line (after the 9th comma).
 * If input does not start with "Dialogue:", returns cleaned text as-is.
 */
std::string extract_ass_dialogue_text(const std::string& ass_line);

}  // namespace dongwen

#endif  // DONGWEN_CORE_SUBTITLE_PARSER_HPP_
