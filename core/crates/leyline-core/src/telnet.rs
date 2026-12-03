//! Leyline's own Telnet client protocol (RFC 854 and 855), version 1.
//!
//! This module holds no connection: the shell's adapter opens the TCP
//! connection, gives received bytes to [`TelnetClient::receive`], sends its
//! replies, and sends typed text through [`TelnetClient::send`] (ADR 0001).
//! The core starts no programs and opens no sockets.
//!
//! Telnet is plain text. The adapter asks a person before each connection,
//! and the person types every login at the device's prompt: nothing is
//! filled in, stored or logged.
//!
//! **Options:** the client agrees to the server's `ECHO`, `SUPPRESS-GO-AHEAD`
//! and `BINARY`, and offers `NAWS` (window size, RFC 1073), `TERMINAL-TYPE`
//! (RFC 1091), `SUPPRESS-GO-AHEAD` and `BINARY` (RFC 856) itself. It refuses
//! every other option, and never echoes for the server. Negotiation follows
//! the rules of RFC 1143 so that it cannot loop: a request for a state that
//! already holds gets no reply. Subnegotiation longer than
//! [`MAX_SUBNEGOTIATION`] is dropped, and other commands (`AYT`, `GA`,
//! `NOP` and the rest) are ignored.

/// The most bytes of one subnegotiation that are kept. A longer one is
/// dropped as a whole.
pub const MAX_SUBNEGOTIATION: usize = 512;

/// The longest terminal type that is sent.
pub const MAX_TERMINAL_TYPE: usize = 40;

/// The terminal type sent when the one given is not a plain name.
pub const DEFAULT_TERMINAL_TYPE: &str = "xterm-256color";

const IAC: u8 = 255;
const DONT: u8 = 254;
const DO: u8 = 253;
const WONT: u8 = 252;
const WILL: u8 = 251;
const SB: u8 = 250;
const SE: u8 = 240;

const BINARY: u8 = 0;
const ECHO: u8 = 1;
const SGA: u8 = 3;
const TTYPE: u8 = 24;
const NAWS: u8 = 31;

const TTYPE_IS: u8 = 0;
const TTYPE_SEND: u8 = 1;

/// Whether an option is on, and whether this side asked for it and waits
/// for the answer (RFC 1143, without the queue bit: the client never
/// changes its mind while it waits).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
struct Side {
    on: bool,
    asked: bool,
}

/// What the parser waits for.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Parse {
    Data,
    /// After `IAC`.
    Command,
    /// After `IAC WILL`, `WONT`, `DO` or `DONT`: the option.
    Option(u8),
    /// Inside `IAC SB`; `true` after an `IAC` there.
    Sub(bool),
    /// Inside a subnegotiation that is too long, until `IAC SE`; `true` after
    /// an `IAC` there.
    Dropped(bool),
}

/// What one piece of received bytes gives.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct TelnetReceived {
    /// Bytes for the terminal.
    pub data: Vec<u8>,
    /// Bytes to send back to the server: answers to its negotiation.
    pub reply: Vec<u8>,
}

/// What one piece of typed text gives.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct TelnetSent {
    /// Bytes to send to the server.
    pub wire: Vec<u8>,
    /// Bytes to show in the terminal, when the server does not echo.
    pub echo: Vec<u8>,
}

/// The client's side of one Telnet connection: option state and parsing.
#[derive(Clone, Debug)]
pub struct TelnetClient {
    /// Options that the client performs (`WILL`), by option code.
    us: [Side; 256],
    /// Options that the server performs (`DO`), by option code.
    him: [Side; 256],
    parse: Parse,
    sub: Vec<u8>,
    /// A received `CR` in text mode, to drop the `NUL` that may follow.
    after_cr: bool,
    cols: u16,
    rows: u16,
    terminal_type: String,
}

