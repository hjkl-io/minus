//! One index of an account at a time.
//!
//! An account without a history cursor is indexed again by whatever next
//! hears from Gmail about it, and Gmail may say several things while the
//! first index is still running. Each further index would read the same
//! mail and share the same allowance, so only one runs.

use std::collections::HashSet;
use std::sync::{LazyLock, Mutex, PoisonError};

use uuid::Uuid;

static INDEXING: LazyLock<Mutex<HashSet<Uuid>>> = LazyLock::new(|| Mutex::new(HashSet::new()));

/// The right to index one account, given up when dropped.
#[derive(Debug)]
pub(super) struct IndexTurn {
    account_id: Uuid,
}

impl IndexTurn {
    /// Takes the account's turn, or nothing when an index of it is running.
    pub fn take(account_id: Uuid) -> Option<Self> {
        let taken = INDEXING
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .insert(account_id);
        // Made only when the turn was taken: one made and dropped would
        // give up the turn of the index that holds it.
        taken.then(|| Self { account_id })
    }
}

impl Drop for IndexTurn {
    fn drop(&mut self) {
        INDEXING
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .remove(&self.account_id);
    }
}

#[cfg(test)]
mod tests;
