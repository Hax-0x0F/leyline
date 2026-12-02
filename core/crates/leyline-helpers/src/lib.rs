//! Starting Leyline's vault helpers and talking to them (ADR 0004).
//!
//! One helper process runs for each vault (decided on 2026-12-02). A
//! [`HelperChannel`] sends one request at a time and waits for its answer
//! under a deadline. Anything unexpected (another id or reference, a frame
//! of the wrong kind, a frame nobody asked for, a helper that ends mid-frame
//! or stops answering) breaks the channel: the helper is stopped, and every
//! later request is [`ChannelError::Unavailable`], never a missing item.

use std::ffi::OsString;
use std::fmt;
use std::io::{Read, Write};
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, TryRecvError};
use std::thread;
use std::time::Duration;

use leyline_sealed::{Delivery, Outcome as Delivered, Sealed, TargetId};
use leyline_vault_protocol::{
    Frame, Op, Outcome, ProtocolError, Request, Response, ValueFrameSink, decode, read_frame,
    write_message,
};

/// The default deadline of one request.
pub const DEFAULT_DEADLINE: Duration = Duration::from_mins(2);

/// Why a request failed.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ChannelError {
    /// The helper broke the protocol, ended, or did not answer in time. It
    /// was stopped; nothing more is asked of it.
    Unavailable(ProtocolError),
    /// The request needs a value and none came, or the value was for
    /// another target. Nothing was sent.
    NoValue,
    /// A value came for a request that takes none. Nothing was sent.
    UnexpectedValue,
}

impl fmt::Display for ChannelError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            ChannelError::Unavailable(e) => write!(f, "the vault helper is unavailable: {e}"),
            ChannelError::NoValue => f.write_str("the request needs a value for this helper"),
            ChannelError::UnexpectedValue => f.write_str("the request takes no value"),
        }
    }
}

impl std::error::Error for ChannelError {}

/// An answer: the outcome, and the value when the outcome announced one.
pub struct Reply {
    /// What happened.
    pub outcome: Outcome,
    /// The value of a read.
    pub value: Option<Sealed>,
}

impl fmt::Debug for Reply {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Reply")
            .field("outcome", &self.outcome)
            .field("value", &self.value.as_ref().map(|_| "<sealed>"))
            .finish()
    }
}

/// A channel to one helper.
pub struct HelperChannel {
    child: Option<Child>,
    writer: Box<dyn Write + Send>,
    frames: Receiver<Result<Frame, ProtocolError>>,
    next_id: u64,
    value_target: TargetId,
    deadline: Duration,
    broken: Option<ProtocolError>,
}

impl fmt::Debug for HelperChannel {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("HelperChannel")
            .field("next_id", &self.next_id)
            .field("broken", &self.broken)
            .finish_non_exhaustive()
    }
}

/// Starts the helper `program` with an environment built from nothing
/// (only `PATH=/usr/bin:/bin`), its standard input and output as the
/// channel, and its standard error thrown away. Values sent to it must be
/// deliveries for `value_target`.
///
/// # Errors
///
/// [`ChannelError::Unavailable`] if it cannot be started.
pub fn start_vault_helper(
    program: &Path,
    value_target: TargetId,
    deadline: Duration,
) -> Result<HelperChannel, ChannelError> {
    let mut child = Command::new(program)
        .env_clear()
        .envs(helper_env())
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| ChannelError::Unavailable(ProtocolError::Io(e.kind())))?;
    let (Some(stdin), Some(stdout)) = (child.stdin.take(), child.stdout.take()) else {
        let _ = child.kill();
        let _ = child.wait();
        return Err(ChannelError::Unavailable(ProtocolError::Closed));
    };
    let mut channel = HelperChannel::over(stdout, stdin, value_target, deadline);
    channel.child = Some(child);
    Ok(channel)
}

/// The whole environment of a helper.
#[must_use]
pub fn helper_env() -> Vec<(OsString, OsString)> {
    vec![("PATH".into(), "/usr/bin:/bin".into())]
}

impl HelperChannel {
    /// A channel over any reader and writer, for a helper started another
    /// way, and for tests.
    pub fn over(
        reader: impl Read + Send + 'static,
        writer: impl Write + Send + 'static,
        value_target: TargetId,
        deadline: Duration,
    ) -> HelperChannel {
        let (send, frames) = mpsc::channel();
        let mut reader = reader;
        thread::spawn(move || {
            loop {
                let frame = read_frame(&mut reader);
                let end = frame.is_err();
                if send.send(frame).is_err() || end {
                    break;
                }
            }
        });
        HelperChannel {
            child: None,
            writer: Box::new(writer),
            frames,
            next_id: 1,
            value_target,
            deadline,
            broken: None,
        }
    }

