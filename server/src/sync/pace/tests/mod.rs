use std::sync::atomic::{AtomicU32, Ordering};
use std::time::Duration;

use reqwest::StatusCode;

use super::{Patience, Spread, waiting_out_quota};
use crate::gmail::GmailError;

const QUICK: Patience = Patience {
    first_wait: Duration::from_millis(1),
    longest_wait: Duration::from_millis(2),
    retries: 3,
};

fn over_quota() -> GmailError {
    GmailError {
        status: Some(StatusCode::FORBIDDEN),
        message: "Quota exceeded for quota metric 'Total Query Cost' and limit \
                  'Units per minute per user'"
            .to_string(),
    }
}

#[tokio::test]
async fn a_call_refused_for_quota_is_made_again_until_it_is_answered() {
    let calls = AtomicU32::new(0);
    let answer = waiting_out_quota(QUICK, || async {
        if calls.fetch_add(1, Ordering::SeqCst) < 2 {
            Err(over_quota())
        } else {
            Ok("mail")
        }
    })
    .await;
    assert_eq!(answer.expect("answered"), "mail");
    assert_eq!(calls.load(Ordering::SeqCst), 3);
}

#[tokio::test]
async fn the_waiting_ends_and_the_refusal_is_returned() {
    let calls = AtomicU32::new(0);
    let answer: Result<(), GmailError> = waiting_out_quota(QUICK, || async {
        calls.fetch_add(1, Ordering::SeqCst);
        Err(over_quota())
    })
    .await;
    assert!(answer.expect_err("still refused").rate_limited());
    assert_eq!(calls.load(Ordering::SeqCst), QUICK.retries + 1);
}

#[tokio::test]
async fn another_refusal_is_returned_at_once() {
    let calls = AtomicU32::new(0);
    let answer: Result<(), GmailError> = waiting_out_quota(QUICK, || async {
        calls.fetch_add(1, Ordering::SeqCst);
        Err(GmailError {
            status: Some(StatusCode::FORBIDDEN),
            message: "Insufficient Permission".to_string(),
        })
    })
    .await;
    assert!(!answer.expect_err("refused").rate_limited());
    assert_eq!(calls.load(Ordering::SeqCst), 1);
}

#[test]
fn the_first_messages_are_read_at_once_and_the_rest_spread_out() {
    let spread = Spread::FIRST_INDEX;
    assert_eq!(spread.pause_before(0), Duration::ZERO);
    assert_eq!(spread.pause_before(spread.at_once - 1), Duration::ZERO);
    assert_eq!(spread.pause_before(spread.at_once), spread.between);
}
