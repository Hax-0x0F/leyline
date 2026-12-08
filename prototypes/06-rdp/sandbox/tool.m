// The helper as a plain executable that the app starts with posix_spawn,
// as the prototype does today. Option A applies a Seatbelt profile with
// sandbox_init (--seatbelt); option C relies on the App Sandbox entitlement
// in its signature. fd 3 is the connected TCP socket, fd 4 the Unix socket
// for descriptors. The app registers two Mach ports before the spawn: the
// IOSurface's port and a send right to its own port.
#import "probes.h"
#include <IOSurface/IOSurfaceRef.h>

extern int sandbox_init(const char *profile, uint64_t flags, char **errorbuf);

static const char *arg(int argc, char **argv, const char *name) {
    for (int i = 1; i + 1 < argc; i++)
        if (strcmp(argv[i], name) == 0) return argv[i + 1];
    return NULL;
}

static NSData *unhex(const char *h) {
    if (!h) return nil;
    NSMutableData *d = [NSMutableData data];
    for (size_t i = 0; h[i] && h[i + 1]; i += 2) {
        unsigned v;
        sscanf(h + i, "%2x", &v);
        uint8_t b = (uint8_t)v;
        [d appendBytes:&b length:1];
    }
    return d;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        const char *profile = arg(argc, argv, "--seatbelt");
        // Seatbelt matches real paths: $TMPDIR is under /var, a link to /private/var.
        const char *dir_arg = arg(argc, argv, "--dir");
        char dir_real[PATH_MAX];
        const char *dir = dir_arg && realpath(dir_arg, dir_real) ? dir_real : dir_arg;
        if (profile) {
            // Option A, as rdp-helper's sandbox.rs: fill in the folders and
            // apply the profile before anything else.
            NSString *t = [NSString stringWithContentsOfFile:@(profile) encoding:NSUTF8StringEncoding error:nil];
            NSString *exe = [[NSBundle mainBundle].executablePath stringByResolvingSymlinksInPath];
            t = [t stringByReplacingOccurrencesOfString:@"@DIR@" withString:@(dir)];
            t = [t stringByReplacingOccurrencesOfString:@"@EXEDIR@" withString:exe.stringByDeletingLastPathComponent];
            t = [t stringByReplacingOccurrencesOfString:@"@LIBROOT@" withString:@(arg(argc, argv, "--libroot"))];
            char *e = NULL;
            if (!t || sandbox_init(t.UTF8String, 0, &e) != 0) {
                printf("error sandbox_init: %s\n", e ? e : "no profile");
                return 2;
            }
            printf("probe seatbelt-applied allowed sandbox_init with %s\n", profile);
        }

        spike_in in = {.tcp_fd = 3, .unix_fd = 4, .app_port = MACH_PORT_NULL};
        in.listen_port = atoi(arg(argc, argv, "--listen-port") ?: "0");
        in.bundle = arg(argc, argv, "--bundle");
        in.home_dir = arg(argc, argv, "--home-dir");
        in.home_file = arg(argc, argv, "--home-file");
        in.own_dir = dir;
        in.share_ext = arg(argc, argv, "--share-ext");
        in.ext_token = arg(argc, argv, "--ext-token");
        in.share_bm = arg(argc, argv, "--share-bm");
        in.bookmark = unhex(arg(argc, argv, "--bookmark-hex"));
        in.sps = unhex(arg(argc, argv, "--sps-hex"));
        in.pps = unhex(arg(argc, argv, "--pps-hex"));
        in.frame = unhex(arg(argc, argv, "--frame-hex"));

        mach_port_array_t ports = NULL;
        mach_msg_type_number_t n = 0;
        kern_return_t kr = mach_ports_lookup(mach_task_self(), &ports, &n);
        printf("probe mach-ports-lookup %s mach_ports_lookup %d, %u ports\n", kr == KERN_SUCCESS ? "allowed" : "denied", kr, n);
        if (kr == KERN_SUCCESS && n >= 2) {
            if (ports[0] != MACH_PORT_NULL) in.surface = IOSurfaceLookupFromMachPort(ports[0]);
            in.app_port = ports[1];
        }
        fputs(spike_run_probes(&in).UTF8String, stdout);
        fflush(stdout);
    }
    return 0;
}
