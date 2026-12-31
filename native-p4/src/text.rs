//! Port of `pocket_tts/models/text_chunking.py`: turning a text prompt into the chunks the model
//! generates one at a time.
//!
//! The model is trained on single sentences, so long inputs are split on sentence boundaries and
//! regrouped into chunks that fit `max_tokens`.

use anyhow::{Result, bail};
use std::collections::{BTreeMap, HashSet};

pub trait TextTokenizer {
    fn encode(&self, text: &str) -> Result<Vec<u32>>;
    fn decode(&self, tokens: &[u32]) -> Result<String>;
}

impl TextTokenizer for crate::tokenizer::Tokenizer {
    fn encode(&self, text: &str) -> Result<Vec<u32>> {
        crate::tokenizer::Tokenizer::encode(self, text)
    }

    fn decode(&self, tokens: &[u32]) -> Result<String> {
        crate::tokenizer::Tokenizer::decode(self, tokens)
    }
}

/// The text options of a model config.
#[derive(Debug, Clone)]
pub struct TextOptions {
    pub pad_with_spaces_for_short_inputs: bool,
    pub remove_semicolons: bool,
    pub append_terminal_punctuation: bool,
    pub capitalize_first_letter: bool,
    pub replace_characters: BTreeMap<char, String>,
}

impl TextOptions {
    pub fn from_config(config: &crate::config::Config) -> Self {
        let replace_characters = config
            .replace_characters
            .iter()
            .map(|(key, value)| {
                (
                    key.chars().next().unwrap(),
                    value.clone().unwrap_or_default(),
                )
            })
            .collect();
        Self {
            pad_with_spaces_for_short_inputs: config.pad_with_spaces_for_short_inputs,
            remove_semicolons: config.remove_semicolons,
            append_terminal_punctuation: config.append_terminal_punctuation,
            capitalize_first_letter: config.capitalize_first_letter,
            replace_characters,
        }
    }
}

/// Python's `" ".join(text.split())`.
fn collapse_whitespace(text: &str) -> String {
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// Python's `re.sub(r"([.!?…])\s*[,;:]", r"\1", text)`: deleted quotes leave
/// '"Hi?", she said' as 'Hi?, she said', which reads as a sentence end followed by a stray comma;
/// keep the sentence mark only.
fn drop_punctuation_after_sentence_end(text: &str) -> String {
    let chars: Vec<char> = text.chars().collect();
    let mut out = String::with_capacity(text.len());
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        out.push(c);
        i += 1;
        if matches!(c, '.' | '!' | '?' | '\u{2026}') {
            let mut j = i;
            while j < chars.len() && chars[j].is_whitespace() {
                j += 1;
            }
            if j < chars.len() && matches!(chars[j], ',' | ';' | ':') {
                i = j + 1;
            }
        }
    }
    out
}

/// Returns the prepared text and a guess of the frames to generate after the end of speech.
pub fn prepare_text_prompt(text: &str, options: &TextOptions) -> Result<(String, usize)> {
    let mut text = text.trim().to_string();
    if !options.replace_characters.is_empty() {
        // A comma written right after a period belongs to an abbreviation ("5 p.m., and"): tidy
        // each side of it on its own.
        let mut tidied = String::with_capacity(text.len());
        let mut part = String::new();
        let mut chars = text.chars().peekable();
        while let Some(c) = chars.next() {
            match options.replace_characters.get(&c) {
                Some(replacement) => part.push_str(replacement),
                None => part.push(c),
            }
            let next = chars.peek();
            if next.is_none() || (c == '.' && matches!(next, Some(',' | ';' | ':'))) {
                tidied.push_str(&drop_punctuation_after_sentence_end(&part));
                part.clear();
            }
        }
        text = collapse_whitespace(&tidied);
    }
    if text.is_empty() {
        bail!("Text prompt cannot be empty")
    }
    text = text.replace(['\n', '\r'], " ").replace("  ", " ");
    if options.remove_semicolons {
        text = text.replace(';', ",");
    }
    let number_of_words = text.split_whitespace().count();
    let frames_after_eos_guess = if number_of_words <= 4 { 3 } else { 1 };

    // Make sure it starts with an uppercase letter, after any opening quotes or brackets
    // ('"hello," she said' -> '"Hello," she said'). Only meaningful for orthographies that have
    // case; see the config's capitalize_first_letter.
    if options.capitalize_first_letter {
        let start = text.len() - text.trim_start_matches(|c| OPENERS.contains(c)).len();
        let (openers, rest) = text.split_at(start);
        let mut chars = rest.chars();
        if let Some(first) = chars.next()
            && !first.is_uppercase()
        {
            text = format!("{openers}{}{}", first.to_uppercase(), chars.as_str());
        }
    }

    if options.append_terminal_punctuation {
        text = ensure_terminal_punctuation(&text);
    }

    // The model does not perform well when there are very few tokens, so we can add empty spaces
    // at the beginning to increase the token count.
    if options.pad_with_spaces_for_short_inputs && text.split_whitespace().count() < 5 {
        text = format!("{}{text}", " ".repeat(8));
    }

    Ok((text, frames_after_eos_guess))
}

