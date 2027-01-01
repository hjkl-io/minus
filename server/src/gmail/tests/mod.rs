use super::mime::{filename_parameters, message_headers};
use super::*;
use base64::Engine as _;
use base64::engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD};
use chrono::DateTime;

#[test]
fn sign_in_asks_for_the_profile_and_only_a_secure_picture_is_kept() {
    let client = GmailClient::new(&GmailConfig {
        client_id: "id".to_string(),
        client_secret: None,
        redirect_uri: "https://mail.example.com/oauth/google/callback".to_string(),
        pubsub_topic: None,
        pubsub_verification_token: None,
    });
    let url = client.authorize_url("state", None);
    assert!(url.contains("userinfo.profile"), "{url}");
    assert!(url.contains("gmail.modify"), "{url}");

    let picture = "https://lh3.googleusercontent.com/a/abc=s96-c";
    assert_eq!(
        picture_in(&serde_json::json!({ "sub": "1", "picture": picture })).as_deref(),
        Some(picture)
    );
    assert_eq!(picture_in(&serde_json::json!({ "sub": "1" })), None);
    assert_eq!(
        picture_in(&serde_json::json!({ "picture": "http://example.com/a.png" })),
        None
    );
    assert_eq!(picture_in(&serde_json::json!({ "picture": 7 })), None);
}

