//! Writes the Swift bindings for `leyline-ffi`. Only `platform/macos/run.sh`
//! and the Swift build use it; it is not part of the app.

fn main() {
    uniffi::uniffi_bindgen_main();
}
