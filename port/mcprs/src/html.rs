//! Minimal HTML-to-text conversion for crate readmes.

use core::iter::Peekable;
use core::str::Chars;

/// Read a tag from `chars` up to and including the closing `>`.
fn read_tag(chars: &mut Peekable<Chars<'_>>) -> String {
    let mut tag = String::new();
    for ch in chars.by_ref() {
        if ch == '>' {
            break;
        }
        if tag.len() < 128 {
            tag.push(ch);
        }
    }
    tag
}

/// Extract the lowercase tag name and whether it is a closing tag.
fn tag_info(tag: &str) -> (String, bool) {
    let trimmed = tag.trim();
    let closing = trimmed.starts_with('/');
    let name = trimmed
        .trim_start_matches('/')
        .split(|c: char| c.is_whitespace() || c == '/')
        .next()
        .unwrap_or_default()
        .to_ascii_lowercase();
    (name, closing)
}

/// Decode a small set of common HTML entities.
fn decode_entity(entity: &str) -> Option<&'static str> {
    match entity {
        "amp" => Some("&"),
        "lt" => Some("<"),
        "gt" => Some(">"),
        "quot" => Some("\""),
        "apos" | "#39" => Some("'"),
        "nbsp" => Some(" "),
        "mdash" => Some("—"),
        "ndash" => Some("–"),
        "hellip" => Some("…"),
        "rsquo" => Some("’"),
        "lsquo" => Some("‘"),
        "ldquo" => Some("“"),
        "rdquo" => Some("”"),
        _ => None,
    }
}

/// Read an HTML entity name after `&`, stopping at `;` or after 10 chars.
fn read_entity(chars: &mut Peekable<Chars<'_>>) -> (String, bool) {
    let mut entity = String::new();
    let mut terminated = false;
    for ch in chars.by_ref() {
        if ch == ';' {
            terminated = true;
            break;
        }
        if entity.len() >= 10 {
            break;
        }
        entity.push(ch);
    }
    (entity, terminated)
}

/// Convert an HTML fragment into readable plain text.
#[must_use]
pub fn html_to_text(html: &str) -> String {
    let mut chars = html.chars().peekable();
    let mut raw = String::with_capacity(html.len());
    let mut skip_tag: Option<String> = None;

    while let Some(ch) = chars.next() {
        if skip_tag.is_some() {
            if ch == '<' {
                let tag = read_tag(&mut chars);
                let (name, closing) = tag_info(&tag);
                if closing && skip_tag.as_deref() == Some(name.as_str()) {
                    skip_tag = None;
                }
            }
            continue;
        }

        if ch == '<' {
            let tag = read_tag(&mut chars);
            let (name, closing) = tag_info(&tag);

            if !closing && matches!(name.as_str(), "script" | "style") {
                skip_tag = Some(name);
                continue;
            }

            if matches!(
                name.as_str(),
                "br" | "p"
                    | "div"
                    | "li"
                    | "tr"
                    | "h1"
                    | "h2"
                    | "h3"
                    | "h4"
                    | "h5"
                    | "h6"
                    | "pre"
                    | "blockquote"
                    | "section"
                    | "article"
                    | "header"
                    | "footer"
            ) {
                raw.push('\n');
            }
            continue;
        }

        if ch == '&' {
            let (entity, terminated) = read_entity(&mut chars);
            if terminated {
                if let Some(decoded) = decode_entity(&entity) {
                    raw.push_str(decoded);
                } else {
                    raw.push('&');
                    raw.push_str(&entity);
                    raw.push(';');
                }
            } else {
                raw.push('&');
                raw.push_str(&entity);
            }
            continue;
        }

        raw.push(ch);
    }

    let mut lines = Vec::new();
    for line in raw.lines() {
        let collapsed = line.split_whitespace().collect::<Vec<_>>().join(" ");
        if collapsed.is_empty() {
            if !lines.is_empty() && lines.last().is_some_and(|last: &String| !last.is_empty()) {
                lines.push(String::new());
            }
        } else {
            lines.push(collapsed);
        }
    }

    while lines.last().is_some_and(String::is_empty) {
        lines.pop();
    }

    lines.join("\n")
}

/// Truncate text to at most `max_chars` Unicode scalar values.
#[must_use]
pub fn truncate_chars(text: &str, max_chars: usize) -> (String, bool) {
    let mut chars = text.chars();
    let truncated: String = chars.by_ref().take(max_chars).collect();
    let was_truncated = chars.next().is_some();
    (truncated, was_truncated)
}

#[cfg(test)]
mod tests {
    use super::{html_to_text, truncate_chars};

    #[test]
    fn strips_tags_and_decodes_entities() {
        let html = "<h1>Hello &amp; welcome</h1><p>Use <code>&lt;crate&gt;</code>.</p>";
        let text = html_to_text(html);
        assert!(text.contains("Hello & welcome"));
        assert!(text.contains("Use <crate>."));
        assert!(!text.contains("<h1>"));
    }

    #[test]
    fn removes_scripts_and_styles() {
        let html = "<style>.x { color: red; }</style><script>alert(1)</script><p>Safe</p>";
        let text = html_to_text(html);
        assert_eq!(text.trim(), "Safe");
    }

    #[test]
    fn handles_unknown_and_unterminated_entities() {
        let text = html_to_text("a &unknown; b &amp c");
        assert!(text.contains("&unknown;"));
        assert!(text.contains("&amp c"));
    }

    #[test]
    fn truncates_on_character_boundaries() {
        let (text, truncated) = truncate_chars("héllo", 2);
        assert_eq!(text, "hé");
        assert!(truncated);
        let (text, truncated) = truncate_chars("héllo", 5);
        assert_eq!(text, "héllo");
        assert!(!truncated);
    }
}
