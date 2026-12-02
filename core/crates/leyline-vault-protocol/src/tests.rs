use std::io::Cursor;

use leyline_sealed::{Delivery, Outcome as Delivered, PermitIssuer};

use super::*;

fn frame(kind: u8, len: usize, body: &[u8]) -> Vec<u8> {
    let len = u32::try_from(len).expect("short");
    let mut out = vec![kind];
    out.extend(len.to_be_bytes());
    out.extend(body);
    out
}

#[test]
fn messages_round_trip() {
    let request = Request {
        id: 7,
        op: Op::Read {
            reference: VaultRef::Kdbx {
                entry: "aaaaaaaa-0007-4000-8000-000000000001".to_owned(),
                field: "Password".to_owned(),
            },
        },
    };
    let mut bytes = Vec::new();
    write_message(&mut bytes, &request).expect("write");
    let back: Request = read_message(&mut Cursor::new(bytes)).expect("read");
    assert_eq!(back, request);
}

#[test]
fn limits_are_kept_exactly() {
    // A metadata frame exactly at the limit is read; one byte more is
    // refused before reading its body.
    let at = frame(KIND_META, MAX_META, &vec![b' '; MAX_META]);
    assert!(matches!(
        read_frame(&mut Cursor::new(at)),
        Ok(Frame::Meta(_))
    ));
    let over = frame(KIND_META, MAX_META + 1, &[]);
    assert_eq!(
        read_frame(&mut Cursor::new(over)).err(),
        Some(ProtocolError::TooLarge)
    );
    let value_at = frame(KIND_VALUE, Sealed::MAX_LEN, &vec![1; Sealed::MAX_LEN]);
    assert!(matches!(
        read_frame(&mut Cursor::new(value_at)),
        Ok(Frame::Value(_))
    ));
    let value_over = frame(KIND_VALUE, Sealed::MAX_LEN + 1, &[]);
    assert_eq!(
        read_frame(&mut Cursor::new(value_over)).err(),
        Some(ProtocolError::TooLarge)
    );
}

#[test]
fn bad_frames_are_refused() {
    assert_eq!(
        read_frame(&mut Cursor::new(frame(9, 0, &[]))).err(),
        Some(ProtocolError::BadKind)
    );
    // Cut in the head, and in the body.
    assert_eq!(
        read_frame(&mut Cursor::new(vec![KIND_META, 0])).err(),
        Some(ProtocolError::Closed)
    );
    assert_eq!(
        read_frame(&mut Cursor::new(frame(KIND_META, 10, b"{}"))).err(),
        Some(ProtocolError::Closed)
    );
    assert_eq!(
        read_frame(&mut Cursor::new(frame(KIND_VALUE, 10, b"abc"))).err(),
        Some(ProtocolError::Closed)
    );
    // A value where a message was expected.
    assert_eq!(
        read_message::<Response>(&mut Cursor::new(frame(KIND_VALUE, 1, b"x"))).err(),
        Some(ProtocolError::Unexpected)
    );
    // Invalid JSON and unknown fields; the error holds no input.
    let marker = format!("marker-{}", std::process::id());
    for body in [
        format!("{{\"id\":1,{marker}"),
        format!("{{\"id\":1,\"op\":{{\"op\":\"bw-lock\"}},\"x\":\"{marker}\"}}"),
    ] {
        let bytes = frame(KIND_META, body.len(), body.as_bytes());
        let error = read_message::<Request>(&mut Cursor::new(bytes)).expect_err("refused");
        assert_eq!(error, ProtocolError::BadMessage);
        assert!(!format!("{error} {error:?}").contains(&marker));
    }
}

#[test]
fn a_value_enters_only_through_a_delivery_to_its_target() {
    let mut issuer = PermitIssuer::new();
    let target = TargetId::from_digest([4; 32]);
    let mut out = Vec::new();
    let delivery = Delivery::seal(issuer.issue(target), Sealed::from_vec(b"abc".to_vec()));
    let receipt = delivery.deliver(&mut ValueFrameSink::new(target, &mut out));
    assert_eq!(receipt.outcome(), Delivered::Delivered);
    issuer.settle(receipt).expect("settled");
    assert_eq!(out, frame(KIND_VALUE, 3, b"abc"));
    let mut other = Vec::new();
    let delivery = Delivery::seal(issuer.issue(target), Sealed::from_vec(b"abc".to_vec()));
    let receipt = delivery.deliver(&mut ValueFrameSink::new(
        TargetId::from_digest([5; 32]),
        &mut other,
    ));
    assert!(matches!(receipt.outcome(), Delivered::WrongTarget { .. }));
    issuer.settle(receipt).expect("settled");
    assert_eq!(other.len(), 0);
}
