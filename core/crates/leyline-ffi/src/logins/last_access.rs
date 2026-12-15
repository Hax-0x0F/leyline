//! The access entry opened last for each resource on this computer, which a
//! double click on the resource in the sidebar opens again (ADR 0020).
//!
//! **Local state only**, saved in the keychain with the rest of it: never
//! workspace data, so each person keeps their own. Worker-only, as every
//! call that takes `Logins`' lock.

use leyline_core::model::Id;

use super::{Logins, LoginsError};

// UniFFI passes strings by value.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl Logins {
    /// The access entry (its id) opened last for the resource with id
    /// `resource` on this computer, if one was. It may name an entry that
    /// the resource no longer has: the shell checks. Worker-only.
    pub fn last_access(&self, resource: String) -> Option<String> {
        self.lock()
            .opened
            .local
            .last_access(&Id(resource))
            .map(str::to_owned)
    }

    /// Remembers that `access` of the resource with id `resource` was
    /// opened, and saves local state if that changed it. An id that is not
    /// the schema's slug is not kept. Worker-only.
    ///
    /// # Errors
    ///
    /// [`LoginsError::LocalState`] if the save failed; the state is then
    /// as before.
    pub fn set_last_access(&self, resource: String, access: String) -> Result<(), LoginsError> {
        let mut state = self.lock();
        let resource = Id(resource);
        let before = state.opened.local.last_access.get(&resource).cloned();
        if !state
            .opened
            .local
            .set_last_access(resource.clone(), &access)
        {
            return Ok(());
        }
        if let Err(error) = state.save() {
            match before {
                Some(access) => state.opened.local.last_access.insert(resource, access),
                None => state.opened.local.last_access.remove(&resource),
            };
            return Err(error);
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;
    use std::path::PathBuf;
    use std::sync::{Arc, Mutex};

    use super::super::{HelperPaths, KeychainError, KeychainStore, open_logins};

    /// Local state in memory, whose saves can be made to fail.
    #[derive(Default)]
    struct Memory {
        items: Mutex<BTreeMap<String, Vec<u8>>>,
        refuse: Mutex<bool>,
    }

    impl KeychainStore for Memory {
        fn load(
            &self,
            _service: String,
            account: String,
        ) -> Result<Option<Vec<u8>>, KeychainError> {
            Ok(self.items.lock().expect("lock").get(&account).cloned())
        }

        fn save(
            &self,
            _service: String,
            account: String,
            _label: String,
            bytes: Vec<u8>,
        ) -> Result<(), KeychainError> {
            if *self.refuse.lock().expect("lock") {
                return Err(KeychainError::Failed {
                    message: "locked".to_owned(),
                });
            }
            self.items.lock().expect("lock").insert(account, bytes);
            Ok(())
        }
    }

    const RESOURCE: &str = "11111111-1111-4111-8111-111111111111";

    fn open(store: &Arc<Memory>) -> Arc<super::Logins> {
        let fixture = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../leyline-core/tests/fixtures/logins")
            .to_string_lossy()
            .into_owned();
        let workspace = crate::open_workspace(fixture, crate::default_limits()).expect("workspace");
        let paths = HelperPaths {
            vault_helper: "/synthetic/no-such-helper".to_owned(),
            bw_program: None,
            bw_data: "/synthetic/bw".to_owned(),
        };
        let keychain: Arc<dyn KeychainStore> = Arc::<Memory>::clone(store);
        open_logins(
            workspace,
            "/synthetic/workspaces/logins".to_owned(),
            keychain,
            paths,
            15,
        )
        .expect("logins")
    }

    #[test]
    fn the_last_access_entry_is_kept_in_local_state_across_loads() {
        let store = Arc::new(Memory::default());
        let logins = open(&store);
        assert_eq!(logins.last_access(RESOURCE.to_owned()), None);
        logins
            .set_last_access(RESOURCE.to_owned(), "web".to_owned())
            .expect("saved");
        assert_eq!(
            logins.last_access(RESOURCE.to_owned()),
            Some("web".to_owned())
        );
        let again = open(&store);
        assert_eq!(
            again.last_access(RESOURCE.to_owned()),
            Some("web".to_owned())
        );
    }

    #[test]
    fn a_failed_save_keeps_the_entry_before() {
        let store = Arc::new(Memory::default());
        let logins = open(&store);
        logins
            .set_last_access(RESOURCE.to_owned(), "ssh".to_owned())
            .expect("saved");
        *store.refuse.lock().expect("lock") = true;
        assert!(
            logins
                .set_last_access(RESOURCE.to_owned(), "web".to_owned())
                .is_err()
        );
        assert_eq!(
            logins.last_access(RESOURCE.to_owned()),
            Some("ssh".to_owned())
        );
    }
}
