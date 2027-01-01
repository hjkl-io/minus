use uuid::Uuid;

use super::IndexTurn;

#[test]
fn an_account_has_one_turn_until_it_is_given_up() {
    let account = Uuid::new_v4();
    let first = IndexTurn::take(account).expect("the first turn");
    assert!(IndexTurn::take(account).is_none());
    drop(first);
    assert!(IndexTurn::take(account).is_some());
}

#[test]
fn another_account_is_not_kept_waiting() {
    let _one = IndexTurn::take(Uuid::new_v4()).expect("one account");
    assert!(IndexTurn::take(Uuid::new_v4()).is_some());
}
