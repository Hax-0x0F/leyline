//! Links FreeRDP 3 from the prefix that platform/macos/scripts/build-freerdp.sh
//! makes, and generates the few struct offsets and constants that the
//! hand-written binding in src/ffi.rs needs.
//!
//! The offsets come from the prefix's headers: a small C program is compiled
//! against them with the system C compiler and prints each value. If FreeRDP
//! changes a struct, the offsets follow, and a missing field fails the build.
//! This needs no bindgen or libclang, and keeps the binding to the part of
//! the API that the helper uses.
//!
//! The real helper builds only on macOS and only with FREERDP_PREFIX, never
//! against Homebrew or another FreeRDP on the system. Without both, this
//! script sets no `freerdp` cfg and the crate builds a stub that exits with a
//! message (src/main.rs), so `cargo test --workspace` and clippy run on
//! Linux and on a Mac without the prefix.
use std::env;
use std::fs;
use std::path::PathBuf;
use std::process::Command;

const PACKAGES: &str = "freerdp3 freerdp-client3 winpr3";

/// The prefix, when the target is macOS and FREERDP_PREFIX is set.
fn prefix() -> Option<String> {
    if env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("macos") {
        return None;
    }
    env::var("FREERDP_PREFIX").ok().filter(|p| !p.is_empty())
}