const TERMINAL_PUNCTUATION: &str = ".!?\u{2026}";
const WEAK_PUNCTUATION: &str = ",;:-\u{2013}\u{2014}";
const CLOSERS: &str = "\"'\u{201d}\u{2019})]\u{bb}";
const OPENERS: &str = "\"'\u{201c}\u{2018}([\u{ab}";

/// Make sure the prompt ends with sentence-final punctuation.
///
/// The model is trained on sentences that end with a period, a question mark or an exclamation
/// mark. Without one, the last word is often mispronounced or repeated. Text that already ends
/// with one, possibly followed by closing quotes or brackets, is left alone. A trailing comma,
/// colon or dash is replaced by a period, unless it follows a sentence mark already ("5 p.m.,").
/// Anything else gets a period appended after the closing quote or bracket.
fn ensure_terminal_punctuation(text: &str) -> String {
    let core = text.trim_end_matches(|c| CLOSERS.contains(c) || c == ' ');
    let closers = text[core.len()..].trim();
    match core.chars().last() {
        None => text.to_string(),
        Some(last) if TERMINAL_PUNCTUATION.contains(last) => text.to_string(),
        Some(last) if WEAK_PUNCTUATION.contains(last) => {
            let core = core.trim_end_matches(|c| WEAK_PUNCTUATION.contains(c) || c == ' ');
            let ends_sentence = core
                .trim_end_matches(|c| CLOSERS.contains(c))
                .ends_with(|c| TERMINAL_PUNCTUATION.contains(c));
            let period = if ends_sentence { "" } else { "." };
            format!("{core}{period}{closers}")
        }
        Some(_) => format!("{text}."),
    }
}

/// Abbreviations that always precede a name or an example, never end a sentence.
const TITLES: [&str; 9] = [
    "Mr.", "Mrs.", "Ms.", "Dr.", "Prof.", "Rev.", "vs.", "e.g.", "i.e.",
];

/// Whether the punctuation right before `segment_start_idx` does not end a sentence or clause: it
/// is followed by a letter or digit without a space ("3.14", "3,14" with a decimal comma,
/// "1,000", "4 p.m.", "www.kyutai.org"), or it ends a title that precedes a name ("Dr. Miller").
/// Only the tokens next to the boundary are decoded, as in Python.
fn is_inner_punctuation(
    tokens: &[u32],
    segment_start_idx: usize,
    tokenizer: &dyn TextTokenizer,
) -> Result<bool> {
    let after: Vec<char> = tokenizer
        .decode(&tokens[segment_start_idx - 1..=segment_start_idx])?
        .chars()
        .collect();
    if after.len() >= 2 && after[1].is_alphanumeric() {
        return Ok(true);
    }
    let window_start = segment_start_idx.saturating_sub(6);
    let window = tokenizer.decode(&tokens[window_start..segment_start_idx])?;
    let words: Vec<&str> = window.split_whitespace().collect();
    // The first word of the window may be cut, unless the window starts the text.
    Ok(words
        .last()
        .is_some_and(|w| TITLES.contains(w) && (words.len() > 1 || window_start == 0)))
}

