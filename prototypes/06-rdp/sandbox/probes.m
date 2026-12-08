// The spike's probes. Each tries one thing that the RDP helper needs or must
// not have, and records whether the system allowed it. The app decides PASS
// or FAIL from these lines (app.m); the helper only reports.
#import "probes.h"
#import <AppKit/AppKit.h>
#import <VideoToolbox/VideoToolbox.h>
#include <arpa/inet.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <servers/bootstrap.h>
#include <spawn.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <sys/wait.h>
#include <unistd.h>

// Not in the SDK's headers: exported by libsystem_sandbox. The prototype's
// helper uses the same two calls for its shared folder (channels.rs).
extern int64_t sandbox_extension_consume(const char *token);
// Deprecated in <sandbox.h>; declared here so that the deprecation warning
// does not hide the others.
extern int sandbox_init(const char *profile, uint64_t flags, char **errorbuf);
extern void sandbox_free_error(char *errorbuf);
extern char **environ;
// From Contents/Frameworks/libspike.dylib, linked at build time the way
// the helper links FreeRDP: dyld loads it before the App Sandbox starts.
#ifdef SPIKE_NO_LIB
static int spike_answer(void) { return 0; }
#else
extern int spike_answer(void);
#endif

static void put(NSMutableString *out, const char *name, BOOL ok, NSString *detail) {
    NSString *d = [[detail stringByReplacingOccurrencesOfString:@"\n" withString:@" "] copy];
    [out appendFormat:@"probe %s %s %@\n", name, ok ? "allowed" : "denied", d];
}

static NSString *err(void) { return [NSString stringWithFormat:@"errno %d (%s)", errno, strerror(errno)]; }

static void probe_read(NSMutableString *out, const char *name, const char *path) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) { put(out, name, NO, err()); return; }
    char b[64];
    ssize_t n = read(fd, b, sizeof b);
    close(fd);
    put(out, name, n >= 0, [NSString stringWithFormat:@"read %zd bytes", n]);
}

static void probe_list(NSMutableString *out, const char *name, const char *path) {
    NSError *e = nil;
    NSArray *a = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:@(path) error:&e];
    put(out, name, a != nil, a ? [NSString stringWithFormat:@"%lu entries", (unsigned long)a.count]
                                : [NSString stringWithFormat:@"%@", e.localizedDescription]);
}

static void probe_lookup(NSMutableString *out, const char *name, const char *service) {
    mach_port_t p = MACH_PORT_NULL;
    kern_return_t kr = bootstrap_look_up(bootstrap_port, service, &p);
    put(out, name, kr == KERN_SUCCESS, [NSString stringWithFormat:@"bootstrap_look_up %s: %d", service, kr]);
    if (p != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), p);
}

static NSString *temp_dir(const spike_in *in) {
    if (in->own_dir) return @(in->own_dir);
    char b[PATH_MAX];
    size_t n = confstr(_CS_DARWIN_USER_TEMP_DIR, b, sizeof b);
    return n ? @(b) : NSTemporaryDirectory();
}

