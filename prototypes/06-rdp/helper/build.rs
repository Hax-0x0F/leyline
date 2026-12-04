// Links FreeRDP 3 through pkg-config and generates the few struct offsets and
// constants that the hand-written binding in src/ffi.rs needs.
//
// The offsets come from the installed headers: a small C program is compiled
// against them with the system C compiler and prints each value. If FreeRDP
// changes a struct, the offsets follow, and a missing field fails the build.
// This needs no bindgen or libclang, and keeps the binding to the part of
// the API that the helper uses.
use std::env;
use std::fs;
use std::path::PathBuf;
use std::process::Command;

const PACKAGES: &str = "freerdp3 winpr3";

fn pkg_config(flag: &str) -> Vec<String> {
    let out = Command::new("pkg-config")
        .arg(flag)
        .args(PACKAGES.split(' '))
        .output()
        .expect("pkg-config is needed to find FreeRDP 3");
    assert!(
        out.status.success(),
        "pkg-config {flag} {PACKAGES} failed: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    String::from_utf8(out.stdout)
        .unwrap()
        .split_whitespace()
        .map(str::to_owned)
        .collect()
}

// (Rust name, C expression). Every value is printed as an unsigned number.
const VALUES: &[(&str, &str)] = &[
    // struct rdp_freerdp
    ("OFF_INSTANCE_CONTEXT", "offsetof(freerdp, context)"),
    ("OFF_INSTANCE_PRE_CONNECT", "offsetof(freerdp, PreConnect)"),
    (
        "OFF_INSTANCE_POST_CONNECT",
        "offsetof(freerdp, PostConnect)",
    ),
    (
        "OFF_INSTANCE_VERIFY_X509",
        "offsetof(freerdp, VerifyX509Certificate)",
    ),
    (
        "OFF_INSTANCE_LOGON_ERROR_INFO",
        "offsetof(freerdp, LogonErrorInfo)",
    ),
    (
        "OFF_INSTANCE_VERIFY_CERT_EX",
        "offsetof(freerdp, VerifyCertificateEx)",
    ),
    (
        "OFF_INSTANCE_VERIFY_CHANGED_EX",
        "offsetof(freerdp, VerifyChangedCertificateEx)",
    ),
    (
        "OFF_INSTANCE_AUTHENTICATE_EX",
        "offsetof(freerdp, AuthenticateEx)",
    ),
    (
        "OFF_INSTANCE_RETRY_DIALOG",
        "offsetof(freerdp, RetryDialog)",
    ),
    ("SIZEOF_INSTANCE", "sizeof(freerdp)"),
    // struct rdp_context
    ("OFF_CONTEXT_GDI", "offsetof(rdpContext, gdi)"),
    ("OFF_CONTEXT_INPUT", "offsetof(rdpContext, input)"),
    ("OFF_CONTEXT_UPDATE", "offsetof(rdpContext, update)"),
    ("OFF_CONTEXT_SETTINGS", "offsetof(rdpContext, settings)"),
    // struct rdp_gdi
    ("OFF_GDI_WIDTH", "offsetof(rdpGdi, width)"),
    ("OFF_GDI_HEIGHT", "offsetof(rdpGdi, height)"),
    ("OFF_GDI_STRIDE", "offsetof(rdpGdi, stride)"),
    ("OFF_GDI_PRIMARY_BUFFER", "offsetof(rdpGdi, primary_buffer)"),
    // struct rdp_update
    ("OFF_UPDATE_BEGIN_PAINT", "offsetof(rdpUpdate, BeginPaint)"),
    ("OFF_UPDATE_END_PAINT", "offsetof(rdpUpdate, EndPaint)"),
    (
        "OFF_UPDATE_DESKTOP_RESIZE",
        "offsetof(rdpUpdate, DesktopResize)",
    ),
    (
        "OFF_UPDATE_SURFACE_FRAME_MARKER",
        "offsetof(rdpUpdate, SurfaceFrameMarker)",
    ),
    ("FRAMEACTION_END", "SURFACECMD_FRAMEACTION_END"),
    // struct rdp_transport_io
    ("OFF_IO_TCP_CONNECT", "offsetof(rdpTransportIo, TCPConnect)"),
    ("SIZEOF_TRANSPORT_IO", "sizeof(rdpTransportIo)"),
    // settings keys
    ("KEY_SERVER_HOSTNAME", "FreeRDP_ServerHostname"),
    ("KEY_SERVER_PORT", "FreeRDP_ServerPort"),
    ("KEY_USERNAME", "FreeRDP_Username"),
    ("KEY_DOMAIN", "FreeRDP_Domain"),
    ("KEY_PASSWORD", "FreeRDP_Password"),
    ("KEY_CONFIG_PATH", "FreeRDP_ConfigPath"),
    ("KEY_NLA_SECURITY", "FreeRDP_NlaSecurity"),
    ("KEY_TLS_SECURITY", "FreeRDP_TlsSecurity"),
    ("KEY_RDP_SECURITY", "FreeRDP_RdpSecurity"),
    ("KEY_EXT_SECURITY", "FreeRDP_ExtSecurity"),
    ("KEY_RDSTLS_SECURITY", "FreeRDP_RdstlsSecurity"),
    ("KEY_AAD_SECURITY", "FreeRDP_AadSecurity"),
    (
        "KEY_EXTERNAL_CERT_MGMT",
        "FreeRDP_ExternalCertificateManagement",
    ),
    ("KEY_IGNORE_CERTIFICATE", "FreeRDP_IgnoreCertificate"),
    (
        "KEY_AUTO_ACCEPT_CERTIFICATE",
        "FreeRDP_AutoAcceptCertificate",
    ),
    (
        "KEY_AUTO_RECONNECTION_ENABLED",
        "FreeRDP_AutoReconnectionEnabled",
    ),
    (
        "KEY_AUTO_RECONNECT_MAX_RETRIES",
        "FreeRDP_AutoReconnectMaxRetries",
    ),
    (
        "KEY_SUPPORT_GRAPHICS_PIPELINE",
        "FreeRDP_SupportGraphicsPipeline",
    ),
    ("KEY_SOFTWARE_GDI", "FreeRDP_SoftwareGdi"),
    ("KEY_COLOR_DEPTH", "FreeRDP_ColorDepth"),
    ("KEY_DESKTOP_WIDTH", "FreeRDP_DesktopWidth"),
    ("KEY_DESKTOP_HEIGHT", "FreeRDP_DesktopHeight"),
    ("KEY_REDIRECT_CLIPBOARD", "FreeRDP_RedirectClipboard"),
    ("KEY_DEVICE_REDIRECTION", "FreeRDP_DeviceRedirection"),
    ("KEY_AUDIO_PLAYBACK", "FreeRDP_AudioPlayback"),
    ("KEY_AUDIO_CAPTURE", "FreeRDP_AudioCapture"),
    (
        "KEY_SURFACE_COMMANDS_ENABLED",
        "FreeRDP_SurfaceCommandsEnabled",
    ),
    (
        "KEY_SURFACE_FRAME_MARKER_ENABLED",
        "FreeRDP_SurfaceFrameMarkerEnabled",
    ),
    (
        "KEY_FRAME_MARKER_COMMAND_ENABLED",
        "FreeRDP_FrameMarkerCommandEnabled",
    ),
    ("KEY_AUTHENTICATION_ONLY", "FreeRDP_AuthenticationOnly"),
    ("KEY_NTLM_SAM_FILE", "FreeRDP_NtlmSamFile"),
    // pixel format, digests, waits, input flags
    ("PIXEL_FORMAT_BGRA32", "PIXEL_FORMAT_BGRA32"),
    ("WINPR_MD_SHA256", "WINPR_MD_SHA256"),
    ("WAIT_FAILED", "WAIT_FAILED"),
    ("PTR_FLAGS_MOVE", "PTR_FLAGS_MOVE"),
    ("PTR_FLAGS_DOWN", "PTR_FLAGS_DOWN"),
    ("PTR_FLAGS_BUTTON1", "PTR_FLAGS_BUTTON1"),
    ("KBD_FLAGS_RELEASE", "KBD_FLAGS_RELEASE"),
    // errors
    ("ERR_LOGON_FAILURE", "FREERDP_ERROR_CONNECT_LOGON_FAILURE"),
    ("ERR_WRONG_PASSWORD", "FREERDP_ERROR_CONNECT_WRONG_PASSWORD"),
    (
        "ERR_ACCOUNT_LOCKED_OUT",
        "FREERDP_ERROR_CONNECT_ACCOUNT_LOCKED_OUT",
    ),
    (
        "ERR_ACCOUNT_DISABLED",
        "FREERDP_ERROR_CONNECT_ACCOUNT_DISABLED",
    ),
    (
        "ERR_ACCOUNT_EXPIRED",
        "FREERDP_ERROR_CONNECT_ACCOUNT_EXPIRED",
    ),
    (
        "ERR_ACCOUNT_RESTRICTION",
        "FREERDP_ERROR_CONNECT_ACCOUNT_RESTRICTION",
    ),
    (
        "ERR_PASSWORD_EXPIRED",
        "FREERDP_ERROR_CONNECT_PASSWORD_EXPIRED",
    ),
    (
        "ERR_PASSWORD_CERTAINLY_EXPIRED",
        "FREERDP_ERROR_CONNECT_PASSWORD_CERTAINLY_EXPIRED",
    ),
    (
        "ERR_PASSWORD_MUST_CHANGE",
        "FREERDP_ERROR_CONNECT_PASSWORD_MUST_CHANGE",
    ),
    (
        "ERR_LOGON_TYPE_NOT_GRANTED",
        "FREERDP_ERROR_CONNECT_LOGON_TYPE_NOT_GRANTED",
    ),
    (
        "ERR_NO_OR_MISSING_CREDENTIALS",
        "FREERDP_ERROR_CONNECT_NO_OR_MISSING_CREDENTIALS",
    ),
    (
        "ERR_AUTHENTICATION_FAILED",
        "FREERDP_ERROR_AUTHENTICATION_FAILED",
    ),
    ("ERR_TLS_CONNECT_FAILED", "FREERDP_ERROR_TLS_CONNECT_FAILED"),
    ("ERR_CONNECT_FAILED", "FREERDP_ERROR_CONNECT_FAILED"),
    (
        "ERR_CONNECT_TRANSPORT_FAILED",
        "FREERDP_ERROR_CONNECT_TRANSPORT_FAILED",
    ),
    ("ERR_CONNECT_CANCELLED", "FREERDP_ERROR_CONNECT_CANCELLED"),
    (
        "ERR_SECURITY_NEGO_CONNECT_FAILED",
        "FREERDP_ERROR_SECURITY_NEGO_CONNECT_FAILED",
    ),
    ("ERR_NTLM_BLOCKED", "FREERDP_ERROR_CONNECT_NTLM_BLOCKED"),
    (
        "ERR_SERVER_DENIED_CONNECTION",
        "FREERDP_ERROR_SERVER_DENIED_CONNECTION",
    ),
];

fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    let out = PathBuf::from(env::var("OUT_DIR").unwrap());
    let cflags = pkg_config("--cflags");

    let mut c = String::from(
        "#include <stddef.h>\n#include <stdio.h>\n#include <freerdp/freerdp.h>\n\
         #include <freerdp/gdi/gdi.h>\n#include <freerdp/update.h>\n\
         #include <freerdp/transport_io.h>\n#include <freerdp/error.h>\n\
         #include <freerdp/input.h>\n#include <freerdp/version.h>\n#include <winpr/crypto.h>\n#include <winpr/synch.h>\n\
         int main(void) {\n",
    );
    for (name, expr) in VALUES {
        c.push_str(&format!(
            "  printf(\"pub const {name}: u32 = %llu;\\n\", (unsigned long long)({expr}));\n"
        ));
    }
    c.push_str(
        "  printf(\"pub const FREERDP_VERSION: &str = \\\"%s\\\";\\n\", FREERDP_VERSION_FULL);\n",
    );
    c.push_str("  return 0;\n}\n");
    let src = out.join("layout.c");
    let exe = out.join("layout");
    fs::write(&src, c).unwrap();
    let status = Command::new("cc")
        .args(&cflags)
        .arg("-o")
        .arg(&exe)
        .arg(&src)
        .status()
        .expect("a C compiler (cc) is needed to read FreeRDP's struct layout");
    assert!(status.success(), "compiling the layout probe failed");
    let printed = Command::new(&exe).output().unwrap();
    assert!(printed.status.success());
    fs::write(out.join("layout.rs"), printed.stdout).unwrap();

    for flag in pkg_config("--libs") {
        if let Some(dir) = flag.strip_prefix("-L") {
            println!("cargo:rustc-link-search=native={dir}");
        } else if let Some(lib) = flag.strip_prefix("-l") {
            println!("cargo:rustc-link-lib=dylib={lib}");
        }
    }
    println!("cargo:rustc-link-lib=framework=IOSurface");
    println!("cargo:rustc-link-lib=framework=CoreFoundation");
}
