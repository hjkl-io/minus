//! Searching Gmail and caching what it finds.

use std::collections::HashMap;

use anyhow::{Result, anyhow};
use serde_json::Value;

use crate::graphql::types::ThreadSummary;
use crate::services::Account;
use futures::future;

use super::SyncService;
use super::pace::{Patience, waiting_out_quota};

impl SyncService {
    /// Search the whole Gmail mailbox, not only what is cached. Matches that
    /// are not cached yet are fetched by their headers, so an old thread
    /// can be listed and then opened.
    ///
    /// `label` narrows to one Gmail label, and `page` carries on from an
    /// earlier answer. The second value is the page to ask for next, when
    /// Gmail has more.
    pub async fn search_gmail(
        &self,
        account: &Account,
        query: Option<&str>,
        label: Option<&str>,
        page: Option<&str>,
        limit: u32,
    ) -> Result<(Vec<ThreadSummary>, Option<String>)> {
        let store = &self.backend.store;
        let gmail = self.backend.gmail()?;
        let token = gmail
            .access_token(store, account)
            .await
            .map_err(|error| anyhow!(error))?;
        let page_of = waiting_out_quota(Patience::SOMEONE_WAITING, || {
            gmail.messages_find(&token, limit.clamp(1, 50), page, label, query)
        })
        .await
        .map_err(|error| anyhow!(error))?;
        let next_page = page_of
            .get("nextPageToken")
            .and_then(Value::as_str)
            .map(str::to_string);
        // Gmail returns newest first; keep that order, one row per thread.
        let mut order: Vec<String> = Vec::new();
        let mut hits: HashMap<String, Vec<String>> = HashMap::new();
        for message in page_of
            .get("messages")
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default()
        {
            let (Some(id), Some(thread)) = (
                message.get("id").and_then(Value::as_str),
                message.get("threadId").and_then(Value::as_str),
            ) else {
                continue;
            };
            if !hits.contains_key(thread) {
                order.push(thread.to_string());
            }
            hits.entry(thread.to_string())
                .or_default()
                .push(id.to_string());
        }

        let token = token.as_str();
        let hits = &hits;
        let found = future::join_all(order.iter().map(|provider_thread| async move {
            // Only what is not cached is asked for, and only its headers:
            // a row needs no more, and the conversation is read whole when
            // it is opened. A page of whole conversations would spend most
            // of a minute's allowance at once.
            let mut thread = None;
            for id in hits.get(provider_thread).into_iter().flatten() {
                thread = match store.thread_of_provider_message(account.id, id).await? {
                    Some(cached) => Some(cached),
                    None => self
                        .cache_message_outline(account, token, id, Patience::SOMEONE_WAITING)
                        .await?
                        .map(|cached| cached.thread_id)
                        .or(thread),
                };
            }
            Ok::<_, anyhow::Error>(thread)
        }))
        .await;

        let mut threads = Vec::new();
        for thread in found {
            match thread {
                Ok(Some(thread)) => {
                    if let Some(summary) = store.thread_summary(account.id, thread).await? {
                        threads.push(summary);
                    }
                }
                Ok(None) => {}
                Err(error) => {
                    tracing::warn!(account_id = %account.id, %error, "search hit could not be cached");
                }
            }
        }
        Ok((threads, next_page))
    }
}
