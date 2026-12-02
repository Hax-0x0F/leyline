//! Parts of local state that the integration tests in `tests/local_state.rs`
//! do not reach by name.

use super::AccessKey;
use crate::model::Id;

#[test]
fn access_keys_are_resource_and_access() {
    let key = AccessKey {
        resource: Id("11111111-1111-4111-8111-111111111111".to_owned()),
        access: "ssh".to_owned(),
    };
    let text = String::from(key.clone());
    assert_eq!(text, "11111111-1111-4111-8111-111111111111/ssh");
    assert_eq!(AccessKey::try_from(text), Ok(key));
    for bad in ["", "/", "a/", "/ssh", "a/b/c", "no-slash"] {
        assert!(AccessKey::try_from(bad.to_owned()).is_err(), "{bad}");
    }
}
