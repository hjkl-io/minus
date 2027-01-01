//! Drafts kept in Gmail, so a message begun on one device can be finished
//! on another, or in Gmail itself. Each call is a request to Gmail on the
//! account's behalf. Nothing is stored here: Gmail holds the drafts.
//!
//! A draft's text is what moves. Files attached to a draft stay where they
//! were attached: one written here is saved without them, and one written
//! elsewhere says that it has them, so that it is not written over.

use anyhow::{Result, anyhow};
use async_graphql::ID;
use chrono::Utc;
use serde_json::{Value, json};
use uuid::Uuid;

use crate::backend::Backend;
use crate::gmail::{
    GmailClient, OutgoingMessage, build_raw_message, extract_bodies, has_attachments, header_value,
    message_id, parse_address_list, parse_gmail_date, signature_text, thread_id,
};
use crate::graphql::types::{MailDraft, SaveDraftInput, SavedDraftRef};
use crate::queue::resolve_from;

/// The most drafts read in one go. Gmail lists the newest first.
const MOST: usize = 40;

async fn client(backend: &Backend, account_id: Uuid) -> Result<(&GmailClient, String)> {
    let store = &backend.store;
    let account = store
        .account_by_id(account_id)
        .await?
        .ok_or_else(|| anyhow!("unknown account {account_id}"))?;
    let gmail = backend.gmail()?;
    let token = gmail
        .access_token(store, &account)
        .await
        .map_err(|error| anyhow!(error))?;
    Ok((gmail, token))
}

/// The account's drafts as Gmail has them, the newest first.
pub async fn list(backend: &Backend, account_id: Uuid) -> Result<Vec<MailDraft>> {
    let (gmail, token) = client(backend, account_id).await?;
    let listed = gmail
        .drafts_list(&token, MOST)
        .await
        .map_err(|error| anyhow!(error))?;
    let ids: Vec<String> = listed
        .get("drafts")
        .and_then(Value::as_array)
        .map(|drafts| {
            drafts
                .iter()
                .filter_map(|draft| draft.get("id").and_then(Value::as_str))
                .map(str::to_string)
                .collect()
        })
        .unwrap_or_default();

    let mut drafts = Vec::with_capacity(ids.len());
    for id in ids {
        let value = match gmail.draft_get(&token, &id).await {
            Ok(value) => value,
            // Sent or deleted since it was listed.
            Err(error) if error.status == Some(reqwest::StatusCode::NOT_FOUND) => continue,
            Err(error) => return Err(anyhow!(error)),
        };
        let Some(mut draft) = shown(&value) else {
            continue;
        };
        // An answer belongs to a thread: Gmail's name for it becomes the
        // one the app knows it by, and what it answers is taken to be the
        // thread's newest message. A draft of a new message is a thread of
        // its own in Gmail, which is no thread here.
        let message = value.pointer("/message");
        let answers = message.is_some_and(|message| header_value(message, "In-Reply-To").is_some());
        if let Some(provider_thread) = message.and_then(thread_id).filter(|_| answers) {
            if let Some(thread) = backend
                .store
                .thread_uuid_by_provider(account_id, &provider_thread)
                .await?
            {
                draft.thread_id = Some(ID::from(thread.to_string()));
                draft.in_reply_to_message_id = backend
                    .store
                    .latest_message_of_thread(account_id, thread)
                    .await?
                    .map(|uuid| ID::from(uuid.to_string()));
            }
        }
        drafts.push(draft);
    }
    Ok(drafts)
}

