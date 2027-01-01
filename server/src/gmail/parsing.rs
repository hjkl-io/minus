//! Reading what Gmail returns: headers, addresses, bodies, attachments.

use base64::Engine as _;
use base64::engine::general_purpose::{URL_SAFE, URL_SAFE_NO_PAD};
use chrono::{DateTime, Utc};
use serde_json::Value;

use crate::services::ParticipantData;

/// Extract the plaintext and HTML bodies from a Gmail `format=full` message.
pub fn extract_bodies(message: &Value) -> (Option<String>, Option<String>) {
    let mut text = None;
    let mut html = None;
    if let Some(payload) = message.get("payload") {
        collect_bodies(payload, &mut text, &mut html);
    }
    (text, html)
}

pub(super) fn collect_bodies(
    payload: &Value,
    text: &mut Option<String>,
    html: &mut Option<String>,
) {
    let mime = payload
        .get("mimeType")
        .and_then(Value::as_str)
        .unwrap_or_default();
    if let Some(data) = payload
        .pointer("/body/data")
        .and_then(Value::as_str)
        .and_then(b64url_decode)
    {
        if mime == "text/plain" && text.is_none() {
            *text = Some(data);
        } else if mime == "text/html" && html.is_none() {
            *html = Some(data);
        }
    }
    if let Some(parts) = payload.get("parts").and_then(Value::as_array) {
        for part in parts {
            collect_bodies(part, text, html);
        }
    }
}

pub fn b64url_decode(value: &str) -> Option<String> {
    let bytes = URL_SAFE_NO_PAD
        .decode(value)
        .or_else(|_| URL_SAFE.decode(value))
        .ok()?;
    Some(String::from_utf8_lossy(&bytes).into_owned())
}

pub fn b64url_decode_bytes(value: &str) -> Option<Vec<u8>> {
    let value = value.trim_end_matches('=');
    URL_SAFE_NO_PAD.decode(value).ok()
}

/// Where a named attachment's content is in a full message: an id to fetch
/// it by, or the content itself when Gmail inlined it. Gmail issues new
/// attachment ids on every read, so this is looked up at download time.
/// Several parts may share a name; the size picks between them.
pub fn attachment_part(message: &Value, filename: &str, size: i64) -> Option<AttachmentPart> {
    fn walk<'a>(payload: &'a Value, filename: &str, output: &mut Vec<&'a Value>) {
        if payload.get("filename").and_then(Value::as_str) == Some(filename) {
            output.push(payload);
        }
        if let Some(parts) = payload.get("parts").and_then(Value::as_array) {
            for part in parts {
                walk(part, filename, output);
            }
        }
    }
    let mut matches = Vec::new();
    walk(message.get("payload")?, filename, &mut matches);
    let part = matches
        .iter()
        .find(|part| part.pointer("/body/size").and_then(Value::as_i64) == Some(size))
        .or(matches.first())?;
    if let Some(id) = part
        .pointer("/body/attachmentId")
        .and_then(Value::as_str)
        .filter(|id| !id.is_empty())
    {
        return Some(AttachmentPart::Remote(id.to_string()));
    }
    let data = part.pointer("/body/data").and_then(Value::as_str)?;
    b64url_decode_bytes(data).map(AttachmentPart::Inline)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AttachmentPart {
    Remote(String),
    Inline(Vec<u8>),
}

pub fn b64url_encode(bytes: &[u8]) -> String {
    URL_SAFE_NO_PAD.encode(bytes)
}

/// A parsed message header view used by the cache writer.
#[derive(Debug, Clone, Default)]
pub struct MessageHeaders {
    pub from: Option<ParticipantData>,
    pub to: Vec<ParticipantData>,
    pub cc: Vec<ParticipantData>,
    pub subject: String,
    pub date: Option<DateTime<Utc>>,
}

