//! The people of an account's mail, counted.

use std::collections::{HashMap, HashSet};

use anyhow::Result;
use chrono::{DateTime, Utc};
use sqlx::Row;
use uuid::Uuid;

use crate::graphql::types::Contact;

use super::Store;
use super::messages::{MessageText, ParticipantData};
use super::sealing::sealed;

/// How many of the newest messages the contact list is drawn from.
pub(super) const CONTACTS_REACH: i64 = 50_000;

/// The people of an account's mail, counted. See `Store::contacts`.
#[derive(Default)]
pub(super) struct ContactTally {
    pub(super) people: HashMap<String, ContactCount>,
}

pub(super) struct ContactCount {
    pub(super) email: String,
    pub(super) name: Option<String>,
    pub(super) latest: DateTime<Utc>,
    pub(super) named_at: Option<DateTime<Utc>>,
    pub(super) written_to: u64,
    pub(super) heard_from: u64,
}

impl ContactTally {
    pub(super) fn add(
        &mut self,
        own: &HashSet<String>,
        person: &ParticipantData,
        at: DateTime<Utc>,
        written_to: bool,
    ) {
        let email = person.email.trim();
        // An address has something before its "@".
        if !email.find('@').is_some_and(|position| position > 0) {
            return;
        }
        let key = email.to_lowercase();
        if own.contains(&key) {
            return;
        }
        let name = person
            .name
            .as_deref()
            .map(str::trim)
            .filter(|name| !name.is_empty());
        let count = self.people.entry(key).or_insert_with(|| ContactCount {
            email: email.to_string(),
            name: None,
            latest: at,
            named_at: None,
            written_to: 0,
            heard_from: 0,
        });
        if at > count.latest {
            count.latest = at;
            count.email = email.to_string();
        }
        if let Some(name) = name {
            if count.named_at.is_none_or(|named_at| at > named_at) {
                count.named_at = Some(at);
                count.name = Some(name.to_string());
            }
        }
        if written_to {
            count.written_to += 1;
        } else {
            count.heard_from += 1;
        }
    }

    pub(super) fn best(self, limit: usize) -> Vec<Contact> {
        let mut people: Vec<(String, ContactCount)> = self.people.into_iter().collect();
        people.sort_by(|(a_key, a), (b_key, b)| {
            b.written_to
                .cmp(&a.written_to)
                .then(b.heard_from.cmp(&a.heard_from))
                .then(b.latest.cmp(&a.latest))
                .then(a_key.cmp(b_key))
        });
        people
            .into_iter()
            .take(limit)
            .map(|(_, count)| Contact {
                name: count.name,
                email: count.email,
            })
            .collect()
    }
}

impl Store {
    /// The people in the account's cached mail, best first. Anyone the
    /// account has written to comes before anyone it has only heard from:
    /// by how often it wrote to them, then how often they wrote, then who
    /// is most recent. The account's own addresses are left out, an
    /// address counts once whatever its case, and it takes the name it
    /// last came with.
    ///
    /// The people are sealed, so the counting is done here and not by the
    /// database, over the newest `CONTACTS_REACH` messages.
    pub async fn contacts(&self, account_id: Uuid, limit: i64) -> Result<Vec<Contact>> {
        let Some(account) = self.account_by_id(account_id).await? else {
            return Ok(Vec::new());
        };
        let vault = self.vault_of(&account)?;
        let mut own: HashSet<String> = HashSet::new();
        own.insert(account.email.trim().to_lowercase());
        for address in self.send_as(account_id).await? {
            own.insert(address.email.trim().to_lowercase());
        }

        let rows = sqlx::query(
            r#"
            SELECT m.sealed, m.received_at
            FROM messages m
            JOIN threads t ON t.id = m.thread_id
            WHERE m.account_id = $1 AND t.account_id = $1 AND t.deleted_at IS NULL
            ORDER BY m.received_at DESC
            LIMIT $2
            "#,
        )
        .bind(account_id)
        .bind(CONTACTS_REACH)
        .fetch_all(&self.pool)
        .await?;

        let mut people = ContactTally::default();
        for row in rows {
            let text: MessageText = vault.open(sealed::MESSAGE, row.get("sealed"))?;
            let received_at: DateTime<Utc> = row.get("received_at");
            if own.contains(&text.from.email.trim().to_lowercase()) {
                for person in text.to.iter().chain(&text.cc) {
                    people.add(&own, person, received_at, true);
                }
            } else {
                people.add(&own, &text.from, received_at, false);
            }
        }
        Ok(people.best(limit.max(0) as usize))
    }
}
