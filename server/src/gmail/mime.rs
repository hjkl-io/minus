//! Building the message that is sent: headers, bodies and attachments.

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use chrono::{DateTime, Utc};

use super::parsing::b64url_encode;

/// The longest file name kept for an attachment, in bytes of UTF-8.
pub const MAX_FILENAME_BYTES: usize = 255;

/// The name of a file that came without a usable one.
pub(super) const FALLBACK_FILENAME: &str = "attachment";

/// Bytes of a file on one base64 line: 57 bytes make the 76 characters a
/// line may have (RFC 2045).
pub(super) const BASE64_LINE_BYTES: usize = 57;

/// The program the message was written in, as mail programs say it.
const MAILER_HEADER: &str = "X-Mailer: Minus\r\n";

#[derive(Debug, Clone)]
pub struct OutgoingMessage {
    /// A full `From` header value. Gmail uses the account's default
    /// address when this is absent.
    pub from: Option<String>,
    pub to: Vec<String>,
    pub cc: Vec<String>,
    pub bcc: Vec<String>,
    pub subject: String,
    pub text: String,
    pub html: Option<String>,
    pub rfc822_message_id: String,
    /// The `Message-ID` of the message this one follows.
    pub in_reply_to: Option<String>,
    /// The `References` of the message this one follows: the ids before it.
    pub references: Option<String>,
    pub date: DateTime<Utc>,
}

/// Where an answer to a message belongs.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct ReplyTarget {
    pub thread_id: Option<String>,
    pub message_id: Option<String>,
    pub references: Option<String>,
}

/// Build a base64url-encoded RFC 5322 message for `messages.send`.
pub fn build_raw_message(message: &OutgoingMessage) -> String {
    let mut raw = message_headers(message);
    push_body(&mut raw, message);
    b64url_encode(raw.as_bytes())
}

/// The headers every outgoing message starts with, up to `MIME-Version`.
pub(super) fn message_headers(message: &OutgoingMessage) -> String {
    let mut raw = String::new();
    if let Some(from) = message.from.as_deref() {
        raw.push_str(&format!("From: {from}\r\n"));
    }
    raw.push_str(&format!("To: {}\r\n", message.to.join(", ")));
    if !message.cc.is_empty() {
        raw.push_str(&format!("Cc: {}\r\n", message.cc.join(", ")));
    }
    if !message.bcc.is_empty() {
        raw.push_str(&format!("Bcc: {}\r\n", message.bcc.join(", ")));
    }
    raw.push_str(&format!(
        "Subject: {}\r\n",
        encode_subject(&message.subject)
    ));
    raw.push_str(&format!("Date: {}\r\n", message.date.to_rfc2822()));
    raw.push_str(&format!("Message-ID: <{}>\r\n", message.rfc822_message_id));
    // Gmail's send API rewrites the Message-ID on delivery, so keep a
    // custom header with the same value as a durable identity for
    // lost-response detection (verified preserved on Gmail PUT sends).
    raw.push_str(&format!(
        "X-Minus-Message-ID: <{}>\r\n",
        message.rfc822_message_id
    ));
    raw.push_str(MAILER_HEADER);
    if let Some(in_reply_to) = message.in_reply_to.as_deref() {
        raw.push_str(&format!(
            "In-Reply-To: <{}>\r\n",
            in_reply_to.trim_matches(['<', '>'])
        ));
        // Everything the answered message followed, then that message.
        let before = message
            .references
            .as_deref()
            .map(|ids| ids.split_whitespace().collect::<Vec<_>>().join(" "))
            .filter(|ids| !ids.is_empty());
        let answered = format!("<{}>", in_reply_to.trim_matches(['<', '>']));
        raw.push_str(&match before {
            Some(before) => format!("References: {before} {answered}\r\n"),
            None => format!("References: {answered}\r\n"),
        });
    }
    raw.push_str("MIME-Version: 1.0\r\n");
    raw
}