    /// Whether the channel was broken.
    #[must_use]
    pub fn is_broken(&self) -> bool {
        self.broken.is_some()
    }

    fn fail(&mut self, error: ProtocolError) -> ChannelError {
        self.broken.get_or_insert(error);
        if let Some(child) = &mut self.child {
            let _ = child.kill();
            let _ = child.wait();
        }
        ChannelError::Unavailable(error)
    }

    fn next_frame(&mut self) -> Result<Frame, ChannelError> {
        match self.frames.recv_timeout(self.deadline) {
            Ok(Ok(frame)) => Ok(frame),
            Ok(Err(e)) => Err(self.fail(e)),
            Err(RecvTimeoutError::Timeout) => {
                Err(self.fail(ProtocolError::Io(std::io::ErrorKind::TimedOut)))
            }
            Err(RecvTimeoutError::Disconnected) => Err(self.fail(ProtocolError::Closed)),
        }
    }

    /// Sends `op`, with `value` if the op takes one, and waits for its
    /// answer.
    ///
    /// # Errors
    ///
    /// See [`ChannelError`].
    pub fn request(&mut self, op: Op, value: Option<Delivery>) -> Result<Reply, ChannelError> {
        if let Some(e) = self.broken {
            if let Some(d) = value {
                let _ = d.cancel();
            }
            return Err(ChannelError::Unavailable(e));
        }
        match (op.sends_value(), &value) {
            (true, None) => return Err(ChannelError::NoValue),
            (false, Some(_)) => {
                if let Some(d) = value {
                    let _ = d.cancel();
                }
                return Err(ChannelError::UnexpectedValue);
            }
            _ => {}
        }
        if let Some(d) = &value
            && d.target() != self.value_target
        {
            if let Some(d) = value {
                let _ = d.cancel();
            }
            return Err(ChannelError::NoValue);
        }
        // A frame that arrived since the last answer was never asked for.
        match self.frames.try_recv() {
            Ok(Ok(_)) => return Err(self.fail(ProtocolError::Unexpected)),
            Ok(Err(e)) => return Err(self.fail(e)),
            Err(TryRecvError::Disconnected) => return Err(self.fail(ProtocolError::Closed)),
            Err(TryRecvError::Empty) => {}
        }
        let id = self.next_id;
        self.next_id += 1;
        let reference = op.reference().cloned();
        let request = Request { id, op };
        if let Err(e) = write_message(&mut self.writer, &request) {
            if let Some(d) = value {
                let _ = d.cancel();
            }
            return Err(self.fail(e));
        }
        if let Some(delivery) = value {
            let receipt = delivery.deliver(&mut ValueFrameSink::new(
                self.value_target,
                &mut self.writer,
            ));
            if receipt.outcome() != Delivered::Delivered {
                return Err(self.fail(ProtocolError::Io(std::io::ErrorKind::BrokenPipe)));
            }
        }
        let response: Response = match self.next_frame()? {
            Frame::Meta(bytes) => decode(&bytes).map_err(|e| self.fail(e))?,
            Frame::Value(_) => return Err(self.fail(ProtocolError::Unexpected)),
        };
        if response.id != id || response.reference != reference {
            return Err(self.fail(ProtocolError::Mismatch));
        }
        let value = if response.outcome == Outcome::Value {
            match self.next_frame()? {
                Frame::Value(sealed) => Some(sealed),
                Frame::Meta(_) => return Err(self.fail(ProtocolError::Unexpected)),
            }
        } else {
            None
        };
        Ok(Reply {
            outcome: response.outcome,
            value,
        })
    }

    /// For a helper that ends after one request: checks that it closes the
    /// channel and sends nothing more.
    ///
    /// # Errors
    ///
    /// [`ChannelError::Unavailable`] if it sends anything or does not end
    /// in time.
    pub fn expect_end(&mut self) -> Result<(), ChannelError> {
        match self.frames.recv_timeout(self.deadline) {
            Ok(Err(ProtocolError::Closed)) | Err(RecvTimeoutError::Disconnected) => {
                if let Some(child) = &mut self.child {
                    let _ = child.wait();
                }
                self.broken = Some(ProtocolError::Closed);
                Ok(())
            }
            Ok(Ok(_)) => Err(self.fail(ProtocolError::Unexpected)),
            Ok(Err(e)) => Err(self.fail(e)),
            Err(RecvTimeoutError::Timeout) => {
                Err(self.fail(ProtocolError::Io(std::io::ErrorKind::TimedOut)))
            }
        }
    }
}

impl Drop for HelperChannel {
    fn drop(&mut self) {
        if let Some(child) = &mut self.child {
            let _ = child.kill();
            let _ = child.wait();
        }
    }
}
