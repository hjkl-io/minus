//! An account leaving the server for good.

use anyhow::Result;
use uuid::Uuid;

use super::SyncService;
use crate::services::Account;

impl SyncService {
    /// Erases everything kept for an account and gives its permission back
    /// to Google. What is kept goes whether or not Google could be told:
    /// the person asked for it gone, and can take the permission away in
    /// their Google account themselves.
    pub async fn delete_account(&self, account_id: Uuid) -> Result<()> {
        let store = &self.backend.store;
        if let Some(account) = store.account_by_id(account_id).await? {
            self.take_leave_of_google(&account).await;
        }
        store.delete_account(account_id).await?;
        tracing::info!(%account_id, "account deleted at its owner's request");
        Ok(())
    }

    async fn take_leave_of_google(&self, account: &Account) {
        let Ok(gmail) = self.backend.gmail() else {
            return;
        };
        let store = &self.backend.store;
        if let Ok(token) = gmail.access_token(store, account).await {
            if let Err(error) = gmail.stop_watch(&token).await {
                tracing::warn!(account_id = %account.id, %error, "could not end the mailbox watch");
            }
        }
        match store.decrypt_refresh_token(account).await {
            Ok(Some(refresh_token)) => {
                if let Err(error) = gmail.revoke(&refresh_token).await {
                    tracing::warn!(account_id = %account.id, %error, "could not give the permission back");
                }
            }
            Ok(None) => {}
            Err(error) => {
                tracing::warn!(account_id = %account.id, %error, "could not read the stored sign-in");
            }
        }
    }
}