/// What a message says, as a MIME entity: `text/plain`, or
/// `multipart/alternative` when there is HTML as well.
pub(super) fn push_body(raw: &mut String, message: &OutgoingMessage) {
    let boundary = format!("minus-{}", uuid::Uuid::new_v4());
    if let Some(html) = message.html.as_deref().filter(|html| !html.is_empty()) {
        raw.push_str(&format!(
            "Content-Type: multipart/alternative; boundary=\"{boundary}\"\r\n\r\n"
        ));
        raw.push_str(&format!("--{boundary}\r\n"));
        raw.push_str("Content-Type: text/plain; charset=\"UTF-8\"\r\n");
        raw.push_str("Content-Transfer-Encoding: base64\r\n\r\n");
        raw.push_str(&wrap_base64(&STANDARD.encode(message.text.as_bytes())));
        raw.push_str(&format!("\r\n--{boundary}\r\n"));
        raw.push_str("Content-Type: text/html; charset=\"UTF-8\"\r\n");
        raw.push_str("Content-Transfer-Encoding: base64\r\n\r\n");
        raw.push_str(&wrap_base64(&STANDARD.encode(html.as_bytes())));
        raw.push_str(&format!("\r\n--{boundary}--\r\n"));
    } else {
        raw.push_str("Content-Type: text/plain; charset=\"UTF-8\"\r\n");
        raw.push_str("Content-Transfer-Encoding: base64\r\n\r\n");
        raw.push_str(&wrap_base64(&STANDARD.encode(message.text.as_bytes())));
        raw.push_str("\r\n");
    }
}

/// A message with attachments, for Gmail's media upload. It is built one
/// file at a time, so only the file being added is held besides the
/// message itself.
///
/// The body comes first, as `build_raw_message` writes it, then each file
/// as a base64 part of a `multipart/mixed` whole. Base64 has no `-` in its
/// alphabet and file names lose their line breaks, so no line of content
/// can be taken for a boundary.
pub struct MixedMessage {
    pub(super) raw: String,
    pub(super) boundary: String,
}

impl MixedMessage {
    pub fn new(message: &OutgoingMessage) -> Self {
        let boundary = format!("minus-mixed-{}", uuid::Uuid::new_v4());
        let mut raw = message_headers(message);
        raw.push_str(&format!(
            "Content-Type: multipart/mixed; boundary=\"{boundary}\"\r\n\r\n"
        ));
        raw.push_str(&format!("--{boundary}\r\n"));
        push_body(&mut raw, message);
        Self { raw, boundary }
    }

    /// Adds one file. The name and type may come from a stranger's mail,
    /// so both are cleaned again here.
    pub fn attach(&mut self, filename: &str, content_type: &str, content: &[u8]) {
        let filename = attachment_filename(filename);
        let content_type = safe_content_type(content_type);
        // A message or multipart type may not be base64 encoded (RFC 2046),
        // so a file of one travels as plain bytes under its name.
        let content_type =
            if content_type.starts_with("message/") || content_type.starts_with("multipart/") {
                "application/octet-stream"
            } else {
                content_type.as_str()
            };

        // Grown once and by what is needed: doubling would hold a large
        // file twice over.
        let lines = content.len().div_ceil(BASE64_LINE_BYTES);
        self.raw
            .reserve_exact(lines * (BASE64_LINE_BYTES / 3 * 4 + 2) + filename.len() * 4 + 512);
        self.raw.push_str(&format!("--{}\r\n", self.boundary));
        self.raw
            .push_str(&format!("Content-Type: {content_type}\r\n"));
        self.raw.push_str(&format!(
            "Content-Disposition: attachment;\r\n {}\r\n",
            filename_parameters(&filename)
        ));
        self.raw
            .push_str("Content-Transfer-Encoding: base64\r\n\r\n");
        for line in content.chunks(BASE64_LINE_BYTES) {
            STANDARD.encode_string(line, &mut self.raw);
            self.raw.push_str("\r\n");
        }
    }

    pub fn finish(mut self) -> Vec<u8> {
        self.raw.push_str(&format!("--{}--\r\n", self.boundary));
        self.raw.into_bytes()
    }
}

