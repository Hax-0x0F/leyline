//! The per-workspace switch for reachability checks (ADR 0033, section 5).
//!
//! **Local state only**, saved in the keychain with the rest of it: a
//! workspace cannot turn checks on or off for anyone. Worker-only, as every
//! call that takes `Logins`' lock.

use super::{Logins, LoginsError};

#[uniffi::export]
impl Logins {
    /// Whether the reachability checks are on for this workspace on this
    /// computer. They are, unless the person turned them off. Worker-only.
    pub fn reachability_checks_on(&self) -> bool {
        self.lock().opened.local.reachability_on()
    }

    /// Turns the checks on or off for this workspace on this computer and
    /// saves local state if that changed it. Worker-only.
    ///
    /// # Errors
    ///
    /// [`LoginsError::LocalState`] if the save failed; the switch is then as
    /// before.
    pub fn set_reachability_checks_on(&self, on: bool) -> Result<(), LoginsError> {
        let mut state = self.lock();
        if !state.opened.local.set_reachability_on(on) {
            return Ok(());
        }
        if let Err(error) = state.save() {
            state.opened.local.set_reachability_on(!on);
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
    fn the_switch_is_on_by_default_and_off_is_kept_for_this_workspace() {
        let store = Arc::new(Memory::default());
        let logins = open(&store);
        assert!(logins.reachability_checks_on());
        logins.set_reachability_checks_on(false).expect("saved");
        assert!(!logins.reachability_checks_on());
        assert!(!open(&store).reachability_checks_on(), "kept across loads");
        logins.set_reachability_checks_on(true).expect("saved");
        assert!(open(&store).reachability_checks_on());
    }

    #[test]
    fn a_failed_save_keeps_the_switch_as_it_was() {
        let store = Arc::new(Memory::default());
        let logins = open(&store);
        *store.refuse.lock().expect("lock") = true;
        assert!(logins.set_reachability_checks_on(false).is_err());
        assert!(logins.reachability_checks_on());
    }
}
