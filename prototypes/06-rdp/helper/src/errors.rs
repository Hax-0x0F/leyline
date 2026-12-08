//! FreeRDP's connection errors, mapped to the few outcomes that the shell
//! shows. The codes come from `freerdp/error.h` through `build.rs`.
use crate::ffi;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Outcome {
    /// The server rejected the user name or password.
    LogonFailed,
    AccountLocked,
    AccountDisabled,
    AccountExpired,
    /// Time or workstation restrictions, or no right to log on remotely.
    AccountRestricted,
    PasswordExpired,
    PasswordMustChange,
    /// The server or domain refuses NTLM.
    NtlmBlocked,
    /// The certificate did not match the expected identity. Nothing was sent.
    IdentityMismatch,
    /// First use: the fingerprint was shown and nothing was sent.
    FirstUse,
    /// The helper refused a second TCP connection that FreeRDP asked for.
    SecondConnectionRefused,
    /// TLS, the security negotiation or the transport failed.
    Network,
    /// No password was given.
    NoCredentials,
    /// The link was lost and every reconnection attempt failed.
    ReconnectFailed,
    Other,
}

impl Outcome {
    pub fn name(self) -> &'static str {
        match self {
            Outcome::LogonFailed => "logon_failed",
            Outcome::AccountLocked => "account_locked",
            Outcome::AccountDisabled => "account_disabled",
            Outcome::AccountExpired => "account_expired",
            Outcome::AccountRestricted => "account_restricted",
            Outcome::PasswordExpired => "password_expired",
            Outcome::PasswordMustChange => "password_must_change",
            Outcome::NtlmBlocked => "ntlm_blocked",
            Outcome::IdentityMismatch => "identity_mismatch",
            Outcome::FirstUse => "first_use",
            Outcome::SecondConnectionRefused => "second_connection_refused",
            Outcome::Network => "network",
            Outcome::NoCredentials => "no_credentials",
            Outcome::ReconnectFailed => "reconnect_failed",
            Outcome::Other => "other",
        }
    }

    /// A short English message for the person.
    pub fn message(self) -> &'static str {
        match self {
            Outcome::LogonFailed => "The server rejected the user name or password.",
            Outcome::AccountLocked => "The account is locked.",
            Outcome::AccountDisabled => "The account is disabled.",
            Outcome::AccountExpired => "The account has expired.",
            Outcome::AccountRestricted => "The account may not log on here or now.",
            Outcome::PasswordExpired => "The password has expired.",
            Outcome::PasswordMustChange => "The password must be changed first.",
            Outcome::NtlmBlocked => "The server refuses NTLM.",
            Outcome::IdentityMismatch => {
                "The server's certificate does not match the confirmed identity. Nothing was sent."
            }
            Outcome::FirstUse => "First use: compare the fingerprint with the server.",
            Outcome::SecondConnectionRefused => {
                "FreeRDP asked for a second connection, and the helper refused it."
            }
            Outcome::Network => "The connection or its security negotiation failed.",
            Outcome::NoCredentials => "No password was given.",
            Outcome::ReconnectFailed => "The connection was lost, and reconnecting failed.",
            Outcome::Other => "The connection failed.",
        }
    }

    /// Exit code of the helper for this outcome.
    pub fn exit_code(self) -> i32 {
        match self {
            Outcome::FirstUse => 10,
            Outcome::IdentityMismatch => 11,
            Outcome::LogonFailed
            | Outcome::AccountLocked
            | Outcome::AccountDisabled
            | Outcome::AccountExpired
            | Outcome::AccountRestricted
            | Outcome::PasswordExpired
            | Outcome::PasswordMustChange
            | Outcome::NtlmBlocked
            | Outcome::NoCredentials => 12,
            Outcome::SecondConnectionRefused => 13,
            Outcome::Network | Outcome::Other => 14,
            Outcome::ReconnectFailed => 15,
        }
    }

    /// The server refused this login: trying the same password again could
    /// lock the account, so reconnection stops at once.
    pub fn is_refused_login(self) -> bool {
        matches!(
            self,
            Outcome::LogonFailed
                | Outcome::AccountLocked
                | Outcome::AccountDisabled
                | Outcome::AccountExpired
                | Outcome::AccountRestricted
                | Outcome::PasswordExpired
                | Outcome::PasswordMustChange
                | Outcome::NtlmBlocked
        )
    }
}

