//! The fallback search over cached threads.

use anyhow::Result;
use sqlx::{AssertSqlSafe, Row};
use uuid::Uuid;

use crate::graphql::types::{SearchConnection, SearchScope};

use super::Store;
use super::mailbox::summary_from;
use super::messages::ParticipantData;
use super::sealing::sealed;
use super::threads::ThreadText;

/// How many threads one search page reads, and how far back a search
/// looks before it stops.
const SEARCH_PAGE: i64 = 500;
const SEARCH_REACH: i64 = 20_000;

/// True when the words of a thread hold `needle`, which is in lower case.
/// Nothing to look for matches every thread.
pub(super) fn thread_matches(needle: &str, text: &ThreadText, people: &[ParticipantData]) -> bool {
    if needle.is_empty() {
        return true;
    }
    let holds = |value: &str| value.to_lowercase().contains(needle);
    holds(&text.subject)
        || holds(&text.snippet)
        || people
            .iter()
            .any(|person| holds(&person.email) || person.name.as_deref().is_some_and(holds))
}

impl Store {
    pub async fn search_threads(
        &self,
        account_id: Uuid,
        query: &str,
        limit: i64,
        scope: Option<SearchScope>,
    ) -> Result<SearchConnection> {
        let scope_filter = match scope {
            Some(SearchScope::Inbox) => {
                "AND EXISTS (SELECT 1 FROM thread_labels tl JOIN labels l ON l.id = tl.label_id WHERE tl.thread_id = t.id AND l.account_id = t.account_id AND l.provider_label_id = 'INBOX')"
            }
            Some(SearchScope::Sent) => {
                "AND EXISTS (SELECT 1 FROM thread_labels tl JOIN labels l ON l.id = tl.label_id WHERE tl.thread_id = t.id AND l.account_id = t.account_id AND l.provider_label_id = 'SENT')"
            }
            Some(SearchScope::Drafts) => {
                "AND EXISTS (SELECT 1 FROM thread_labels tl JOIN labels l ON l.id = tl.label_id WHERE tl.thread_id = t.id AND l.account_id = t.account_id AND l.provider_label_id = 'DRAFT')"
            }
            _ => "",
        };
        // The words are sealed, so the database cannot look through them:
        // the threads are read newest first and opened here, a page at a
        // time, until enough match or the search has looked far enough.
        let sql = format!(
            r#"
            SELECT t.id, t.sealed, t.people_sealed,
                   GREATEST(t.last_message_at, t.resurfaced_at) AS last_message_at,
                   t.unread, t.starred, t.message_count, t.has_attachments, t.snoozed_until
            FROM threads t
            WHERE t.account_id = $1 AND t.deleted_at IS NULL
              {scope_filter}
            ORDER BY GREATEST(t.last_message_at, t.resurfaced_at) DESC, t.id
            LIMIT $2 OFFSET $3
            "#
        );
        let vault = self.vault(account_id).await?;
        let limit = limit.clamp(1, 200) as usize;
        let needle = query.to_lowercase();
        let mut threads = Vec::new();
        let mut ids = Vec::new();
        let mut offset = 0i64;
        while threads.len() < limit && offset < SEARCH_REACH {
            // Every part of the text is written in this file; what the
            // person typed never enters it.
            let rows = sqlx::query(AssertSqlSafe(sql.as_str()))
                .bind(account_id)
                .bind(SEARCH_PAGE)
                .bind(offset)
                .fetch_all(&self.pool)
                .await?;
            for row in &rows {
                let text: ThreadText = vault.open(sealed::THREAD, row.get("sealed"))?;
                let people: Vec<ParticipantData> =
                    vault.open(sealed::THREAD_PEOPLE, row.get("people_sealed"))?;
                if !thread_matches(&needle, &text, &people) {
                    continue;
                }
                ids.push(row.get::<Uuid, _>("id"));
                threads.push(summary_from(row, text, people));
                if threads.len() == limit {
                    break;
                }
            }
            if (rows.len() as i64) < SEARCH_PAGE {
                break;
            }
            offset += SEARCH_PAGE;
        }
        let label_map = self.labels_for_threads(&vault, &ids).await?;
        for (thread, id) in threads.iter_mut().zip(ids.iter()) {
            thread.labels = label_map.get(id).cloned().unwrap_or_default();
        }
        Ok(SearchConnection {
            total_estimate: threads.len() as i32,
            threads,
            next_cursor: None,
        })
    }
}