/// Whether `text` ends on a decimal number, possibly followed by punctuation or symbols, as in
/// "... a fee of $822.95," or "... de 822,95 €," (Python's `\d[.,]\d+\W*$`).
fn ends_with_decimal_number(text: &str) -> bool {
    let core = text.trim_end_matches(|c: char| !(c.is_alphanumeric() || c == '_'));
    let decimals = core.trim_end_matches(|c: char| c.is_numeric());
    let mut rest = decimals.chars().rev();
    decimals.len() < core.len()
        && matches!(rest.next(), Some('.' | ','))
        && rest.next().is_some_and(char::is_numeric)
}

/// A closing quote can span several byte tokens; bound the lookahead so the check stays linear.
const MAX_CLOSER_TOKENS: usize = 8;

/// Where the segment starting at `segment_start_idx` should really start: after the closing quotes
/// and brackets that directly follow the punctuation, as in "“Stop.”" or "(quietly.)", so that
/// they stay with their sentence. A closer made of byte tokens only counts once it decodes
/// completely; a closer preceded by a space opens the next sentence and is left alone.
///
/// `None` when a comma, semicolon or colon comes next without a space, as in "5 p.m., and" or
/// "“Really?”, and": the sentence goes on, so no segment starts here.
fn skip_closers(
    tokens: &[u32],
    segment_start_idx: usize,
    tokenizer: &dyn TextTokenizer,
) -> Result<Option<usize>> {
    let punctuation = tokenizer.decode(&tokens[segment_start_idx - 1..segment_start_idx])?;
    let mut start = segment_start_idx;
    let stop = tokens.len().min(segment_start_idx + MAX_CLOSER_TOKENS);
    for end in segment_start_idx + 1..=stop {
        // A partial UTF-8 sequence may fail to decode: the closer is not complete yet.
        let Ok(window) = tokenizer.decode(&tokens[segment_start_idx - 1..end]) else {
            continue;
        };
        let after = window.get(punctuation.len()..).unwrap_or("");
        if after
            .trim_start_matches(|c| CLOSERS.contains(c))
            .starts_with([',', ';', ':'])
        {
            return Ok(None);
        }
        if after.is_empty()
            || after
                .chars()
                .any(|c| !(CLOSERS.contains(c) || c == '\u{fffd}'))
        {
            break;
        }
        if !after.contains('\u{fffd}') {
            start = end;
        }
    }
    Ok(Some(start))
}

/// Token indices where the text should be split. Each consecutive pair of the result delimits a
/// segment, the first is always 0 and the last `tokens.len()`.
fn find_boundary_indices(
    tokens: &[u32],
    boundary_tokens: &[u32],
    inner_tokenizer: Option<&dyn TextTokenizer>,
) -> Result<Vec<usize>> {
    let boundary_set: HashSet<u32> = boundary_tokens.iter().copied().collect();
    let mut indices = vec![0];
    let mut previous_was_boundary = false;
    for (idx, token) in tokens.iter().enumerate() {
        if boundary_set.contains(token) {
            previous_was_boundary = true;
            continue;
        }
        if previous_was_boundary {
            let is_inner = match inner_tokenizer {
                Some(tokenizer) => is_inner_punctuation(tokens, idx, tokenizer)?,
                None => false,
            };
            if !is_inner {
                let start = match inner_tokenizer {
                    Some(tokenizer) => skip_closers(tokens, idx, tokenizer)?,
                    None => Some(idx),
                };
                if let Some(start) = start
                    && start < tokens.len()
                {
                    indices.push(start);
                }
            }
        }
        previous_was_boundary = false;
    }
    indices.push(tokens.len());
    Ok(indices)
}

fn segments_from_boundaries(
    tokens: &[u32],
    boundaries: &[usize],
    tokenizer: &dyn TextTokenizer,
) -> Result<Vec<(usize, String)>> {
    boundaries
        .windows(2)
        .map(|w| Ok((w[1] - w[0], tokenizer.decode(&tokens[w[0]..w[1]])?)))
        .collect()
}