/// Maps `freerdp_get_last_error`. The helper's own reasons (identity, first
/// use, a refused second connection) are decided before this is asked.
pub fn from_freerdp(code: u32) -> Outcome {
    match code {
        ffi::ERR_LOGON_FAILURE | ffi::ERR_WRONG_PASSWORD | ffi::ERR_AUTHENTICATION_FAILED => {
            Outcome::LogonFailed
        }
        ffi::ERR_ACCOUNT_LOCKED_OUT => Outcome::AccountLocked,
        ffi::ERR_ACCOUNT_DISABLED => Outcome::AccountDisabled,
        ffi::ERR_ACCOUNT_EXPIRED => Outcome::AccountExpired,
        ffi::ERR_ACCOUNT_RESTRICTION | ffi::ERR_LOGON_TYPE_NOT_GRANTED => {
            Outcome::AccountRestricted
        }
        ffi::ERR_PASSWORD_EXPIRED | ffi::ERR_PASSWORD_CERTAINLY_EXPIRED => Outcome::PasswordExpired,
        ffi::ERR_PASSWORD_MUST_CHANGE => Outcome::PasswordMustChange,
        ffi::ERR_NTLM_BLOCKED => Outcome::NtlmBlocked,
        ffi::ERR_NO_OR_MISSING_CREDENTIALS => Outcome::NoCredentials,
        ffi::ERR_TLS_CONNECT_FAILED
        | ffi::ERR_CONNECT_FAILED
        | ffi::ERR_CONNECT_TRANSPORT_FAILED
        | ffi::ERR_SECURITY_NEGO_CONNECT_FAILED
        | ffi::ERR_SERVER_DENIED_CONNECTION => Outcome::Network,
        _ => Outcome::Other,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn maps_the_login_errors() {
        // The values are FreeRDP's: class CONNECT (2) in the high 16 bits.
        assert_eq!(ffi::ERR_LOGON_FAILURE, 0x0002_0014);
        assert_eq!(from_freerdp(0x0002_0014), Outcome::LogonFailed);
        assert_eq!(from_freerdp(ffi::ERR_WRONG_PASSWORD), Outcome::LogonFailed);
        assert_eq!(
            from_freerdp(ffi::ERR_ACCOUNT_LOCKED_OUT),
            Outcome::AccountLocked
        );
        assert_eq!(
            from_freerdp(ffi::ERR_ACCOUNT_DISABLED),
            Outcome::AccountDisabled
        );
        assert_eq!(
            from_freerdp(ffi::ERR_ACCOUNT_EXPIRED),
            Outcome::AccountExpired
        );
        assert_eq!(
            from_freerdp(ffi::ERR_PASSWORD_EXPIRED),
            Outcome::PasswordExpired
        );
        assert_eq!(
            from_freerdp(ffi::ERR_PASSWORD_CERTAINLY_EXPIRED),
            Outcome::PasswordExpired
        );
        assert_eq!(
            from_freerdp(ffi::ERR_PASSWORD_MUST_CHANGE),
            Outcome::PasswordMustChange
        );
        assert_eq!(
            from_freerdp(ffi::ERR_LOGON_TYPE_NOT_GRANTED),
            Outcome::AccountRestricted
        );
        assert_eq!(from_freerdp(ffi::ERR_NTLM_BLOCKED), Outcome::NtlmBlocked);
        assert_eq!(from_freerdp(ffi::ERR_TLS_CONNECT_FAILED), Outcome::Network);
        assert_eq!(from_freerdp(0), Outcome::Other);
    }

    #[test]
    fn only_refused_logins_stop_reconnection_at_once() {
        assert!(from_freerdp(ffi::ERR_LOGON_FAILURE).is_refused_login());
        assert!(from_freerdp(ffi::ERR_ACCOUNT_LOCKED_OUT).is_refused_login());
        assert!(!from_freerdp(ffi::ERR_CONNECT_TRANSPORT_FAILED).is_refused_login());
        assert!(!from_freerdp(ffi::ERR_TLS_CONNECT_FAILED).is_refused_login());
        assert_eq!(Outcome::ReconnectFailed.exit_code(), 15);
    }

    #[test]
    fn login_errors_share_an_exit_code() {
        assert_eq!(Outcome::AccountLocked.exit_code(), 12);
        assert_ne!(Outcome::IdentityMismatch.exit_code(), 12);
    }
}