/// One header of a message by name, whatever its case.
pub fn header_value(message: &Value, name: &str) -> Option<String> {
    message
        .pointer("/payload/headers")
        .and_then(Value::as_array)?
        .iter()
        .find(|header| {
            header
                .get("name")
                .and_then(Value::as_str)
                .is_some_and(|found| found.eq_ignore_ascii_case(name))
        })
        .and_then(|header| header.get("value"))
        .and_then(Value::as_str)
        .map(str::to_string)
}

pub fn parse_headers(message: &Value) -> MessageHeaders {
    let mut headers = MessageHeaders::default();
    let Some(values) = message
        .pointer("/payload/headers")
        .and_then(Value::as_array)
    else {
        return headers;
    };
    for header in values {
        let name = header
            .get("name")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_ascii_lowercase();
        let value = header
            .get("value")
            .and_then(Value::as_str)
            .unwrap_or_default();
        match name.as_str() {
            "from" => headers.from = parse_address(value).into_iter().next(),
            "to" => headers.to = parse_address_list(value),
            "cc" => headers.cc = parse_address_list(value),
            "subject" => headers.subject = value.to_string(),
            "date" => {
                headers.date = DateTime::parse_from_rfc2822(value)
                    .ok()
                    .map(|date| date.with_timezone(&Utc))
                    .or_else(|| {
                        DateTime::parse_from_rfc3339(value)
                            .ok()
                            .map(|date| date.with_timezone(&Utc))
                    })
            }
            _ => {}
        }
    }
    headers
}

pub fn parse_address_list(value: &str) -> Vec<ParticipantData> {
    value
        .split(',')
        .flat_map(parse_address)
        .filter(|participant| !participant.email.is_empty())
        .collect()
}

pub fn parse_address(value: &str) -> Vec<ParticipantData> {
    let mut output = Vec::new();
    let mut current = String::new();
    let mut in_quotes = false;
    let mut in_angle = false;
    for character in value.chars() {
        match character {
            '"' => {
                in_quotes = !in_quotes;
                current.push(character);
            }
            '<' if !in_quotes => {
                in_angle = true;
                current.push(character);
            }
            '>' if !in_quotes => {
                in_angle = false;
                current.push(character);
            }
            ',' if !in_quotes && !in_angle => {
                if let Some(participant) = parse_one_address(&current) {
                    output.push(participant);
                }
                current.clear();
            }
            _ => current.push(character),
        }
    }
    if let Some(participant) = parse_one_address(&current) {
        output.push(participant);
    }
    output
}

pub(super) fn parse_one_address(value: &str) -> Option<ParticipantData> {
    let value = value.trim();
    if value.is_empty() {
        return None;
    }
    if let (Some(start), Some(end)) = (value.find('<'), value.rfind('>')) {
        if end > start {
            let email = value[start + 1..end].trim().to_string();
            let name = value[..start].trim().trim_matches('"').trim().to_string();
            return Some(ParticipantData {
                name: (!name.is_empty()).then_some(name),
                email,
            });
        }
    }
    Some(ParticipantData {
        name: None,
        email: value.to_string(),
    })
}

pub fn parse_gmail_date(value: &Value) -> Option<DateTime<Utc>> {
    value
        .get("internalDate")
        .and_then(Value::as_str)
        .and_then(|millis| millis.parse::<i64>().ok())
        .and_then(DateTime::<Utc>::from_timestamp_millis)
}

pub fn label_ids(message: &Value) -> Vec<String> {
    message
        .get("labelIds")
        .and_then(Value::as_array)
        .map(|labels| {
            labels
                .iter()
                .filter_map(Value::as_str)
                .map(str::to_string)
                .collect()
        })
        .unwrap_or_default()
}

pub fn thread_id(message: &Value) -> Option<String> {
    message
        .get("threadId")
        .and_then(Value::as_str)
        .map(str::to_string)
}

pub fn message_id(message: &Value) -> Option<String> {
    message
        .get("id")
        .and_then(Value::as_str)
        .map(str::to_string)
}

pub fn has_attachments(message: &Value) -> bool {
    !attachments(message).is_empty()
}