fn message_with_images() -> Value {
    let html = URL_SAFE_NO_PAD.encode(r#"<p>Hi</p><img src="cid:logo@example">"#);
    serde_json::json!({
        "payload": {
            "mimeType": "multipart/related",
            "parts": [
                { "mimeType": "text/html", "filename": "", "body": { "data": html } },
                {
                    "mimeType": "image/png",
                    "filename": "logo.png",
                    "headers": [{ "name": "Content-Id", "value": "<logo@example>" }],
                    "body": { "attachmentId": "att-1", "size": 10 }
                },
                {
                    "mimeType": "image/jpeg",
                    "filename": "photo.jpg",
                    "headers": [{ "name": "Content-ID", "value": "<unused@example>" }],
                    "body": { "data": URL_SAFE_NO_PAD.encode(b"jpeg"), "size": 4 }
                },
                {
                    "mimeType": "application/pdf",
                    "filename": "terms.pdf",
                    "headers": [{ "name": "Content-ID", "value": "<logo@example>" }],
                    "body": { "attachmentId": "att-2", "size": 20 }
                }
            ]
        }
    })
}

#[test]
fn a_header_is_found_whatever_its_case() {
    let message = serde_json::json!({"payload": {"headers": [
        {"name": "list-unsubscribe", "value": "<https://list.example/u>"},
        {"name": "Subject", "value": "News"},
    ]}});
    assert_eq!(
        header_value(&message, "List-Unsubscribe").as_deref(),
        Some("<https://list.example/u>")
    );
    assert_eq!(header_value(&message, "List-Unsubscribe-Post"), None);
    assert_eq!(header_value(&serde_json::json!({}), "Subject"), None);
}

#[test]
fn an_image_shown_in_the_body_is_not_listed_as_a_file() {
    let message = message_with_images();
    let names: Vec<String> = attachments(&message)
        .into_iter()
        .map(|(_, name, _, _)| name)
        .collect();
    // The photo has an id nothing refers to, so it is still a file.
    assert_eq!(names, ["photo.jpg", "terms.pdf"]);
    assert!(has_attachments(&message));
}

/// Some senders attach an inline image as a plain file and write its id
/// in another case than the HTML does.
#[test]
fn an_image_labelled_as_a_plain_file_is_still_found() {
    let html = URL_SAFE_NO_PAD.encode(r#"<img src="cid:Banner@Example">"#);
    let message = serde_json::json!({
        "payload": {
            "mimeType": "multipart/related",
            "parts": [
                { "mimeType": "text/html", "filename": "", "body": { "data": html } },
                {
                    "mimeType": "application/octet-stream",
                    "filename": "banner.JPG",
                    "headers": [{ "name": "Content-ID", "value": "<banner@example>" }],
                    "body": { "attachmentId": "att-9", "size": 10 }
                },
                {
                    "mimeType": "application/octet-stream",
                    "filename": "notes.bin",
                    "headers": [{ "name": "Content-ID", "value": "<notes@example>" }],
                    "body": { "attachmentId": "att-10", "size": 10 }
                }
            ]
        }
    });
    assert_eq!(
        inline_image_part(&message, "Banner@Example"),
        Some((
            "image/jpeg".to_string(),
            AttachmentPart::Remote("att-9".to_string())
        ))
    );
    assert_eq!(inline_image_part(&message, "notes@example"), None);
}

#[test]
fn an_image_is_found_by_its_content_id() {
    let message = message_with_images();
    assert_eq!(
        inline_image_part(&message, "logo@example"),
        Some((
            "image/png".to_string(),
            AttachmentPart::Remote("att-1".to_string())
        ))
    );
    assert_eq!(
        inline_image_part(&message, "unused@example"),
        Some((
            "image/jpeg".to_string(),
            AttachmentPart::Inline(b"jpeg".to_vec())
        ))
    );
    assert_eq!(inline_image_part(&message, "missing"), None);
}

#[test]
fn an_expired_sign_in_is_told_from_other_token_errors() {
    let body =
        br#"{"error":"invalid_grant","error_description":"Token has been expired or revoked."}"#;
    assert!(parse_error(StatusCode::BAD_REQUEST, body).sign_in_refused());
    let other = br#"{"error":"invalid_client","error_description":"Unauthorized"}"#;
    assert!(!parse_error(StatusCode::UNAUTHORIZED, other).sign_in_refused());
    assert!(!parse_error(StatusCode::INTERNAL_SERVER_ERROR, body).sign_in_refused());
}

#[test]
fn a_snippet_loses_the_padding_mass_mail_puts_in_it() {
    let padded = "Ready when you are. \u{034F} \u{200C}\u{00A0}\u{200C}\u{00A0}\u{FEFF} \u{00AD}";
    assert_eq!(
        snippet(&serde_json::json!({ "snippet": padded })),
        "Ready when you are."
    );
    assert_eq!(without_filler("\u{200C} \u{034F}\u{00A0}\u{200B}"), "");
    assert_eq!(without_filler("Two  words\n here"), "Two words here");
    // Inside a word it is part of the writing: a joined emoji, a Persian word.
    let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}";
    assert_eq!(without_filler(family), family);
    assert_eq!(
        without_filler("\u{0645}\u{06CC}\u{200C}\u{062E}\u{0648}\u{0627}\u{0647}\u{0645}"),
        "\u{0645}\u{06CC}\u{200C}\u{062E}\u{0648}\u{0627}\u{0647}\u{0645}"
    );
}

#[test]
fn snippets_are_text_not_html() {
    let message = serde_json::json!({
        "snippet": "Sending money abroad shouldn&#39;t be &quot;hard&quot; &amp; slow &lt;3 &gt;"
    });
    assert_eq!(
        snippet(&message),
        "Sending money abroad shouldn't be \"hard\" & slow <3 >"
    );
    // Text that was itself about escapes keeps one layer.
    assert_eq!(unescape_html("5 &amp;lt; 6"), "5 &lt; 6");
    assert_eq!(unescape_html("Nothing to undo"), "Nothing to undo");
    assert_eq!(snippet(&serde_json::json!({})), "");
}

#[test]
fn signatures_become_plain_text() {
    assert_eq!(
            signature_text(
                "<div dir=\"ltr\"><div>Ada Lovelace</div><div>Analyst, <a href=\"https://example.com\">Example &amp; Co</a></div><div><br></div><div>+44&nbsp;20 7946 0000<br></div></div>"
            )
            .as_deref(),
            Some("Ada Lovelace\nAnalyst, Example & Co\n\n+44 20 7946 0000")
        );
    assert_eq!(
        signature_text("<p>Regards,</p>\n<p>Ada</p>\n").as_deref(),
        Some("Regards,\nAda")
    );
    assert_eq!(
        signature_text("Ada<BR/>Example<br ><br><br><br>London").as_deref(),
        Some("Ada\nExample\n\nLondon")
    );
    assert_eq!(
            signature_text("<ul><li>One</li><li>Two</li></ul><table><tr><td>A</td><td>B</td></tr><tr><td>C</td></tr></table>")
                .as_deref(),
            Some("One\nTwo\nA B\nC")
        );
    // Escaped text is text, whatever it spells.
    assert_eq!(
        signature_text("Use &lt;b&gt; for bold, it&#39;s &amp;amp;").as_deref(),
        Some("Use <b> for bold, it's &amp;")
    );
    assert_eq!(
        signature_text("  Sent   from\n my phone  ").as_deref(),
        Some("Sent from my phone")
    );
    assert_eq!(signature_text("a < b").as_deref(), Some("a < b"));
    assert_eq!(signature_text(""), None);
    assert_eq!(
        signature_text("<div><br></div>&nbsp;<img src=\"x.png\">"),
        None
    );
}

#[test]
fn from_header_cannot_be_broken_out_of() {
    assert_eq!(from_header(None, "a@example.com"), "a@example.com");
    assert_eq!(
        from_header(Some("Ada Lovelace"), "a@example.com"),
        "\"Ada Lovelace\" <a@example.com>"
    );
    assert_eq!(
        from_header(Some("A\r\nBcc: x@example.com"), "a@example.com>\r\nX: y"),
        "\"ABcc: x@example.com\" <a@example.comX:y>"
    );
    assert_eq!(
        from_header(Some("Zoë"), "a@example.com"),
        "=?UTF-8?B?Wm/Dqw==?= <a@example.com>"
    );
}

#[test]
fn raw_message_carries_the_chosen_sender() {
    let mut message = OutgoingMessage {
        from: Some("\"Ada\" <a@example.com>".to_string()),
        to: vec!["b@example.com".to_string()],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: "Hi".to_string(),
        text: "Hello".to_string(),
        html: None,
        rfc822_message_id: "id@example.com".to_string(),
        in_reply_to: None,
        references: None,
        date: Utc::now(),
    };
    let decode = |raw: String| {
        String::from_utf8(
            URL_SAFE_NO_PAD
                .decode(raw.trim_end_matches('='))
                .expect("base64"),
        )
        .expect("utf8")
    };
    assert!(
        decode(build_raw_message(&message)).starts_with("From: \"Ada\" <a@example.com>\r\nTo: ")
    );
    message.from = None;
    assert!(decode(build_raw_message(&message)).starts_with("To: "));
}

fn outgoing(text: &str, html: Option<&str>) -> OutgoingMessage {
    OutgoingMessage {
        from: None,
        to: vec!["b@example.com".to_string()],
        cc: vec!["c@example.com".to_string()],
        bcc: Vec::new(),
        subject: "Hi".to_string(),
        text: text.to_string(),
        html: html.map(str::to_string),
        rfc822_message_id: "id@example.com".to_string(),
        in_reply_to: Some("<orig@example.com>".to_string()),
        references: None,
        date: DateTime::parse_from_rfc3339("2026-12-20T10:00:00Z")
            .expect("date")
            .with_timezone(&Utc),
    }
}

#[test]
fn an_answer_names_everything_the_answered_message_followed() {
    let mut message = outgoing("x", None);
    message.references = Some("<first@example.com>\r\n <second@example.com>".to_string());
    let headers = message_headers(&message);
    assert!(headers.contains("In-Reply-To: <orig@example.com>\r\n"));
    assert!(
        headers.contains(
            "References: <first@example.com> <second@example.com> <orig@example.com>\r\n"
        )
    );
}

const PINNED_HEADERS: &str = "To: b@example.com\r\n\
        Cc: c@example.com\r\n\
        Subject: Hi\r\n\
        Date: Sun, 20 Dec 2026 10:00:00 +0000\r\n\
        Message-ID: <id@example.com>\r\n\
        X-Minus-Message-ID: <id@example.com>\r\n\
        X-Mailer: Minus\r\n\
        In-Reply-To: <orig@example.com>\r\n\
        References: <orig@example.com>\r\n\
        MIME-Version: 1.0\r\n";

/// A message without attachments goes to Gmail exactly as it always
/// has: the same bytes, in the same base64url wrapping.
#[test]
fn message_without_attachments_is_built_as_before() {
    let plain = format!(
        "{PINNED_HEADERS}Content-Type: text/plain; charset=\"UTF-8\"\r\n\
             Content-Transfer-Encoding: base64\r\n\r\nSGVsbG8=\r\n"
    );
    assert_eq!(
        build_raw_message(&outgoing("Hello", None)),
        b64url_encode(plain.as_bytes())
    );
    // An empty HTML body is no HTML body.
    assert_eq!(
        build_raw_message(&outgoing("Hello", Some(""))),
        b64url_encode(plain.as_bytes())
    );

    let raw = String::from_utf8(
        URL_SAFE_NO_PAD
            .decode(build_raw_message(&outgoing("Hello", Some("<p>Hello</p>"))))
            .expect("base64"),
    )
    .expect("utf8");
    let boundary = raw
        .split("boundary=\"")
        .nth(1)
        .and_then(|rest| rest.split('"').next())
        .expect("boundary")
        .to_string();
    assert!(boundary.starts_with("minus-"));
    assert_eq!(
        raw,
        format!(
            "{PINNED_HEADERS}Content-Type: multipart/alternative; boundary=\"{boundary}\"\r\n\r\n\
                 --{boundary}\r\n\
                 Content-Type: text/plain; charset=\"UTF-8\"\r\n\
                 Content-Transfer-Encoding: base64\r\n\r\nSGVsbG8=\r\n\
                 --{boundary}\r\n\
                 Content-Type: text/html; charset=\"UTF-8\"\r\n\
                 Content-Transfer-Encoding: base64\r\n\r\nPHA+SGVsbG88L3A+\r\n\
                 --{boundary}--\r\n"
        )
    );
}

fn mixed_boundary(raw: &str) -> String {
    raw.split("multipart/mixed; boundary=\"")
        .nth(1)
        .and_then(|rest| rest.split('"').next())
        .expect("mixed boundary")
        .to_string()
}

#[test]
fn message_with_an_attachment_is_multipart_mixed() {
    let mut message = MixedMessage::new(&outgoing("Hello", None));
    message.attach("report.pdf", "application/pdf", b"%PDF report");
    let raw = String::from_utf8(message.finish()).expect("ascii");
    let boundary = mixed_boundary(&raw);
    assert!(boundary.starts_with("minus-mixed-"));
    assert_eq!(
        raw,
        format!(
            "{PINNED_HEADERS}Content-Type: multipart/mixed; boundary=\"{boundary}\"\r\n\r\n\
                 --{boundary}\r\n\
                 Content-Type: text/plain; charset=\"UTF-8\"\r\n\
                 Content-Transfer-Encoding: base64\r\n\r\nSGVsbG8=\r\n\
                 --{boundary}\r\n\
                 Content-Type: application/pdf\r\n\
                 Content-Disposition: attachment;\r\n filename=\"report.pdf\"\r\n\
                 Content-Transfer-Encoding: base64\r\n\r\n{}\r\n\
                 --{boundary}--\r\n",
            STANDARD.encode(b"%PDF report")
        )
    );
}

#[test]
fn attachments_are_wrapped_named_and_kept_apart_from_boundaries() {
    let mut message = MixedMessage::new(&outgoing("Hello", Some("<p>Hello</p>")));
    let boundary = message.boundary.clone();

    // Content that spells out the boundary, and a name that tries to
    // start a part of its own.
    let hostile = format!("\r\n--{boundary}--\r\n--{boundary}\r\n").repeat(9);
    let photo: Vec<u8> = (0..=255u8).cycle().take(1000).collect();
    message.attach(
        "Résumé 2026 – 日本語.pdf",
        "application/pdf",
        hostile.as_bytes(),
    );
    message.attach(
        &format!("a\r\n--{boundary}\r\nb.png"),
        "image/png; name=\"x\"\r\nBcc: eve@example.com",
        &photo,
    );
    message.attach("empty.txt", "text/plain", b"");
    message.attach("forwarded.eml", "message/rfc822", b"Subject: x\r\n\r\ny");
    let raw = String::from_utf8(message.finish()).expect("ascii");

    // The parts: the body, four files, and nothing after the end mark.
    let (headers, body) = raw.split_once("\r\n\r\n").expect("headers");
    assert!(headers.ends_with(&format!(
        "MIME-Version: 1.0\r\nContent-Type: multipart/mixed; boundary=\"{boundary}\""
    )));
    let body = body
        .strip_prefix(&format!("--{boundary}\r\n"))
        .expect("first delimiter");
    let (body, epilogue) = body
        .split_once(&format!("\r\n--{boundary}--\r\n"))
        .expect("closing delimiter");
    assert_eq!(epilogue, "");
    let parts: Vec<&str> = body.split(&format!("\r\n--{boundary}\r\n")).collect();
    assert_eq!(parts.len(), 5);

    // The body is the same entity a message without attachments has.
    let inner = parts[0]
        .split("multipart/alternative; boundary=\"")
        .nth(1)
        .and_then(|rest| rest.split('"').next())
        .expect("inner boundary");
    assert_ne!(inner, boundary);
    assert_eq!(
        parts[0],
        format!(
            "Content-Type: multipart/alternative; boundary=\"{inner}\"\r\n\r\n\
                 --{inner}\r\n\
                 Content-Type: text/plain; charset=\"UTF-8\"\r\n\
                 Content-Transfer-Encoding: base64\r\n\r\nSGVsbG8=\r\n\
                 --{inner}\r\n\
                 Content-Type: text/html; charset=\"UTF-8\"\r\n\
                 Content-Transfer-Encoding: base64\r\n\r\nPHA+SGVsbG88L3A+\r\n\
                 --{inner}--"
        )
    );

    // Only the delimiters begin with two hyphens: nine lines in all,
    // whatever the files contain or are called.
    let delimiters: Vec<&str> = raw
        .split("\r\n")
        .filter(|line| line.starts_with("--"))
        .collect();
    assert_eq!(delimiters.len(), 9, "{delimiters:?}");

    let content_of = |part: &str| -> (String, Vec<u8>) {
        let (headers, content) = part.split_once("\r\n\r\n").unwrap_or((part, ""));
        let lines: Vec<&str> = content.split("\r\n").collect();
        // Full lines of 76 characters, then one shorter or equal.
        for line in &lines[..lines.len() - 1] {
            assert_eq!(line.len(), 76);
        }
        assert!(lines[lines.len() - 1].len() <= 76);
        assert!(
            content
                .bytes()
                .all(|byte| byte.is_ascii_alphanumeric() || b"+/=\r\n".contains(&byte))
        );
        (
            headers.to_string(),
            STANDARD.decode(lines.concat()).expect("base64"),
        )
    };

    let (headers, content) = content_of(parts[1]);
    assert_eq!(
        headers,
        "Content-Type: application/pdf\r\n\
             Content-Disposition: attachment;\r\n \
             filename=\"R_sum_ 2026 _ ___.pdf\";\r\n \
             filename*=UTF-8''R%C3%A9sum%C3%A9%202026%20%E2%80%93%20%E6%97%A5%E6%9C%AC%E8%AA%9E.pdf\r\n\
             Content-Transfer-Encoding: base64"
    );
    assert_eq!(content, hostile.as_bytes());

    let (headers, content) = content_of(parts[2]);
    assert_eq!(
        headers,
        format!(
            "Content-Type: image/png\r\n\
                 Content-Disposition: attachment;\r\n filename=\"a--{boundary}b.png\"\r\n\
                 Content-Transfer-Encoding: base64"
        )
    );
    assert_eq!(content, photo);
    assert_eq!(parts[2].split("\r\n").nth(5).map(str::len), Some(76));

    let (headers, content) = content_of(parts[3]);
    assert!(headers.starts_with("Content-Type: text/plain\r\n"));
    assert!(content.is_empty());

    // A message cannot be base64 encoded under its own type.
    let (headers, content) = content_of(parts[4]);
    assert!(headers.starts_with("Content-Type: application/octet-stream\r\n"));
    assert!(headers.contains("filename=\"forwarded.eml\""));
    assert_eq!(content, b"Subject: x\r\n\r\ny");
}

#[test]
fn file_names_are_cleaned_and_encoded() {
    assert_eq!(attachment_filename("report.pdf"), "report.pdf");
    assert_eq!(attachment_filename("  Año nuevo.txt "), "Año nuevo.txt");
    // Only the last path component, whichever way the slashes lean.
    assert_eq!(attachment_filename("../../etc/passwd"), "passwd");
    assert_eq!(attachment_filename("C:\\Users\\ada\\cv.doc"), "cv.doc");
    // Nothing that breaks a line or turns the text around.
    assert_eq!(
        attachment_filename("in\u{202E}fdp.exe\r\n\u{0}\u{2028}x"),
        "infdp.exex"
    );
    for nameless in ["", "   ", ".", "..", "dir/", "\r\n", "\u{202E}"] {
        assert_eq!(attachment_filename(nameless), "attachment", "{nameless:?}");
    }
    assert_eq!(attachment_filename(".gitignore"), ".gitignore");

    // Too long: cut on a character boundary, extension kept.
    let long = format!("{}.pdf", "日".repeat(200));
    let cut = attachment_filename(&long);
    assert!(cut.len() <= MAX_FILENAME_BYTES);
    assert_eq!(cut, format!("{}.pdf", "日".repeat(83)));
    let cut = attachment_filename(&"a".repeat(300));
    assert_eq!(cut, "a".repeat(MAX_FILENAME_BYTES));

    assert_eq!(filename_parameters("a b.txt"), "filename=\"a b.txt\"");
    // A quote cannot close the quoted string early.
    assert_eq!(
        filename_parameters("say \"hi\".txt"),
        "filename=\"say _hi_.txt\";\r\n filename*=UTF-8''say%20%22hi%22.txt"
    );
    assert_eq!(
        filename_parameters("100% ünï.txt"),
        "filename=\"100% _n_.txt\";\r\n filename*=UTF-8''100%25%20%C3%BCn%C3%AF.txt"
    );
    // The longest name still fits a header line (998 bytes, RFC 5322).
    let widest = filename_parameters(&attachment_filename(&"日".repeat(200)));
    assert!(widest.split("\r\n").all(|line| line.len() <= 998));
}

#[test]
fn content_types_are_reduced_to_a_plain_type() {
    assert_eq!(safe_content_type("Image/PNG"), "image/png");
    assert_eq!(safe_content_type("text/plain; charset=utf-8"), "text/plain");
    for unusable in ["", "pdf", "a/b/c", "text/pl ain", "text/plain\r\nX: y"] {
        assert_eq!(
            safe_content_type(unusable),
            "application/octet-stream",
            "{unusable:?}"
        );
    }
}

#[test]
fn profile_parses_gmail_camel_case_keys() {
    let profile: Profile = serde_json::from_value(serde_json::json!({
        "emailAddress": "minus-qa@example.com",
        "messagesTotal": 202340,
        "threadsTotal": 120759,
        "historyId": "22473980"
    }))
    .expect("gmail's profile payload must deserialize");
    assert_eq!(profile.email_address, "minus-qa@example.com");
    assert_eq!(profile.history_id.as_deref(), Some("22473980"));
}

#[test]
fn a_refusal_for_quota_is_temporary_and_other_refusals_are_not() {
    let refused = |status: StatusCode, message: &str| GmailError {
        status: Some(status),
        message: message.to_string(),
    };
    let per_user = refused(
        StatusCode::FORBIDDEN,
        "Quota exceeded for quota metric 'Total Query Cost' and limit 'Units per minute per user'",
    );
    assert!(per_user.rate_limited() && per_user.retryable() && !per_user.permanent());
    let older_wording = refused(StatusCode::FORBIDDEN, "User Rate Limit Exceeded");
    assert!(older_wording.rate_limited() && !older_wording.permanent());
    let too_many = refused(StatusCode::TOO_MANY_REQUESTS, "slow down");
    assert!(too_many.rate_limited() && too_many.retryable());

    let no_permission = refused(StatusCode::FORBIDDEN, "Insufficient Permission");
    assert!(!no_permission.rate_limited() && no_permission.permanent());
    assert!(!no_permission.retryable());
}