/// pkg-config sees only the prefix's own `.pc` files (`PKG_CONFIG_LIBDIR`,
/// as platform/macos/freerdp/README.md asks), so no dependency comes from
/// Homebrew.
fn pkg_config(prefix: &str, flag: &str) -> Vec<String> {
    let mut cmd = Command::new("pkg-config");
    cmd.env("PKG_CONFIG_LIBDIR", format!("{prefix}/lib/pkgconfig"));
    cmd.env_remove("PKG_CONFIG_PATH");
    let out = cmd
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
    (
        "OFF_INSTANCE_LOAD_CHANNELS",
        "offsetof(freerdp, LoadChannels)",
    ),
    (
        "OFF_INSTANCE_PRESENT_GATEWAY_MESSAGE",
        "offsetof(freerdp, PresentGatewayMessage)",
    ),
    ("SIZEOF_INSTANCE", "sizeof(freerdp)"),
    // struct rdp_context
    ("OFF_CONTEXT_GDI", "offsetof(rdpContext, gdi)"),
    ("OFF_CONTEXT_INPUT", "offsetof(rdpContext, input)"),
    ("OFF_CONTEXT_UPDATE", "offsetof(rdpContext, update)"),
    ("OFF_CONTEXT_SETTINGS", "offsetof(rdpContext, settings)"),
    ("OFF_CONTEXT_PUBSUB", "offsetof(rdpContext, pubSub)"),
    ("OFF_CONTEXT_CHANNELS", "offsetof(rdpContext, channels)"),
    // channel events
    (
        "OFF_CHANNEL_EVENT_NAME",
        "offsetof(ChannelConnectedEventArgs, name)",
    ),
    (
        "OFF_CHANNEL_EVENT_INTERFACE",
        "offsetof(ChannelConnectedEventArgs, pInterface)",
    ),
    (
        "OFF_CHANNEL_DISCONNECTED_NAME",
        "offsetof(ChannelDisconnectedEventArgs, name)",
    ),
    // clipboard: sizes and offsets that ffi.rs checks against its structs
    (
        "SIZEOF_CLIPRDR_CLIENT_CONTEXT",
        "sizeof(CliprdrClientContext)",
    ),
    (
        "OFF_CLIPRDR_SERVER_FILE_CONTENTS_RESPONSE",
        "offsetof(CliprdrClientContext, ServerFileContentsResponse)",
    ),
    (
        "OFF_CLIPRDR_RDPCONTEXT",
        "offsetof(CliprdrClientContext, rdpcontext)",
    ),
    ("SIZEOF_CLIPRDR_HEADER", "sizeof(CLIPRDR_HEADER)"),
    (
        "SIZEOF_CLIPRDR_CAPABILITIES",
        "sizeof(CLIPRDR_CAPABILITIES)",
    ),
    (
        "SIZEOF_CLIPRDR_GENERAL_CAPABILITY_SET",
        "sizeof(CLIPRDR_GENERAL_CAPABILITY_SET)",
    ),
    ("SIZEOF_CLIPRDR_FORMAT", "sizeof(CLIPRDR_FORMAT)"),
    ("SIZEOF_CLIPRDR_FORMAT_LIST", "sizeof(CLIPRDR_FORMAT_LIST)"),
    (
        "SIZEOF_CLIPRDR_FORMAT_DATA_REQUEST",
        "sizeof(CLIPRDR_FORMAT_DATA_REQUEST)",
    ),
    (
        "SIZEOF_CLIPRDR_FORMAT_DATA_RESPONSE",
        "sizeof(CLIPRDR_FORMAT_DATA_RESPONSE)",
    ),
    (
        "SIZEOF_CLIPRDR_FILE_CONTENTS_REQUEST",
        "sizeof(CLIPRDR_FILE_CONTENTS_REQUEST)",
    ),
    (
        "OFF_CLIPRDR_FILE_CONTENTS_REQUEST_CLIP_DATA_ID",
        "offsetof(CLIPRDR_FILE_CONTENTS_REQUEST, clipDataId)",
    ),
    (
        "SIZEOF_CLIPRDR_FILE_CONTENTS_RESPONSE",
        "sizeof(CLIPRDR_FILE_CONTENTS_RESPONSE)",
    ),
    ("CB_RESPONSE_OK", "CB_RESPONSE_OK"),
    ("CB_RESPONSE_FAIL", "CB_RESPONSE_FAIL"),
    ("CB_CAPSTYPE_GENERAL", "CB_CAPSTYPE_GENERAL"),
    ("CB_CAPSTYPE_GENERAL_LEN", "CB_CAPSTYPE_GENERAL_LEN"),
    ("CB_CAPS_VERSION_2", "CB_CAPS_VERSION_2"),
    ("CB_USE_LONG_FORMAT_NAMES", "CB_USE_LONG_FORMAT_NAMES"),
    ("CB_STREAM_FILECLIP_ENABLED", "CB_STREAM_FILECLIP_ENABLED"),
    ("CB_FILECLIP_NO_FILE_PATHS", "CB_FILECLIP_NO_FILE_PATHS"),
    (
        "CB_HUGE_FILE_SUPPORT_ENABLED",
        "CB_HUGE_FILE_SUPPORT_ENABLED",
    ),
    ("FILECONTENTS_SIZE", "FILECONTENTS_SIZE"),
    ("FILECONTENTS_RANGE", "FILECONTENTS_RANGE"),
    // display control, drives
    (
        "OFF_DISP_SEND_MONITOR_LAYOUT",
        "offsetof(DispClientContext, SendMonitorLayout)",
    ),
    (
        "SIZEOF_DISPLAY_CONTROL_MONITOR_LAYOUT",
        "sizeof(DISPLAY_CONTROL_MONITOR_LAYOUT)",
    ),
    (
        "DISPLAY_CONTROL_MONITOR_PRIMARY",
        "DISPLAY_CONTROL_MONITOR_PRIMARY",
    ),
    (
        "OFF_RDPDR_REGISTER_DEVICE",
        "offsetof(RdpdrClientContext, RdpdrRegisterDevice)",
    ),
    (
        "OFF_RDPDR_UNREGISTER_DEVICE",
        "offsetof(RdpdrClientContext, RdpdrUnregisterDevice)",
    ),
    ("RDPDR_DTYP_FILESYSTEM", "RDPDR_DTYP_FILESYSTEM"),
    // The removed drive's stand-in (channels.rs): devman, device, IRP and
    // the output stream.
    ("SIZEOF_DEVICE", "sizeof(DEVICE)"),
    ("OFF_DEVICE_IRP_REQUEST", "offsetof(DEVICE, IRPRequest)"),
    ("OFF_DEVICE_FREE", "offsetof(DEVICE, Free)"),
    ("SIZEOF_IRP", "sizeof(IRP)"),
    ("OFF_IRP_FILE_ID", "offsetof(IRP, FileId)"),
    ("OFF_IRP_MAJOR", "offsetof(IRP, MajorFunction)"),
    ("OFF_IRP_IO_STATUS", "offsetof(IRP, IoStatus)"),
    ("OFF_IRP_OUTPUT", "offsetof(IRP, output)"),
    ("OFF_IRP_COMPLETE", "offsetof(IRP, Complete)"),
    ("SIZEOF_DEVMAN", "sizeof(DEVMAN)"),
    ("OFF_DEVMAN_DEVICES", "offsetof(DEVMAN, devices)"),
    (
        "SIZEOF_DEVICE_SERVICE_ENTRY_POINTS",
        "sizeof(DEVICE_SERVICE_ENTRY_POINTS)",
    ),
    ("OFF_STREAM_POINTER", "offsetof(wStream, pointer)"),
    ("IRP_MJ_CREATE", "IRP_MJ_CREATE"),
    ("IRP_MJ_CLOSE", "IRP_MJ_CLOSE"),
    ("IRP_MJ_READ", "IRP_MJ_READ"),
    ("IRP_MJ_WRITE", "IRP_MJ_WRITE"),
    ("IRP_MJ_DEVICE_CONTROL", "IRP_MJ_DEVICE_CONTROL"),
    ("IRP_MJ_LOCK_CONTROL", "IRP_MJ_LOCK_CONTROL"),
    ("STATUS_ACCESS_DENIED", "(unsigned)STATUS_ACCESS_DENIED"),
    // channel add-ins
    ("ADDIN_CHANNEL_STATIC", "FREERDP_ADDIN_CHANNEL_STATIC"),
    ("ADDIN_CHANNEL_ENTRYEX", "FREERDP_ADDIN_CHANNEL_ENTRYEX"),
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
        "OFF_UPDATE_SAVE_SESSION_INFO",
        "offsetof(rdpUpdate, SaveSessionInfo)",
    ),
    (
        "INFO_TYPE_LOGON_EXTENDED_INF",
        "INFO_TYPE_LOGON_EXTENDED_INF",
    ),
    (
        "OFF_LOGON_INFO_EX_HAVE_COOKIE",
        "offsetof(logon_info_ex, haveCookie)",
    ),
    (
        "OFF_LOGON_INFO_EX_LOGON_ID",
        "offsetof(logon_info_ex, LogonId)",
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
    (
        "KEY_SUPPORT_DYNAMIC_CHANNELS",
        "FreeRDP_SupportDynamicChannels",
    ),
    (
        "KEY_SUPPORT_DISPLAY_CONTROL",
        "FreeRDP_SupportDisplayControl",
    ),
    (
        "KEY_DYNAMIC_RESOLUTION_UPDATE",
        "FreeRDP_DynamicResolutionUpdate",
    ),
    ("KEY_GFX_H264", "FreeRDP_GfxH264"),
    ("KEY_GFX_AVC444", "FreeRDP_GfxAVC444"),
    ("KEY_GFX_AVC444V2", "FreeRDP_GfxAVC444v2"),
    ("KEY_GFX_PROGRESSIVE", "FreeRDP_GfxProgressive"),
    ("KEY_GFX_PROGRESSIVE_V2", "FreeRDP_GfxProgressiveV2"),
    ("KEY_GFX_PLANAR", "FreeRDP_GfxPlanar"),
    ("KEY_REMOTE_FX_CODEC", "FreeRDP_RemoteFxCodec"),
    ("KEY_NS_CODEC", "FreeRDP_NSCodec"),
    ("KEY_KEYBOARD_LAYOUT", "FreeRDP_KeyboardLayout"),
    (
        "KEY_SYNCHRONOUS_STATIC_CHANNELS",
        "FreeRDP_SynchronousStaticChannels",
    ),
    (
        "KEY_SYNCHRONOUS_DYNAMIC_CHANNELS",
        "FreeRDP_SynchronousDynamicChannels",
    ),
    ("KEY_REDIRECT_DRIVES", "FreeRDP_RedirectDrives"),
    ("KEY_REDIRECT_HOME_DRIVE", "FreeRDP_RedirectHomeDrive"),
    ("KEY_REDIRECT_PRINTERS", "FreeRDP_RedirectPrinters"),
    ("KEY_REDIRECT_SMART_CARDS", "FreeRDP_RedirectSmartCards"),
    ("KEY_REDIRECT_SERIAL_PORTS", "FreeRDP_RedirectSerialPorts"),
    (
        "KEY_REDIRECT_PARALLEL_PORTS",
        "FreeRDP_RedirectParallelPorts",
    ),
    ("KEY_REDIRECT_WEBAUTHN", "FreeRDP_RedirectWebAuthN"),
    ("KEY_MULTI_TOUCH_INPUT", "FreeRDP_MultiTouchInput"),
    ("KEY_DESKTOP_SCALE_FACTOR", "FreeRDP_DesktopScaleFactor"),
    ("KEY_DEVICE_SCALE_FACTOR", "FreeRDP_DeviceScaleFactor"),
    ("KEY_SUPPORT_HEARTBEAT_PDU", "FreeRDP_SupportHeartbeatPdu"),
    (
        "KEY_SUPPORT_MULTITRANSPORT",
        "FreeRDP_SupportMultitransport",
    ),
    ("KEY_NETWORK_AUTO_DETECT", "FreeRDP_NetworkAutoDetect"),
    // RD Gateway (slice 6d)
    ("KEY_GATEWAY_HOSTNAME", "FreeRDP_GatewayHostname"),
    ("KEY_GATEWAY_PORT", "FreeRDP_GatewayPort"),
    ("KEY_GATEWAY_USERNAME", "FreeRDP_GatewayUsername"),
    ("KEY_GATEWAY_DOMAIN", "FreeRDP_GatewayDomain"),
    ("KEY_GATEWAY_PASSWORD", "FreeRDP_GatewayPassword"),
    (
        "KEY_GATEWAY_USE_SAME_CREDENTIALS",
        "FreeRDP_GatewayUseSameCredentials",
    ),
    ("KEY_GATEWAY_HTTP_TRANSPORT", "FreeRDP_GatewayHttpTransport"),
    ("KEY_GATEWAY_RPC_TRANSPORT", "FreeRDP_GatewayRpcTransport"),
    ("KEY_GATEWAY_UDP_TRANSPORT", "FreeRDP_GatewayUdpTransport"),
    (
        "KEY_GATEWAY_HTTP_USE_WEBSOCKETS",
        "FreeRDP_GatewayHttpUseWebsockets",
    ),
    (
        "KEY_GATEWAY_HTTP_EXT_AUTH_SSPI_NTLM",
        "FreeRDP_GatewayHttpExtAuthSspiNtlm",
    ),
    ("KEY_GATEWAY_ARM_TRANSPORT", "FreeRDP_GatewayArmTransport"),
    ("KEY_GATEWAY_ENABLED", "FreeRDP_GatewayEnabled"),
    ("KEY_GATEWAY_BYPASS_LOCAL", "FreeRDP_GatewayBypassLocal"),
    ("TSC_PROXY_MODE_DIRECT", "TSC_PROXY_MODE_DIRECT"),
    ("VERIFY_CERT_FLAG_GATEWAY", "VERIFY_CERT_FLAG_GATEWAY"),
    ("GW_AUTH_HTTP", "GW_AUTH_HTTP"),
    ("GW_AUTH_RDG", "GW_AUTH_RDG"),
    ("GW_AUTH_RPC", "GW_AUTH_RPC"),
    // Link profiles (slice 6d)
    ("KEY_CONNECTION_TYPE", "FreeRDP_ConnectionType"),
    ("CONNECTION_TYPE_MODEM", "CONNECTION_TYPE_MODEM"),
    ("KEY_DISABLE_WALLPAPER", "FreeRDP_DisableWallpaper"),
    ("KEY_ALLOW_FONT_SMOOTHING", "FreeRDP_AllowFontSmoothing"),
    (
        "KEY_ALLOW_DESKTOP_COMPOSITION",
        "FreeRDP_AllowDesktopComposition",
    ),
    (
        "KEY_DISABLE_FULL_WINDOW_DRAG",
        "FreeRDP_DisableFullWindowDrag",
    ),
    ("KEY_DISABLE_MENU_ANIMS", "FreeRDP_DisableMenuAnims"),
    ("KEY_DISABLE_THEMES", "FreeRDP_DisableThemes"),
    ("KEY_TCP_ACK_TIMEOUT", "FreeRDP_TcpAckTimeout"),
    (
        "KEY_GATEWAY_RESPONSE_TIMEOUT",
        "FreeRDP_GatewayResponseTimeout",
    ),
    ("KEY_DISABLE_CURSOR_SHADOW", "FreeRDP_DisableCursorShadow"),
    (
        "KEY_DISABLE_CURSOR_BLINKING",
        "FreeRDP_DisableCursorBlinking",
    ),
    ("KEY_GFX_SMALL_CACHE", "FreeRDP_GfxSmallCache"),
    (
        "KEY_BITMAP_CACHE_PERSIST_ENABLED",
        "FreeRDP_BitmapCachePersistEnabled",
    ),
    ("KEY_COMPRESSION_ENABLED", "FreeRDP_CompressionEnabled"),
    ("KEY_PERFORMANCE_FLAGS", "FreeRDP_PerformanceFlags"),
    // pixel format, digests, waits, input flags
    ("PIXEL_FORMAT_BGRA32", "PIXEL_FORMAT_BGRA32"),
    ("WINPR_MD_SHA256", "WINPR_MD_SHA256"),
    ("WAIT_FAILED", "WAIT_FAILED"),
    ("PTR_FLAGS_MOVE", "PTR_FLAGS_MOVE"),
    ("PTR_FLAGS_DOWN", "PTR_FLAGS_DOWN"),
    ("PTR_FLAGS_BUTTON1", "PTR_FLAGS_BUTTON1"),
    ("KBD_FLAGS_RELEASE", "KBD_FLAGS_RELEASE"),
    ("KBDEXT", "KBDEXT"),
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
    ("ERR_ACCESS_DENIED", "FREERDP_ERROR_CONNECT_ACCESS_DENIED"),
    (
        "ERR_SERVER_DENIED_CONNECTION",
        "FREERDP_ERROR_SERVER_DENIED_CONNECTION",
    ),
];

fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rerun-if-env-changed=FREERDP_PREFIX");
    let Some(p) = prefix() else {
        // The stub: no FreeRDP, nothing to link.
        return;
    };
    println!("cargo:rustc-cfg=freerdp");
    let real = |s: &str| fs::canonicalize(s).unwrap_or_else(|_| PathBuf::from(s));
    let found = pkg_config(&p, "--variable=prefix");
    assert!(
        found.first().map(|f| real(f)) == Some(real(&p)),
        "FREERDP_PREFIX is {p}, but pkg-config found freerdp3 in {found:?}"
    );
    // The folder that the helper's Seatbelt profile lets it read FreeRDP and
    // OpenSSL from when it runs outside an app bundle: tests and development
    // (@LIBROOT@ in helper.sb, src/sandbox.rs). Fixed at build time, so no
    // argument at run time can widen it. Inside the bundle the profile names
    // Contents/Frameworks instead.
    let lib = real(&format!("{p}/lib"));
    let lib = lib
        .to_str()
        .expect("FREERDP_PREFIX is not UTF-8")
        .to_string();
    assert!(
        lib.starts_with('/') && !lib.contains('"') && !lib.contains('\\'),
        "FREERDP_PREFIX must be an absolute path without quotes or backslashes"
    );
    println!("cargo:rustc-env=LEYLINE_RDP_PREFIX_LIB={lib}");
    let out = PathBuf::from(env::var("OUT_DIR").unwrap());
    let cflags = pkg_config(&p, "--cflags");

    let mut c = String::from(
        "#include <stddef.h>\n#include <stdio.h>\n#include <freerdp/freerdp.h>\n\
         #include <freerdp/gdi/gdi.h>\n#include <freerdp/update.h>\n\
         #include <freerdp/transport_io.h>\n#include <freerdp/error.h>\n\
         #include <freerdp/input.h>\n#include <freerdp/version.h>\n#include <winpr/crypto.h>\n#include <winpr/synch.h>\n\
         #include <freerdp/event.h>\n#include <freerdp/session.h>\n#include <freerdp/scancode.h>\n\
         #include <freerdp/client/cliprdr.h>\n#include <freerdp/client/disp.h>\n\
         #include <freerdp/client/rdpdr.h>\n#include <freerdp/channels/disp.h>\n\
         #include <freerdp/channels/rdpdr.h>\n#include <winpr/stream.h>\n\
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

    for flag in pkg_config(&p, "--libs") {
        if let Some(dir) = flag.strip_prefix("-L") {
            println!("cargo:rustc-link-search=native={dir}");
            // The prefix's libraries at run time, for tests and development.
            // platform/macos/run.sh replaces this rpath with
            // @executable_path/../Frameworks when it copies the helper into
            // the app bundle.
            println!("cargo:rustc-link-arg=-Wl,-rpath,{dir}");
        } else if let Some(lib) = flag.strip_prefix("-l") {
            println!("cargo:rustc-link-lib=dylib={lib}");
        }
    }
    println!("cargo:rustc-link-lib=framework=IOSurface");
    println!("cargo:rustc-link-lib=framework=CoreFoundation");
}
