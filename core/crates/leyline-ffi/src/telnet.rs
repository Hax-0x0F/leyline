//! Leyline's own Telnet client protocol for the macOS shell: the core's
//! [`leyline_core::TelnetClient`] behind a lock, so the shell can call it
//! from its connection's queue.
//!
//! It holds no connection and reads no secret: the shell opens the TCP
//! connection and passes bytes through (ADR 0001). The person types every
//! login at the device's prompt.

use std::sync::Mutex;

/// What received bytes give.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct TelnetReceived {
    /// Bytes for the terminal.
    pub data: Vec<u8>,
    /// Bytes to send back to the server.
    pub reply: Vec<u8>,
}

/// What typed text gives.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct TelnetSent {
    /// Bytes to send to the server.
    pub wire: Vec<u8>,
    /// Bytes to show in the terminal, when the server does not echo.
    pub echo: Vec<u8>,
}

/// One Telnet connection's protocol state
/// ([`leyline_core::TelnetClient`]).
#[derive(uniffi::Object)]
pub struct TelnetClient {
    inner: Mutex<leyline_core::TelnetClient>,
}

impl TelnetClient {
    fn with<T>(&self, f: impl FnOnce(&mut leyline_core::TelnetClient) -> T) -> T {
        // A panic while the lock is held cannot leave the state half
        // changed in a way that matters more than the panic itself.
        let mut guard = self
            .inner
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        f(&mut guard)
    }
}

// UniFFI passes owned values across the boundary, so arguments are owned.
#[allow(clippy::needless_pass_by_value)]
#[uniffi::export]
impl TelnetClient {
    /// A client for a terminal of `cols` × `rows` that says it is
    /// `terminal_type` when asked.
    #[uniffi::constructor]
    #[must_use]
    pub fn new(cols: u16, rows: u16, terminal_type: String) -> Self {
        Self {
            inner: Mutex::new(leyline_core::TelnetClient::new(cols, rows, &terminal_type)),
        }
    }

    /// The bytes to send when the connection opens.
    #[must_use]
    pub fn start(&self) -> Vec<u8> {
        self.with(leyline_core::TelnetClient::start)
    }

    /// Parses received bytes.
    #[must_use]
    pub fn receive(&self, bytes: Vec<u8>) -> TelnetReceived {
        let r = self.with(|c| c.receive(&bytes));
        TelnetReceived {
            data: r.data,
            reply: r.reply,
        }
    }

    /// Typed or pasted text, for the wire and the local echo.
    #[must_use]
    pub fn send(&self, bytes: Vec<u8>) -> TelnetSent {
        let s = self.with(|c| c.send(&bytes));
        TelnetSent {
            wire: s.wire,
            echo: s.echo,
        }
    }

    /// A new window size: the bytes to send, if any.
    #[must_use]
    pub fn resize(&self, cols: u16, rows: u16) -> Vec<u8> {
        self.with(|c| c.resize(cols, rows))
    }

    /// Whether the server echoes typed text.
    #[must_use]
    pub fn server_echoes(&self) -> bool {
        self.with(|c| c.server_echoes())
    }
}
