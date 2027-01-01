//! Keeping within what Gmail allows one account in a minute.
//!
//! Google counts every call in units and refuses an account's calls once a
//! minute's allowance is spent (6,000 units; a message's headers cost 20 and
//! the whole of it 60). The first index of a mailbox reads thousands of
//! messages, so it spreads them out, and waits when Google refuses instead
//! of giving up.

use std::future::Future;
use std::time::Duration;

use tokio::time;

use crate::gmail::GmailError;

/// How long to wait after Google refuses a call for being over the
/// allowance, and how often to ask again.
#[derive(Debug, Clone, Copy)]
pub(super) struct Patience {
    pub first_wait: Duration,
    pub longest_wait: Duration,
    pub retries: u32,
}

impl Patience {
    /// Doubling waits up to about a minute, as Google advises: the
    /// allowance is counted by the minute, so the last waits each outlast it.
    pub const GMAIL: Patience = Patience {
        first_wait: Duration::from_secs(4),
        longest_wait: Duration::from_secs(64),
        retries: 6,
    };

    /// For a call a person is waiting on: a few seconds may be enough for
    /// the allowance to free up, and longer is worse than saying it failed.
    pub const SOMEONE_WAITING: Patience = Patience {
        first_wait: Duration::from_secs(1),
        longest_wait: Duration::from_secs(4),
        retries: 3,
    };
}

/// Makes a call to Gmail, and makes it again after a wait for as long as
/// Google answers that the account is over its allowance. Any other answer
/// is returned as it is.
pub(super) async fn waiting_out_quota<T, F, Fut>(
    patience: Patience,
    mut call: F,
) -> Result<T, GmailError>
where
    F: FnMut() -> Fut,
    Fut: Future<Output = Result<T, GmailError>>,
{
    let mut wait = patience.first_wait;
    for _ in 0..patience.retries {
        match call().await {
            Err(error) if error.rate_limited() => {
                time::sleep(wait).await;
                wait = (wait * 2).min(patience.longest_wait);
            }
            answer => return answer,
        }
    }
    call().await
}

/// Spreads the first index's reads out. The newest messages are read at
/// once, so a small mailbox and the top of a large one appear quickly; the
/// rest take about half the account's allowance and leave the other half to
/// the person using the app.
#[derive(Debug, Clone, Copy)]
pub(super) struct Spread {
    pub at_once: u32,
    pub between: Duration,
}

impl Spread {
    pub const FIRST_INDEX: Spread = Spread {
        at_once: 100,
        between: Duration::from_millis(400),
    };

    /// The pause before reading message number `read` (counted from zero).
    pub fn pause_before(&self, read: u32) -> Duration {
        if read < self.at_once {
            Duration::ZERO
        } else {
            self.between
        }
    }
}

#[cfg(test)]
mod tests;