/// The `filename` parameters of a `Content-Disposition` header.
///
/// A plain ASCII name is a quoted string. Any other name is given twice:
/// in full as an RFC 2231 `filename*` (UTF-8, percent-encoded), which
/// current mail programs read, and before it as a quoted ASCII stand-in,
/// with `_` for what ASCII cannot say, for those that do not.
pub(super) fn filename_parameters(filename: &str) -> String {
    let plain: String = filename
        .chars()
        .map(|character| {
            if character.is_ascii() && !matches!(character, '"' | '\\') {
                character
            } else {
                '_'
            }
        })
        .collect();
    if plain == filename {
        return format!("filename=\"{plain}\"");
    }
    let mut encoded = String::new();
    for byte in filename.bytes() {
        // The `attr-char` set of RFC 5987; everything else is escaped.
        if byte.is_ascii_alphanumeric() || b"!#$&+-.^_`|~".contains(&byte) {
            encoded.push(char::from(byte));
        } else {
            encoded.push_str(&format!("%{byte:02X}"));
        }
    }
    format!("filename=\"{plain}\";\r\n filename*=UTF-8''{encoded}")
}

/// A file name that is safe to keep and to write into a header: the last
/// path component, without control, line-break or text-direction
/// characters, at most `MAX_FILENAME_BYTES` long with its extension kept,
/// and `attachment` when nothing is left.
pub fn attachment_filename(raw: &str) -> String {
    let last = raw.rsplit(['/', '\\']).next().unwrap_or_default();
    let cleaned: String = last
        .chars()
        .filter(|character| {
            !character.is_control()
                && !matches!(
                    character,
                    '\u{200E}' | '\u{200F}' | '\u{2028}'..='\u{202E}' | '\u{2066}'..='\u{2069}'
                )
        })
        .collect();
    let cleaned = cleaned.trim();
    if cleaned.chars().all(|character| character == '.') {
        return FALLBACK_FILENAME.to_string();
    }
    if cleaned.len() <= MAX_FILENAME_BYTES {
        return cleaned.to_string();
    }
    let (stem, extension) = match cleaned.rfind('.') {
        Some(dot) if dot > 0 && cleaned.len() - dot <= 16 => cleaned.split_at(dot),
        _ => (cleaned, ""),
    };
    let mut keep = MAX_FILENAME_BYTES - extension.len();
    while !stem.is_char_boundary(keep) {
        keep -= 1;
    }
    format!("{}{extension}", &stem[..keep])
}

/// The sender chose the type, so only a plain `type/subtype` is passed on.
pub fn safe_content_type(value: &str) -> String {
    let plain = value.split(';').next().unwrap_or_default().trim();
    let valid = plain.split('/').count() == 2
        && plain
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '/' | '-' | '+' | '.' | '_'));
    if valid {
        plain.to_ascii_lowercase()
    } else {
        "application/octet-stream".to_string()
    }
}

/// A `From` header value for one of the account's addresses. The address
/// and name come from Gmail's own settings; anything that could break out
/// of the header is still removed.
pub fn from_header(name: Option<&str>, email: &str) -> String {
    let email: String = email
        .chars()
        .filter(|character| !character.is_control() && !matches!(character, '<' | '>' | ' '))
        .collect();
    let name: String = name
        .unwrap_or_default()
        .chars()
        .filter(|character| !character.is_control() && !matches!(character, '"' | '\\'))
        .collect();
    let name = name.trim();
    if name.is_empty() {
        email
    } else if name.is_ascii() {
        format!("\"{name}\" <{email}>")
    } else {
        format!("{} <{email}>", encode_subject(name))
    }
}

pub(super) fn encode_subject(subject: &str) -> String {
    if subject
        .chars()
        .all(|character| character.is_ascii() && !character.is_control())
    {
        subject.to_string()
    } else {
        format!("=?UTF-8?B?{}?=", STANDARD.encode(subject.as_bytes()))
    }
}

pub(super) fn wrap_base64(value: &str) -> String {
    value
        .as_bytes()
        .chunks(76)
        .map(|chunk| String::from_utf8_lossy(chunk).into_owned())
        .collect::<Vec<_>>()
        .join("\r\n")
}

/// Stable Message-ID for a queue row, used to detect a send whose response was
/// lost before the row was marked sent.
pub fn queue_message_id(queue_id: uuid::Uuid) -> String {
    format!("minus-{queue_id}@minus.invalid")
}