/// Writes a draft to Gmail: a new one, or in place of the one named. One
/// that Gmail no longer has (sent or deleted elsewhere) is written as new.
pub async fn save(
    backend: &Backend,
    account_id: Uuid,
    input: SaveDraftInput,
) -> Result<SavedDraftRef> {
    let (gmail, token) = client(backend, account_id).await?;
    let from = resolve_from(backend, account_id, input.from.as_deref()).await?;

    // An answer is kept with what it answers: Gmail is told the thread, and
    // the headers name that message.
    let answered = match input
        .in_reply_to_message_id
        .as_ref()
        .and_then(|id| Uuid::parse_str(id.as_str()).ok())
    {
        Some(id) => backend.store.provider_message_id(id).await?,
        None => None,
    };
    let target = match answered.as_deref() {
        Some(id) => gmail.reply_target(&token, id).await.ok(),
        None => None,
    };
    let mut provider_thread = target.as_ref().and_then(|target| target.thread_id.clone());
    if provider_thread.is_none() {
        if let Some(thread) = input
            .thread_id
            .as_ref()
            .and_then(|id| Uuid::parse_str(id.as_str()).ok())
        {
            provider_thread = backend.store.thread_provider_id(account_id, thread).await?;
        }
    }
    let references = target.as_ref().and_then(|target| target.references.clone());
    let in_reply_to = target.and_then(|target| target.message_id);

    let raw = build_raw_message(&OutgoingMessage {
        from,
        to: cleaned(&input.to),
        cc: cleaned(&input.cc),
        bcc: cleaned(&input.bcc),
        subject: input.subject.clone(),
        text: input.body_text.clone(),
        html: None,
        rfc822_message_id: format!("minus-draft-{}@minus.invalid", Uuid::new_v4()),
        in_reply_to,
        references,
        date: Utc::now(),
    });
    let body = draft_body(&raw, provider_thread.as_deref());

    let existing = input.id.as_ref().map(|id| id.as_str().to_string());
    let written = match existing {
        Some(id) => match gmail.draft_update(&token, &id, body.clone()).await {
            Ok(value) => value,
            Err(error) if error.status == Some(reqwest::StatusCode::NOT_FOUND) => gmail
                .draft_create(&token, body)
                .await
                .map_err(|error| anyhow!(error))?,
            Err(error) => return Err(anyhow!(error)),
        },
        None => gmail
            .draft_create(&token, body)
            .await
            .map_err(|error| anyhow!(error))?,
    };
    reference(&written).ok_or_else(|| anyhow!("Gmail did not say which draft it kept."))
}

/// Deletes a draft from Gmail. One already gone is no error.
pub async fn delete(backend: &Backend, account_id: Uuid, id: &str) -> Result<()> {
    let (gmail, token) = client(backend, account_id).await?;
    match gmail.draft_delete(&token, id).await {
        Ok(_) => Ok(()),
        Err(error) if error.status == Some(reqwest::StatusCode::NOT_FOUND) => Ok(()),
        Err(error) => Err(anyhow!(error)),
    }
}

/// What Gmail is sent for a draft: the message, and the thread it belongs
/// to when it answers one.
fn draft_body(raw: &str, provider_thread: Option<&str>) -> Value {
    let mut message = json!({ "raw": raw });
    if let Some(thread) = provider_thread {
        message["threadId"] = Value::from(thread);
    }
    json!({ "message": message })
}

fn cleaned(addresses: &[String]) -> Vec<String> {
    addresses
        .iter()
        .map(|address| address.trim().to_string())
        .filter(|address| !address.is_empty())
        .collect()
}

/// The draft Gmail says it kept: its id, and the id of its message, which
/// is a new one every time the draft is written.
fn reference(value: &Value) -> Option<SavedDraftRef> {
    let id = value.get("id").and_then(Value::as_str)?;
    let message = value.pointer("/message/id").and_then(Value::as_str)?;
    Some(SavedDraftRef {
        id: ID::from(id),
        message_id: message.to_string(),
    })
}

/// One of Gmail's drafts as the app shows it. The thread is left for the
/// caller, who knows the app's name for it.
fn shown(value: &Value) -> Option<MailDraft> {
    let id = value.get("id").and_then(Value::as_str)?;
    let message = value.get("message")?;
    let message_id = message_id(message)?;
    let addresses = |name: &str| -> Vec<String> {
        header_value(message, name)
            .map(|line| {
                parse_address_list(&line)
                    .into_iter()
                    .map(|person| person.email)
                    .filter(|email| !email.is_empty())
                    .collect()
            })
            .unwrap_or_default()
    };
    let (text, html) = extract_bodies(message);
    // A draft written in Gmail is HTML alone; it is read as its text.
    let body_text = match text.filter(|text| !text.trim().is_empty()) {
        Some(text) => text.replace("\r\n", "\n"),
        None => html.as_deref().and_then(signature_text).unwrap_or_default(),
    };
    Some(MailDraft {
        id: ID::from(id),
        message_id,
        thread_id: None,
        in_reply_to_message_id: None,
        to: addresses("To"),
        cc: addresses("Cc"),
        bcc: addresses("Bcc"),
        from: addresses("From").into_iter().next(),
        subject: header_value(message, "Subject").unwrap_or_default(),
        body_text,
        has_attachments: has_attachments(message),
        updated_at: parse_gmail_date(message).unwrap_or_else(Utc::now),
    })
}

#[cfg(test)]
mod tests;