/// A part's header, whatever its case.
pub(super) fn part_header<'a>(part: &'a Value, name: &str) -> Option<&'a str> {
    part.get("headers")?
        .as_array()?
        .iter()
        .find(|header| {
            header
                .get("name")
                .and_then(Value::as_str)
                .is_some_and(|found| found.eq_ignore_ascii_case(name))
        })?
        .get("value")
        .and_then(Value::as_str)
}

/// The image type a file name's ending stands for.
pub(super) fn image_type_of_name(name: &str) -> Option<&'static str> {
    let ending = name.rsplit_once('.')?.1.to_ascii_lowercase();
    Some(match ending.as_str() {
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "bmp" => "image/bmp",
        "heic" => "image/heic",
        _ => return None,
    })
}

/// The image type of a part. Some senders label an image as a plain file
/// (`application/octet-stream`); its name then says what it is.
pub(super) fn image_type(part: &Value) -> Option<String> {
    let kind = part
        .get("mimeType")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_ascii_lowercase();
    if kind.starts_with("image/") {
        return Some(kind);
    }
    if kind != "application/octet-stream" {
        return None;
    }
    let name = part.get("filename").and_then(Value::as_str)?;
    image_type_of_name(name).map(str::to_string)
}

/// The id an image part is referred to by from the HTML (`cid:` + this),
/// without the angle brackets of its `Content-ID` header.
pub(super) fn content_id(part: &Value) -> Option<&str> {
    image_type(part)?;
    let id = part_header(part, "Content-ID")?
        .trim()
        .trim_start_matches('<')
        .trim_end_matches('>');
    (!id.is_empty()).then_some(id)
}

/// The image a message's HTML shows in place by `cid:<content_id>`: its type
/// and where its content is.
pub fn inline_image_part(message: &Value, wanted: &str) -> Option<(String, AttachmentPart)> {
    fn walk<'a>(payload: &'a Value, wanted: &str) -> Option<&'a Value> {
        if content_id(payload).is_some_and(|id| id.eq_ignore_ascii_case(wanted)) {
            return Some(payload);
        }
        payload
            .get("parts")
            .and_then(Value::as_array)?
            .iter()
            .find_map(|part| walk(part, wanted))
    }
    let part = walk(message.get("payload")?, wanted)?;
    let content_type = image_type(part)?;
    if let Some(id) = part
        .pointer("/body/attachmentId")
        .and_then(Value::as_str)
        .filter(|id| !id.is_empty())
    {
        return Some((content_type, AttachmentPart::Remote(id.to_string())));
    }
    let data = part.pointer("/body/data").and_then(Value::as_str)?;
    Some((
        content_type,
        AttachmentPart::Inline(b64url_decode_bytes(data)?),
    ))
}

/// A message's preview line as plain text. Gmail HTML-escapes its snippets
/// (`shouldn&#39;t`), and a list row or a notification shows text, not HTML.
pub fn snippet(message: &Value) -> String {
    without_filler(&unescape_html(
        message
            .get("snippet")
            .and_then(Value::as_str)
            .unwrap_or_default(),
    ))
}

/// Characters that draw nothing. Mass mail pads its preview with runs of
/// them, so that a mail app shows no more than the line it chose.
const INVISIBLE: [char; 12] = [
    '\u{00AD}', '\u{034F}', '\u{061C}', '\u{180E}', '\u{200B}', '\u{200C}', '\u{200D}', '\u{200E}',
    '\u{200F}', '\u{2060}', '\u{2800}', '\u{FEFF}',
];