/// The tokens of the punctuation marks, alone or merged with a closing quote or bracket: the
/// English tokenizers have a single token for '."' and the Dutch one for ".'".
fn marker_tokens(tokenizer: &dyn TextTokenizer, marks: &[&str]) -> Result<Vec<u32>> {
    let mut tokens = Vec::new();
    for mark in marks {
        let closed = CLOSERS.chars().map(|closer| format!("{mark}{closer}"));
        for piece in std::iter::once(mark.to_string()).chain(closed) {
            for token in tokenizer.encode(&piece)? {
                if tokenizer.decode(&[token])? == piece {
                    tokens.push(token);
                }
            }
        }
    }
    Ok(tokens)
}

pub fn split_into_best_sentences(
    tokenizer: &dyn TextTokenizer,
    text_to_generate: &str,
    max_tokens: usize,
    options: &TextOptions,
) -> Result<Vec<String>> {
    let (text, _) = prepare_text_prompt(text_to_generate, options)?;
    let text = text.trim();
    let tokens = tokenizer.encode(text)?;

    let end_of_sentence_tokens = marker_tokens(tokenizer, &[".", "!", "...", "?"])?;
    let sentence_boundaries =
        find_boundary_indices(&tokens, &end_of_sentence_tokens, Some(tokenizer))?;
    let sentences = segments_from_boundaries(&tokens, &sentence_boundaries, tokenizer)?;

    // Sub-split oversized sentences on commas, semicolons, and colons to prevent skipped words.
    let fallback_tokens = marker_tokens(tokenizer, &[",", ";", ":"])?;
    let mut refined_segments = Vec::new();
    for (nb_tokens, sentence) in sentences {
        if nb_tokens <= max_tokens {
            refined_segments.push((nb_tokens, sentence));
            continue;
        }
        let sub_tokens = tokenizer.encode(sentence.trim())?;
        let sub_boundaries = find_boundary_indices(&sub_tokens, &fallback_tokens, Some(tokenizer))?;
        let sub_segments = segments_from_boundaries(&sub_tokens, &sub_boundaries, tokenizer)?;
        if sub_segments.len() > 1 {
            refined_segments.extend(sub_segments);
        } else {
            refined_segments.push((nb_tokens, sentence));
        }
    }

    // Never end a chunk on a decimal number: "... $822.95," would become the chunk "... $822.95."
    // and the model takes the decimal point for the sentence end, stopping before the decimals.
    // Such a segment stays with the next one.
    let mut glued_segments: Vec<(usize, String)> = Vec::new();
    for (nb_tokens, text) in refined_segments {
        match glued_segments.last_mut() {
            Some((prev_tokens, prev_text)) if ends_with_decimal_number(prev_text) => {
                *prev_tokens += nb_tokens;
                *prev_text = format!("{} {}", prev_text.trim_end(), text.trim());
            }
            _ => glued_segments.push((nb_tokens, text)),
        }
    }
    let refined_segments = glued_segments;

    let mut chunks = Vec::new();
    let mut current_chunk = String::new();
    let mut current_nb_of_tokens = 0;
    for (nb_tokens, sentence) in refined_segments {
        if current_chunk.is_empty() {
            current_chunk = sentence;
            current_nb_of_tokens = nb_tokens;
            continue;
        }
        if current_nb_of_tokens + nb_tokens > max_tokens {
            chunks.push(current_chunk.trim().to_string());
            current_chunk = sentence;
            current_nb_of_tokens = nb_tokens;
        } else {
            current_chunk.push(' ');
            current_chunk.push_str(&sentence);
            current_nb_of_tokens += nb_tokens;
        }
    }
    if !current_chunk.is_empty() {
        chunks.push(current_chunk.trim().to_string());
    }

    for chunk in chunks.iter() {
        let nb_tokens = tokenizer.encode(chunk.trim())?.len();
        if nb_tokens > max_tokens {
            let preview: String = chunk.chars().take(50).collect();
            log::warn!(
                "Chunk has {nb_tokens} tokens (max {max_tokens}), generation may skip words: '{preview}...'"
            );
        }
    }
    Ok(chunks)
}