impl TelnetClient {
    /// A client for a terminal of `cols` × `rows`, which says that it is
    /// `terminal_type` when asked: a plain name of letters, digits and
    /// `-+._`, or else [`DEFAULT_TERMINAL_TYPE`].
    #[must_use]
    pub fn new(cols: u16, rows: u16, terminal_type: &str) -> Self {
        let plain = !terminal_type.is_empty()
            && terminal_type.len() <= MAX_TERMINAL_TYPE
            && terminal_type
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'+' | b'.' | b'_'));
        Self {
            us: [Side::default(); 256],
            him: [Side::default(); 256],
            parse: Parse::Data,
            sub: Vec::new(),
            after_cr: false,
            cols,
            rows,
            terminal_type: if plain {
                terminal_type.to_owned()
            } else {
                DEFAULT_TERMINAL_TYPE.to_owned()
            },
        }
    }

    /// What the client offers when the connection opens: it asks the server
    /// to echo and to suppress go-ahead, and offers its window size and
    /// terminal type.
    pub fn start(&mut self) -> Vec<u8> {
        let mut out = Vec::new();
        for option in [ECHO, SGA] {
            self.him[usize::from(option)].asked = true;
            out.extend([IAC, DO, option]);
        }
        for option in [NAWS, TTYPE] {
            self.us[usize::from(option)].asked = true;
            out.extend([IAC, WILL, option]);
        }
        out
    }

    /// Whether the server echoes what is typed. When it does not, the
    /// terminal shows typed text itself ([`TelnetSent::echo`]).
    #[must_use]
    pub fn server_echoes(&self) -> bool {
        self.him[usize::from(ECHO)].on
    }

    /// Whether the window size option is on.
    #[must_use]
    pub fn sends_window_size(&self) -> bool {
        self.us[usize::from(NAWS)].on
    }

    /// Parses received bytes.
    pub fn receive(&mut self, bytes: &[u8]) -> TelnetReceived {
        let mut out = TelnetReceived::default();
        for &byte in bytes {
            self.parse = match self.parse {
                Parse::Data => {
                    if byte == IAC {
                        Parse::Command
                    } else {
                        self.data(byte, &mut out.data);
                        Parse::Data
                    }
                }
                Parse::Command => match byte {
                    IAC => {
                        self.data(IAC, &mut out.data);
                        Parse::Data
                    }
                    WILL | WONT | DO | DONT => Parse::Option(byte),
                    SB => {
                        self.sub.clear();
                        Parse::Sub(false)
                    }
                    // NOP, data mark, break, AYT, GA and the rest: ignored.
                    _ => Parse::Data,
                },
                Parse::Option(verb) => {
                    self.negotiate(verb, byte, &mut out.reply);
                    Parse::Data
                }
                Parse::Sub(false) => {
                    if byte == IAC {
                        Parse::Sub(true)
                    } else {
                        self.sub_byte(byte)
                    }
                }
                Parse::Sub(true) => match byte {
                    SE => {
                        self.subnegotiation(&mut out.reply);
                        Parse::Data
                    }
                    IAC => self.sub_byte(IAC),
                    // Not allowed inside a subnegotiation: drop it.
                    _ => {
                        self.sub.clear();
                        Parse::Data
                    }
                },
                Parse::Dropped(false) => Parse::Dropped(byte == IAC),
                Parse::Dropped(true) => match byte {
                    SE => Parse::Data,
                    _ => Parse::Dropped(false),
                },
            };
        }
        out
    }

    /// Typed or pasted text, for the wire: `IAC` doubled and, in text mode,
    /// a lone `CR` sent as `CR NUL` (RFC 854).
    #[must_use]
    pub fn send(&self, bytes: &[u8]) -> TelnetSent {
        let binary = self.us[usize::from(BINARY)].on;
        let mut out = TelnetSent::default();
        for (i, &byte) in bytes.iter().enumerate() {
            out.wire.push(byte);
            if byte == IAC {
                out.wire.push(IAC);
            } else if byte == b'\r' && !binary && bytes.get(i + 1) != Some(&b'\n') {
                out.wire.push(0);
            }
        }
        if !self.server_echoes() {
            for (i, &byte) in bytes.iter().enumerate() {
                out.echo.push(byte);
                if byte == b'\r' && bytes.get(i + 1) != Some(&b'\n') {
                    out.echo.push(b'\n');
                }
            }
        }
        out
    }

    /// A new window size. Returns the bytes to send, if the server asked for
    /// it.
    pub fn resize(&mut self, cols: u16, rows: u16) -> Vec<u8> {
        self.cols = cols;
        self.rows = rows;
        if self.sends_window_size() {
            self.window_size()
        } else {
            Vec::new()
        }
    }

    fn data(&mut self, byte: u8, data: &mut Vec<u8>) {
        let binary = self.him[usize::from(BINARY)].on;
        if !binary && self.after_cr && byte == 0 {
            self.after_cr = false;
            return;
        }
        self.after_cr = byte == b'\r';
        data.push(byte);
    }

    fn sub_byte(&mut self, byte: u8) -> Parse {
        if self.sub.len() >= MAX_SUBNEGOTIATION {
            self.sub.clear();
            return Parse::Dropped(false);
        }
        self.sub.push(byte);
        Parse::Sub(false)
    }

    fn negotiate(&mut self, verb: u8, option: u8, reply: &mut Vec<u8>) {
        let index = usize::from(option);
        match verb {
            WILL | WONT => {
                let accept = matches!(option, ECHO | SGA | BINARY);
                let side = &mut self.him[index];
                let wanted = verb == WILL;
                if side.asked {
                    // The answer to our own request: no reply.
                    side.asked = false;
                    side.on = wanted && accept;
                    if wanted && !accept {
                        reply.extend([IAC, DONT, option]);
                    }
                } else if side.on != wanted {
                    if wanted && !accept {
                        reply.extend([IAC, DONT, option]);
                    } else {
                        side.on = wanted;
                        reply.extend([IAC, if wanted { DO } else { DONT }, option]);
                    }
                }
            }
            DO | DONT => {
                let accept = matches!(option, NAWS | TTYPE | SGA | BINARY);
                let wanted = verb == DO;
                let side = &mut self.us[index];
                let was_on = side.on;
                if side.asked {
                    side.asked = false;
                    side.on = wanted && accept;
                    if wanted && !accept {
                        reply.extend([IAC, WONT, option]);
                    }
                } else if side.on != wanted {
                    if wanted && !accept {
                        reply.extend([IAC, WONT, option]);
                    } else {
                        side.on = wanted;
                        reply.extend([IAC, if wanted { WILL } else { WONT }, option]);
                    }
                }
                if option == NAWS && !was_on && self.us[index].on {
                    reply.extend(self.window_size());
                }
            }
            _ => {}
        }
    }

    fn subnegotiation(&mut self, reply: &mut Vec<u8>) {
        let sub = std::mem::take(&mut self.sub);
        if sub.as_slice() == [TTYPE, TTYPE_SEND] && self.us[usize::from(TTYPE)].on {
            reply.extend([IAC, SB, TTYPE, TTYPE_IS]);
            reply.extend(self.terminal_type.as_bytes());
            reply.extend([IAC, SE]);
        }
        // Every other subnegotiation is ignored.
    }

    fn window_size(&self) -> Vec<u8> {
        let mut out = vec![IAC, SB, NAWS];
        for byte in self
            .cols
            .to_be_bytes()
            .into_iter()
            .chain(self.rows.to_be_bytes())
        {
            out.push(byte);
            if byte == IAC {
                out.push(IAC);
            }
        }
        out.extend([IAC, SE]);
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn client() -> TelnetClient {
        TelnetClient::new(80, 24, "xterm-256color")
    }

    #[test]
    fn start_offers_the_supported_options() {
        let mut c = client();
        assert_eq!(
            c.start(),
            vec![
                IAC, DO, ECHO, IAC, DO, SGA, IAC, WILL, NAWS, IAC, WILL, TTYPE
            ]
        );
    }

    #[test]
    fn answers_to_our_requests_get_no_reply() {
        let mut c = client();
        c.start();
        let r = c.receive(&[IAC, WILL, ECHO, IAC, WILL, SGA, IAC, DO, TTYPE]);
        assert_eq!(r.reply, Vec::<u8>::new(), "{:?}", r.reply);
        assert!(c.server_echoes());
        // NAWS: the window size follows the agreement.
        let r = c.receive(&[IAC, DO, NAWS]);
        assert_eq!(r.reply, vec![IAC, SB, NAWS, 0, 80, 0, 24, IAC, SE]);
        // Repeated: no reply, so there is no loop.
        assert_eq!(
            c.receive(&[IAC, DO, NAWS, IAC, WILL, ECHO]).reply,
            Vec::<u8>::new()
        );
    }

    #[test]
    fn requests_from_the_server_are_answered_once() {
        let mut c = client();
        let r = c.receive(&[IAC, WILL, ECHO, IAC, DO, BINARY, IAC, WILL, BINARY]);
        assert_eq!(
            r.reply,
            vec![IAC, DO, ECHO, IAC, WILL, BINARY, IAC, DO, BINARY]
        );
        assert_eq!(c.receive(&[IAC, WILL, ECHO]).reply, Vec::<u8>::new());
        let r = c.receive(&[IAC, WONT, ECHO]);
        assert_eq!(r.reply, vec![IAC, DONT, ECHO]);
        assert!(!c.server_echoes());
        assert_eq!(c.receive(&[IAC, WONT, ECHO]).reply, Vec::<u8>::new());
    }

    #[test]
    fn other_options_are_refused_safely() {
        let mut c = client();
        // Linemode (34), environment (39), status (5), and asking us to echo.
        let r = c.receive(&[IAC, DO, 34, IAC, DO, 39, IAC, WILL, 5, IAC, DO, ECHO]);
        assert_eq!(
            r.reply,
            vec![IAC, WONT, 34, IAC, WONT, 39, IAC, DONT, 5, IAC, WONT, ECHO]
        );
        // Refusing an option that is off again needs no reply.
        assert_eq!(
            c.receive(&[IAC, DONT, 34, IAC, WONT, 5]).reply,
            Vec::<u8>::new()
        );
        // A refused option that we asked for: off.
        let mut c = client();
        c.start();
        assert_eq!(
            c.receive(&[IAC, WONT, ECHO, IAC, DONT, NAWS]).reply,
            Vec::<u8>::new()
        );
        assert!(!c.server_echoes());
        assert!(!c.sends_window_size());
    }

    #[test]
    fn terminal_type_is_sent_only_when_asked_after_agreeing() {
        let mut c = client();
        assert_eq!(
            c.receive(&[IAC, SB, TTYPE, TTYPE_SEND, IAC, SE]).reply,
            Vec::<u8>::new()
        );
        c.receive(&[IAC, DO, TTYPE]);
        let r = c.receive(&[IAC, SB, TTYPE, TTYPE_SEND, IAC, SE]);
        let mut expected = vec![IAC, SB, TTYPE, TTYPE_IS];
        expected.extend(b"xterm-256color");
        expected.extend([IAC, SE]);
        assert_eq!(r.reply, expected);
        // An unsafe name is not sent.
        let mut c = TelnetClient::new(80, 24, "vt100\r\nx");
        c.receive(&[IAC, DO, TTYPE]);
        let r = c.receive(&[IAC, SB, TTYPE, TTYPE_SEND, IAC, SE]);
        assert!(r.reply.windows(14).any(|w| w == b"xterm-256color"));
    }

    #[test]
    fn data_is_kept_across_pieces_and_commands() {
        let mut c = client();
        let mut data = Vec::new();
        for piece in [
            &b"ab"[..],
            &[IAC],
            &[IAC, b'c', IAC],
            &[241, b'd', IAC, WILL],
            &[ECHO, b'\r'],
            &[0, b'\r', b'\n'],
        ] {
            data.extend(c.receive(piece).data);
        }
        assert_eq!(data, b"ab\xffcd\r\r\n");
    }

    #[test]
    fn a_long_subnegotiation_is_dropped() {
        let mut c = client();
        c.receive(&[IAC, DO, TTYPE]);
        let mut bytes = vec![IAC, SB, TTYPE];
        bytes.extend(std::iter::repeat_n(b'x', MAX_SUBNEGOTIATION + 10));
        bytes.extend([IAC, SE]);
        bytes.extend(b"after");
        let r = c.receive(&bytes);
        assert_eq!(r.reply, Vec::<u8>::new());
        assert_eq!(r.data, b"after");
        // A command inside a subnegotiation ends it without a reply.
        let r = c.receive(&[IAC, SB, TTYPE, TTYPE_SEND, IAC, WILL, b'z']);
        assert_eq!(r.reply, Vec::<u8>::new());
        assert_eq!(r.data, b"z");
    }

    #[test]
    fn sending_doubles_iac_and_pads_a_lone_cr() {
        let mut c = client();
        let s = c.send(&[b'a', IAC, b'\r']);
        assert_eq!(s.wire, vec![b'a', IAC, IAC, b'\r', 0]);
        // The server does not echo yet: the terminal shows it.
        assert_eq!(s.echo, vec![b'a', IAC, b'\r', b'\n']);
        c.receive(&[IAC, WILL, ECHO, IAC, DO, BINARY]);
        let s = c.send(b"x\r\ny\r");
        assert_eq!(s.wire, b"x\r\ny\r");
        assert_eq!(s.echo, Vec::<u8>::new());
    }

    #[test]
    fn window_size_doubles_iac_and_follows_resizes() {
        let mut c = client();
        assert_eq!(c.resize(100, 30), Vec::<u8>::new());
        c.receive(&[IAC, DO, NAWS]);
        assert_eq!(
            c.resize(255, 0x01ff),
            vec![IAC, SB, NAWS, 0, IAC, IAC, 1, IAC, IAC, IAC, SE]
        );
    }
}