/// A preview without its padding: words that are nothing but invisible
/// characters are dropped, and the rest are a single space apart. One
/// inside a word stays, where it joins an emoji or shapes a letter.
pub fn without_filler(text: &str) -> String {
    text.split_whitespace()
        .map(|word| word.trim_matches(INVISIBLE))
        .filter(|word| !word.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
}

/// Undoes HTML escaping of text: the five characters that escaping replaces.
/// The ampersand goes last, so `&amp;lt;` comes out as the text `&lt;`.
pub fn unescape_html(text: &str) -> String {
    if !text.contains('&') {
        return text.to_string();
    }
    text.replace("&#39;", "'")
        .replace("&quot;", "\"")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&amp;", "&")
}

/// A Gmail signature as plain text, for a composer that writes plain text.
/// Gmail keeps signatures as HTML: a `<br>` and the edges of a block start a
/// new line, every other tag is dropped, and a signature with no text left
/// is no signature.
pub fn signature_text(html: &str) -> Option<String> {
    fn push_text(output: &mut String, text: &str) {
        for character in text.chars() {
            if !character.is_whitespace() {
                output.push(character);
            } else if !output.is_empty() && !output.ends_with([' ', '\n']) {
                // HTML treats any run of white space as one space.
                output.push(' ');
            }
        }
    }

    let mut text = String::with_capacity(html.len());
    let mut rest = html;
    while let Some(start) = rest.find('<') {
        push_text(&mut text, &rest[..start]);
        let Some(length) = rest[start..].find('>') else {
            // A lone `<` is text, not the start of a tag.
            rest = &rest[start..];
            break;
        };
        let name: String = rest[start + 1..start + length]
            .trim_start_matches(['/', ' '])
            .chars()
            .take_while(char::is_ascii_alphanumeric)
            .collect::<String>()
            .to_ascii_lowercase();
        match name.as_str() {
            "br" => text.push('\n'),
            "div" | "p" | "li" | "tr" if !text.is_empty() && !text.ends_with('\n') => {
                text.push('\n');
            }
            // Table cells sit side by side.
            "td" | "th" => push_text(&mut text, " "),
            _ => {}
        }
        rest = &rest[start + length + 1..];
    }
    push_text(&mut text, rest);

    // Entities last, so an escaped `&lt;b&gt;` stays the text `<b>`.
    let text = unescape_html(&text.replace("&nbsp;", " "));
    let mut lines: Vec<&str> = Vec::new();
    for line in text.lines().map(str::trim) {
        if line.is_empty() && lines.last().is_none_or(|last| last.is_empty()) {
            continue;
        }
        lines.push(line);
    }
    let text = lines.join("\n").trim().to_string();
    (!text.is_empty()).then_some(text)
}

/// The files that came with a message. An image the HTML shows in place
/// (a logo in a signature, a pasted screenshot) is part of the body, not a
/// file beside it, and is left out.
pub fn attachments(message: &Value) -> Vec<(String, String, String, i64)> {
    fn walk(payload: &Value, html: &str, output: &mut Vec<(String, String, String, i64)>) {
        let filename = payload
            .get("filename")
            .and_then(Value::as_str)
            .unwrap_or_default();
        let shown_in_place =
            content_id(payload).is_some_and(|id| html.contains(&format!("cid:{id}")));
        if !filename.is_empty() && !shown_in_place {
            let attachment_id = payload
                .pointer("/body/attachmentId")
                .and_then(Value::as_str)
                .unwrap_or_default();
            let content_type = payload
                .get("mimeType")
                .and_then(Value::as_str)
                .unwrap_or("application/octet-stream");
            let size = payload
                .pointer("/body/size")
                .and_then(Value::as_i64)
                .unwrap_or(0);
            output.push((
                attachment_id.to_string(),
                filename.to_string(),
                content_type.to_string(),
                size,
            ));
        }
        if let Some(parts) = payload.get("parts").and_then(Value::as_array) {
            for part in parts {
                walk(part, html, output);
            }
        }
    }
    let html = extract_bodies(message).1.unwrap_or_default();
    let mut output = Vec::new();
    if let Some(payload) = message.get("payload") {
        walk(payload, &html, &mut output);
    }
    output
}

pub fn parse_timestamp(value: Option<&Value>) -> Option<DateTime<Utc>> {
    value
        .and_then(Value::as_str)
        .and_then(|raw| raw.parse::<i64>().ok())
        .and_then(DateTime::<Utc>::from_timestamp_millis)
}