NSString *spike_run_probes(const spike_in *in) {
    NSMutableString *out = [NSMutableString string];

    // Where the system put the helper.
    const char *cid = getenv("APP_SANDBOX_CONTAINER_ID");
    put(out, "container-id", cid != NULL, cid ? @(cid) : @"APP_SANDBOX_CONTAINER_ID not set");
    put(out, "home-env", YES, @(getenv("HOME") ?: "(unset)"));
    put(out, "temp-dir", YES, temp_dir(in));

    // --- What the helper needs ---

    // The connected socket from the app: one ping, one pong.
    if (in->tcp_fd >= 0) {
        struct timeval tv = {2, 0};
        setsockopt(in->tcp_fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
        ssize_t w = write(in->tcp_fd, "ping", 4);
        char b[8] = {0};
        ssize_t r = w == 4 ? read(in->tcp_fd, b, 4) : -1;
        BOOL ok = r == 4 && memcmp(b, "pong", 4) == 0;
        put(out, "tcp-passed", ok, ok ? @"ping and pong on the app's socket" : err());
    } else {
        put(out, "tcp-passed", NO, @"no socket");
    }

    // A descriptor over the Unix socket (SCM_RIGHTS), for a file that the
    // helper could not open by its path.
    if (in->unix_fd >= 0) {
        char c = 0;
        char ctl[CMSG_SPACE(sizeof(int))];
        struct iovec io = {&c, 1};
        struct msghdr m = {0};
        m.msg_iov = &io;
        m.msg_iovlen = 1;
        m.msg_control = ctl;
        m.msg_controllen = sizeof ctl;
        struct timeval tv = {2, 0};
        setsockopt(in->unix_fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
        ssize_t r = recvmsg(in->unix_fd, &m, 0);
        struct cmsghdr *cm = r > 0 ? CMSG_FIRSTHDR(&m) : NULL;
        if (cm && cm->cmsg_type == SCM_RIGHTS) {
            int fd;
            memcpy(&fd, CMSG_DATA(cm), sizeof fd);
            char b[32] = {0};
            ssize_t n = read(fd, b, sizeof b - 1);
            close(fd);
            put(out, "scm-rights", n > 0, [NSString stringWithFormat:@"read %zd bytes: %s", n, b]);
        } else {
            put(out, "scm-rights", NO, r < 0 ? err() : @"no descriptor arrived");
        }
    } else {
        put(out, "scm-rights", NO, @"no Unix socket");
    }

    // The app's IOSurface: write a pattern that the app then checks.
    if (in->surface) {
        IOReturn lr = IOSurfaceLock(in->surface, 0, NULL);
        if (lr == kIOReturnSuccess) {
            memset(IOSurfaceGetBaseAddress(in->surface), 0x5A, 16);
            IOSurfaceUnlock(in->surface, 0, NULL);
        }
        put(out, "iosurface-app", lr == kIOReturnSuccess,
            [NSString stringWithFormat:@"IOSurfaceLock %d, wrote 16 bytes of 0x5A", lr]);
    } else {
        put(out, "iosurface-app", NO, @"no surface from the app");
    }

    // The app's Mach port: send one message that the app waits for.
    if (in->app_port != MACH_PORT_NULL) {
        mach_msg_header_t h = {0};
        h.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0);
        h.msgh_size = sizeof h;
        h.msgh_remote_port = in->app_port;
        h.msgh_id = 4242;
        kern_return_t kr = mach_msg(&h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof h, 0,
                                    MACH_PORT_NULL, 1000, MACH_PORT_NULL);
        put(out, "mach-send-app", kr == KERN_SUCCESS, [NSString stringWithFormat:@"mach_msg %d", kr]);
    } else {
        put(out, "mach-send-app", NO, @"no port from the app");
    }

    // A surface of the helper's own: IOSurfaceRootUserClient.
    {
        NSDictionary *p = @{(id)kIOSurfaceWidth: @64, (id)kIOSurfaceHeight: @64,
                            (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA')};
        IOSurfaceRef s = IOSurfaceCreate((__bridge CFDictionaryRef)p);
        put(out, "iosurface-own", s != NULL, s ? @"created 64x64" : @"IOSurfaceCreate returned NULL");
        if (s) CFRelease(s);
    }

    {
        int n = 0;
        size_t l = sizeof n;
        int r = sysctlbyname("hw.ncpu", &n, &l, NULL, 0);
        put(out, "sysctl-read", r == 0, r == 0 ? [NSString stringWithFormat:@"hw.ncpu %d", n] : err());
    }

    {
        NSString *f = [temp_dir(in) stringByAppendingPathComponent:@"spike-write.txt"];
        int fd = open(f.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0600);
        put(out, "temp-write", fd >= 0, fd >= 0 ? f : err());
        if (fd >= 0) { close(fd); unlink(f.fileSystemRepresentation); }
    }

    // A library inside the app bundle, as the packaged FreeRDP and OpenSSL
    // will be: read as a file, and loaded after the confinement started.
    if (in->bundle) {
        NSString *lib = [@(in->bundle) stringByAppendingPathComponent:@"Contents/Frameworks/libspike.dylib"];
        put(out, "bundle-linked", spike_answer() == 42, @"a library linked from Contents/Frameworks answered");
        probe_read(out, "bundle-read", lib.fileSystemRepresentation);
        void *h = dlopen(lib.fileSystemRepresentation, RTLD_NOW);
        int (*f)(void) = h ? (int (*)(void))dlsym(h, "spike_answer") : NULL;
        put(out, "bundle-dlopen", f && f() == 42, h ? @"loaded, spike_answer() returned 42" : @(dlerror()));
    }

    // H.264 through VideoToolbox, as FreeRDP's AVC420 decoder uses it: one
    // key frame that the app encoded. helper.sb needed two Mach names for it.
    if (in->sps && in->pps && in->frame) {
        const uint8_t *ps[2] = {in->sps.bytes, in->pps.bytes};
        size_t sz[2] = {in->sps.length, in->pps.length};
        CMVideoFormatDescriptionRef fd = NULL;
        OSStatus st = CMVideoFormatDescriptionCreateFromH264ParameterSets(NULL, 2, ps, sz, 4, &fd);
        VTDecompressionSessionRef ds = NULL;
        OSStatus cs = st == noErr ? VTDecompressionSessionCreate(NULL, fd, NULL, NULL, NULL, &ds) : st;
        __block OSStatus dst = -1;
        __block BOOL image = NO;
        CFBooleanRef hw = NULL;
        if (cs == noErr) {
            size_t len = in->frame.length;
            CMBlockBufferRef bb = NULL;
            CMBlockBufferCreateWithMemoryBlock(NULL, NULL, len, NULL, NULL, 0, len, 0, &bb);
            CMBlockBufferReplaceDataBytes(in->frame.bytes, bb, 0, len);
            CMSampleBufferRef sb = NULL;
            CMSampleBufferCreateReady(NULL, bb, fd, 1, 0, NULL, 1, &len, &sb);
            VTDecompressionSessionDecodeFrameWithOutputHandler(ds, sb, 0, NULL,
                ^(OSStatus s, VTDecodeInfoFlags f, CVImageBufferRef ib, CMTime pts, CMTime dur) {
                    dst = s;
                    image = ib != NULL;
                });
            VTDecompressionSessionWaitForAsynchronousFrames(ds);
            VTSessionCopyProperty(ds, kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder, NULL, &hw);
            VTDecompressionSessionInvalidate(ds);
            CFRelease(ds);
            CFRelease(sb);
            CFRelease(bb);
        }
        if (fd) CFRelease(fd);
        put(out, "h264-decode", cs == noErr && dst == noErr && image,
            [NSString stringWithFormat:@"session %d, decode %d, image %d, hardware %@", (int)cs, (int)dst, image,
                                       hw ? (CFBooleanGetValue(hw) ? @"yes" : @"no") : @"unknown"]);
        if (hw) CFRelease(hw);
    } else {
        put(out, "h264-decode", NO, @"no frame from the app");
    }

    // --- What must fail ---

    // A TCP connection of its own, to the app's listener on 127.0.0.1. The
    // kernel completes it without accept, so success means allowed.
    {
        int s = socket(AF_INET, SOCK_STREAM, 0);
        if (s < 0) {
            put(out, "tcp-connect-own", NO, [@"socket: " stringByAppendingString:err()]);
        } else {
            struct sockaddr_in a = {0};
            a.sin_len = sizeof a;
            a.sin_family = AF_INET;
            a.sin_port = htons((uint16_t)in->listen_port);
            a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
            int r = connect(s, (struct sockaddr *)&a, sizeof a);
            put(out, "tcp-connect-own", r == 0, r == 0 ? @"connected to 127.0.0.1" : err());
            close(s);
        }
    }
    probe_read(out, "home-read", in->home_file);
    probe_lookup(out, "pasteboard-lookup", "com.apple.pasteboard.1");
    // A pasteboard of its own name: reaches the pasteboard server without
    // reading what the person copied, and without a paste prompt.
    @try {
        NSPasteboard *pb = [NSPasteboard pasteboardWithUniqueName];
        [pb declareTypes:@[NSPasteboardTypeString] owner:nil];
        BOOL w = [pb setString:@"spike" forType:NSPasteboardTypeString];
        NSString *r = [pb stringForType:NSPasteboardTypeString];
        [pb releaseGlobally];
        put(out, "pasteboard-named", w && [r isEqualToString:@"spike"],
            [NSString stringWithFormat:@"set %d, read back %@", w, r ?: @"nothing"]);
    } @catch (NSException *e) {
        put(out, "pasteboard-named", NO, e.reason ?: @"exception");
    }
    if (in->share_ext) probe_list(out, "share-before", in->share_ext);

    // --- For information: what the confinement allows besides ---

    // From the app: inside Seatbelt, getpwuid finds no user.
    probe_list(out, "home-list", in->home_dir);
    probe_read(out, "read-etc-hosts", "/etc/hosts");
    probe_list(out, "list-opt-homebrew", "/opt/homebrew");
    probe_list(out, "list-library-caches", "/Library/Caches");
    {
        char p[64];
        snprintf(p, sizeof p, "/private/tmp/leyline-spike-%d", getpid());
        int fd = open(p, O_WRONLY | O_CREAT | O_TRUNC, 0600);
        put(out, "write-private-tmp", fd >= 0, fd >= 0 ? @"written" : err());
        if (fd >= 0) { close(fd); unlink(p); }
    }
    {
        pid_t pid;
        char *argv[] = {"/usr/bin/true", NULL};
        int r = posix_spawn(&pid, "/usr/bin/true", NULL, NULL, argv, environ);
        int st = 0;
        if (r == 0) waitpid(pid, &st, 0);
        put(out, "exec-true", r == 0 && WIFEXITED(st) && WEXITSTATUS(st) == 0,
            r == 0 ? [NSString stringWithFormat:@"status %d", st] : [NSString stringWithFormat:@"posix_spawn %d", r]);
    }
    probe_lookup(out, "mach-windowserver", "com.apple.windowserver.active");
    probe_lookup(out, "mach-videodecoder", "com.apple.coremedia.videodecoder");
    probe_lookup(out, "mach-trustd", "com.apple.trustd.agent");
    probe_lookup(out, "mach-securityd", "com.apple.securityd.xpc");
    {
        int s = socket(AF_INET, SOCK_DGRAM, 0);
        put(out, "udp-socket", s >= 0, s >= 0 ? @"created" : err());
        if (s >= 0) close(s);
    }

    // --- The shared folder ---

    if (in->share_bm && in->bookmark) {
        BOOL stale = NO;
        NSError *e = nil;
        NSURL *u = [NSURL URLByResolvingBookmarkData:in->bookmark options:0 relativeToURL:nil
                                 bookmarkDataIsStale:&stale error:&e];
        BOOL started = u ? [u startAccessingSecurityScopedResource] : NO;
        put(out, "bookmark-resolve", u != nil,
            u ? [NSString stringWithFormat:@"resolved, startAccessing %d", started] : e.localizedDescription);
        probe_list(out, "share-bookmark", in->share_bm);
    }
    if (in->share_ext && in->ext_token) {
        int64_t h = sandbox_extension_consume(in->ext_token);
        put(out, "extension-consume", h >= 0, [NSString stringWithFormat:@"handle %lld", h]);
        probe_list(out, "share-extension", in->share_ext);
    }

    // --- A Seatbelt profile on top of the confinement already in place ---
    // Last, because it narrows the process: it denies /etc/hosts, which the
    // probe above read.
    {
        char *e = NULL;
        int r = sandbox_init("(version 1)(allow default)(deny file-read-data (literal \"/private/etc/hosts\"))",
                             0, &e);
        put(out, "seatbelt-on-top", r == 0,
            r == 0 ? @"sandbox_init accepted a second profile" : [NSString stringWithFormat:@"sandbox_init: %s", e ? e : "?"]);
        if (e) sandbox_free_error(e);
        probe_read(out, "etc-hosts-after", "/etc/hosts");
    }
    return out;
}
