// The helper as an XPC service inside the app bundle (option B), with its
// own App Sandbox entitlement and no network entitlement. Everything that
// the plain executable inherits arrives here in one message: descriptors
// with xpc_fd_create, the IOSurface with IOSurfaceCreateXPCObject, the
// app's port with xpc_dictionary_set_mach_send.
#import "probes.h"
#include <xpc/xpc.h>

static void on_message(xpc_connection_t peer, xpc_object_t msg) {
    const char *cmd = xpc_dictionary_get_string(msg, "cmd");
    xpc_object_t reply = xpc_dictionary_create_reply(msg);
    if (cmd && strcmp(cmd, "crash") == 0) abort();
    if (cmd && strcmp(cmd, "pid") == 0) {
        xpc_dictionary_set_int64(reply, "pid", getpid());
    } else if (cmd && strcmp(cmd, "probe") == 0) {
        @autoreleasepool {
            spike_in in = {0};
            in.tcp_fd = xpc_dictionary_dup_fd(msg, "tcp");
            in.unix_fd = xpc_dictionary_dup_fd(msg, "unix");
            xpc_object_t s = xpc_dictionary_get_value(msg, "surface");
            in.surface = s ? IOSurfaceLookupFromXPCObject(s) : NULL;
            in.app_port = xpc_dictionary_copy_mach_send(msg, "port");
            in.listen_port = (int)xpc_dictionary_get_int64(msg, "listen_port");
            in.bundle = xpc_dictionary_get_string(msg, "bundle");
            in.home_dir = xpc_dictionary_get_string(msg, "home_dir");
            in.home_file = xpc_dictionary_get_string(msg, "home_file");
            in.share_ext = xpc_dictionary_get_string(msg, "share_ext");
            in.ext_token = xpc_dictionary_get_string(msg, "ext_token");
            in.share_bm = xpc_dictionary_get_string(msg, "share_bm");
            size_t len = 0;
            const void *bm = xpc_dictionary_get_data(msg, "bookmark", &len);
            in.bookmark = bm ? [NSData dataWithBytes:bm length:len] : nil;
            const void *v = xpc_dictionary_get_data(msg, "sps", &len);
            in.sps = v ? [NSData dataWithBytes:v length:len] : nil;
            v = xpc_dictionary_get_data(msg, "pps", &len);
            in.pps = v ? [NSData dataWithBytes:v length:len] : nil;
            v = xpc_dictionary_get_data(msg, "frame", &len);
            in.frame = v ? [NSData dataWithBytes:v length:len] : nil;
            NSString *r = spike_run_probes(&in);
            xpc_dictionary_set_string(reply, "report", r.UTF8String);
            xpc_dictionary_set_int64(reply, "pid", getpid());
        }
    }
    xpc_connection_send_message(peer, reply);
}

static void on_peer(xpc_connection_t peer) {
    xpc_connection_set_event_handler(peer, ^(xpc_object_t ev) {
        if (xpc_get_type(ev) == XPC_TYPE_DICTIONARY) on_message(peer, ev);
    });
    xpc_connection_resume(peer);
}

int main(void) {
    xpc_main(on_peer);
}
