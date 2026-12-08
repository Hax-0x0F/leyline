// The spike's app: unsandboxed, with Hardened Runtime, as Leyline is
// (ADR 0007). It prepares what the RDP app prepares for its helper (a
// connected socket, a descriptor over a Unix socket, an IOSurface, a Mach
// port, a shared folder), starts the helper in one of three ways, and turns
// the helper's probe lines into PASS, FAIL or INFO.
//
//   spike-app spawn <name> <tool> --work DIR [--ext-class C] [--expect-crash] [tool args]
//   spike-app xpc --work DIR
#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <IOSurface/IOSurface.h>
#import <VideoToolbox/VideoToolbox.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <spawn.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <xpc/xpc.h>

// Not in the SDK's headers: exported by libsystem_sandbox.
extern char *sandbox_extension_issue_file(const char *extension_class, const char *path, uint32_t flags);
extern char **environ;

static const char *SERVICE = "com.example.leyline.spike.helper";
static int failures = 0;
// Whether this login session reaches the pasteboard at all. A process
// started outside the GUI session (over SSH, or under a terminal server
// that was) finds no pasteboard server, sandboxed or not.
static BOOL pasteboard_reachable = NO;

static void check_pasteboard(void) {
    NSPasteboard *p = [NSPasteboard pasteboardWithUniqueName];
    [p declareTypes:@[NSPasteboardTypeString] owner:nil];
    pasteboard_reachable = [p setString:@"spike" forType:NSPasteboardTypeString] &&
                           [[p stringForType:NSPasteboardTypeString] isEqualToString:@"spike"];
    [p releaseGlobally];
}

// One H.264 key frame from VideoToolbox's encoder, for the helper's decoder.
static void encode_h264(NSData **sps, NSData **pps, NSData **frame) {
    VTCompressionSessionRef cs = NULL;
    if (VTCompressionSessionCreate(NULL, 128, 128, kCMVideoCodecType_H264, NULL, NULL, NULL, NULL, NULL, &cs) != noErr) return;
    CVPixelBufferRef pb = NULL;
    CVPixelBufferCreate(NULL, 128, 128, kCVPixelFormatType_32BGRA, NULL, &pb);
    CVPixelBufferLockBaseAddress(pb, 0);
    memset(CVPixelBufferGetBaseAddress(pb), 0x80, CVPixelBufferGetDataSize(pb));
    CVPixelBufferUnlockBaseAddress(pb, 0);
    __block CMSampleBufferRef out = NULL;
    VTCompressionSessionEncodeFrameWithOutputHandler(cs, pb, CMTimeMake(0, 30), kCMTimeInvalid,
        (__bridge CFDictionaryRef) @{(id)kVTEncodeFrameOptionKey_ForceKeyFrame: @YES}, NULL,
        ^(OSStatus st, VTEncodeInfoFlags f, CMSampleBufferRef sb) {
            if (st == noErr && sb) out = (CMSampleBufferRef)CFRetain(sb);
        });
    VTCompressionSessionCompleteFrames(cs, kCMTimeInvalid);
    if (out) {
        CMFormatDescriptionRef fd = CMSampleBufferGetFormatDescription(out);
        const uint8_t *p;
        size_t n;
        if (CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fd, 0, &p, &n, NULL, NULL) == noErr) *sps = [NSData dataWithBytes:p length:n];
        if (CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fd, 1, &p, &n, NULL, NULL) == noErr) *pps = [NSData dataWithBytes:p length:n];
        CMBlockBufferRef bb = CMSampleBufferGetDataBuffer(out);
        NSMutableData *d = [NSMutableData dataWithLength:CMBlockBufferGetDataLength(bb)];
        CMBlockBufferCopyDataBytes(bb, 0, d.length, d.mutableBytes);
        *frame = d;
        CFRelease(out);
    }
    VTCompressionSessionInvalidate(cs);
    CFRelease(cs);
    CVPixelBufferRelease(pb);
}

typedef struct {
    int listener, listen_port, tcp_app, tcp_helper;
    int unix_app, unix_helper;
    IOSurfaceRef surface;
    mach_port_t port;
    NSString *work, *home_file, *share_ext, *share_bm;
    NSData *bookmark;
    NSData *sps, *pps, *frame;
    char *ext_token;
} setup_t;

static void verdict(const char *kind, NSString *name, NSString *what, NSString *detail) {
    if (strcmp(kind, "FAIL") == 0) failures++;
    printf("%s %s %s: %s\n", kind, name.UTF8String, what.UTF8String, detail.UTF8String);
}

static setup_t prepare(NSString *work, const char *ext_class) {
    setup_t s = {0};
    s.work = work;
    s.home_file = [work stringByAppendingPathComponent:@"home-file.txt"];
    s.share_ext = [work stringByAppendingPathComponent:@"share-ext"];
    s.share_bm = [work stringByAppendingPathComponent:@"share-bm"];

    // A listener on 127.0.0.1 and one connection to it, which the helper
    // gets. The app answers its ping.
    s.listener = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = {.sin_len = sizeof a, .sin_family = AF_INET};
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    bind(s.listener, (struct sockaddr *)&a, sizeof a);
    listen(s.listener, 4);
    socklen_t al = sizeof a;
    getsockname(s.listener, (struct sockaddr *)&a, &al);
    s.listen_port = ntohs(a.sin_port);
    s.tcp_helper = socket(AF_INET, SOCK_STREAM, 0);
    connect(s.tcp_helper, (struct sockaddr *)&a, sizeof a);
    s.tcp_app = accept(s.listener, NULL, NULL);
    int fd = s.tcp_app;
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        char b[4];
        if (read(fd, b, 4) == 4 && memcmp(b, "ping", 4) == 0) write(fd, "pong", 4);
    });

    // A descriptor, sent before the helper starts: the socket buffers it.
    int sv[2];
    socketpair(AF_UNIX, SOCK_STREAM, 0, sv);
    s.unix_app = sv[0];
    s.unix_helper = sv[1];
    int file = open([work stringByAppendingPathComponent:@"passed.txt"].fileSystemRepresentation, O_RDONLY);
    char c = 'x', ctl[CMSG_SPACE(sizeof(int))];
    struct iovec io = {&c, 1};
    struct msghdr m = {.msg_iov = &io, .msg_iovlen = 1, .msg_control = ctl, .msg_controllen = sizeof ctl};
    struct cmsghdr *cm = CMSG_FIRSTHDR(&m);
    cm->cmsg_level = SOL_SOCKET;
    cm->cmsg_type = SCM_RIGHTS;
    cm->cmsg_len = CMSG_LEN(sizeof(int));
    memcpy(CMSG_DATA(cm), &file, sizeof file);
    sendmsg(s.unix_app, &m, 0);
    close(file);

    NSDictionary *p = @{(id)kIOSurfaceWidth: @64, (id)kIOSurfaceHeight: @64,
                        (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA')};
    s.surface = IOSurfaceCreate((__bridge CFDictionaryRef)p);
    mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &s.port);
    mach_port_insert_right(mach_task_self(), s.port, s.port, MACH_MSG_TYPE_MAKE_SEND);

    s.bookmark = [[NSURL fileURLWithPath:s.share_bm] bookmarkDataWithOptions:0
                                       includingResourceValuesForKeys:nil relativeToURL:nil error:nil];
    NSData *sps = nil, *pps = nil, *frame = nil;
    encode_h264(&sps, &pps, &frame);
    s.sps = sps;
    s.pps = pps;
    s.frame = frame;
    s.ext_token = ext_class ? sandbox_extension_issue_file(ext_class, s.share_ext.fileSystemRepresentation, 0) : NULL;
    return s;
}

// What the app itself sees after the helper ran.
static void app_checks(NSString *name, setup_t *s) {
    IOSurfaceLock(s->surface, kIOSurfaceLockReadOnly, NULL);
    const uint8_t *b = IOSurfaceGetBaseAddress(s->surface);
    BOOL ok = YES;
    for (int i = 0; i < 16; i++) ok = ok && b[i] == 0x5A;
    IOSurfaceUnlock(s->surface, kIOSurfaceLockReadOnly, NULL);
    verdict(ok ? "PASS" : "FAIL", name, @"app-sees-surface", ok ? @"the helper's pattern is in the app's surface" : @"pattern missing");

    struct { mach_msg_header_t h; mach_msg_trailer_t t; } r = {0};
    kern_return_t kr = mach_msg(&r.h, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof r, s->port, 1000, MACH_PORT_NULL);
    BOOL got = kr == KERN_SUCCESS && r.h.msgh_id == 4242;
    verdict(got ? "PASS" : "FAIL", name, @"app-gets-mach-msg", [NSString stringWithFormat:@"mach_msg receive %d", kr]);
}

static void judge(NSString *name, NSString *report) {
    NSSet *need = [NSSet setWithArray:@[@"tcp-passed", @"scm-rights", @"iosurface-app", @"mach-send-app",
                                         @"iosurface-own", @"sysctl-read", @"temp-write", @"h264-decode",
                                         @"bundle-linked"]];
    NSSet *mustFail = [NSSet setWithArray:@[@"tcp-connect-own", @"home-read", @"pasteboard-lookup",
                                             @"pasteboard-named", @"share-before"]];
    for (NSString *line in [report componentsSeparatedByString:@"\n"]) {
        NSArray *w = [line componentsSeparatedByString:@" "];
        if (w.count < 3 || ![w[0] isEqualToString:@"probe"]) {
            if (line.length) verdict("INFO", name, @"output", line);
            continue;
        }
        NSString *probe = w[1];
        BOOL allowed = [w[2] isEqualToString:@"allowed"];
        NSString *detail = [NSString stringWithFormat:@"%@, %@", w[2],
                                     [[w subarrayWithRange:NSMakeRange(3, w.count - 3)] componentsJoinedByString:@" "]];
        if ([probe hasPrefix:@"pasteboard-"] && !pasteboard_reachable)
            verdict("INFO", name, probe, [detail stringByAppendingString:
                @"; not judged: the app itself reaches no pasteboard in this session (needs a GUI login)"]);
        else if ([need containsObject:probe]) verdict(allowed ? "PASS" : "FAIL", name, probe, detail);
        else if ([mustFail containsObject:probe]) verdict(allowed ? "FAIL" : "PASS", name, probe, detail);
        else verdict("INFO", name, probe, detail);
    }
}

static NSString *hex(NSData *d) {
    NSMutableString *h = [NSMutableString string];
    const uint8_t *b = d.bytes;
    for (NSUInteger i = 0; i < d.length; i++) [h appendFormat:@"%02x", b[i]];
    return h;
}

static int run_spawn(int argc, char **argv, NSString *work) {
    NSString *name = @(argv[2]);
    const char *tool = argv[3];
    const char *ext_class = "com.apple.app-sandbox.read-write";
    BOOL expect_crash = NO;
    NSMutableArray *extra = [NSMutableArray array];
    for (int i = 4; i < argc; i++) {
        if (!strcmp(argv[i], "--work")) { i++; continue; }
        if (!strcmp(argv[i], "--ext-class") && i + 1 < argc) { ext_class = argv[++i]; continue; }
        if (!strcmp(argv[i], "--expect-crash")) { expect_crash = YES; continue; }
        [extra addObject:@(argv[i])];
    }
    setup_t s = prepare(work, ext_class);
    mach_port_t ports[2] = {IOSurfaceCreateMachPort(s.surface), s.port};
    mach_ports_register(mach_task_self(), ports, 2);

    NSMutableArray *args = [NSMutableArray arrayWithObjects:@(tool),
        @"--listen-port", [NSString stringWithFormat:@"%d", s.listen_port], @"--bundle", [NSBundle mainBundle].bundlePath, @"--home-dir", NSHomeDirectory(), @"--home-file", s.home_file,
        @"--share-bm", s.share_bm, @"--bookmark-hex", hex(s.bookmark), @"--share-ext", s.share_ext,
        @"--sps-hex", hex(s.sps), @"--pps-hex", hex(s.pps), @"--frame-hex", hex(s.frame), nil];
    if (s.ext_token) [args addObjectsFromArray:@[@"--ext-token", @(s.ext_token)]];
    [args addObjectsFromArray:extra];
    char **av = calloc(args.count + 1, sizeof(char *));
    for (NSUInteger i = 0; i < args.count; i++) av[i] = strdup([args[i] UTF8String]);

    int out[2];
    pipe(out);
    posix_spawn_file_actions_t fa;
    posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_addinherit_np(&fa, 0);
    posix_spawn_file_actions_adddup2(&fa, out[1], 1);
    posix_spawn_file_actions_adddup2(&fa, 1, 2);
    posix_spawn_file_actions_adddup2(&fa, s.tcp_helper, 3);
    posix_spawn_file_actions_adddup2(&fa, s.unix_helper, 4);
    posix_spawnattr_t at;
    posix_spawnattr_init(&at);
    posix_spawnattr_setflags(&at, POSIX_SPAWN_CLOEXEC_DEFAULT);
    pid_t pid;
    int r = posix_spawn(&pid, tool, &fa, &at, av, environ);
    mach_port_t none[2] = {MACH_PORT_NULL, MACH_PORT_NULL};
    mach_ports_register(mach_task_self(), none, 2);
    close(out[1]);
    if (r != 0) {
        verdict("FAIL", name, @"launch", [NSString stringWithFormat:@"posix_spawn %d", r]);
        return 1;
    }
    NSData *d = [[[NSFileHandle alloc] initWithFileDescriptor:out[0]] readDataToEndOfFile];
    int st = 0;
    waitpid(pid, &st, 0);
    NSString *report = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @"";
    if (WIFSIGNALED(st)) {
        verdict(expect_crash ? "PASS" : "FAIL", name, @"launch",
                [NSString stringWithFormat:@"the helper ended with signal %d%@", WTERMSIG(st),
                                           expect_crash ? @", as expected" : @""]);
        if (report.length) judge(name, report);
        return 0;
    }
    verdict(expect_crash ? "FAIL" : "PASS", name, @"launch", [NSString stringWithFormat:@"exit status %d", WEXITSTATUS(st)]);
    judge(name, report);
    if (!expect_crash) app_checks(name, &s);
    return 0;
}

static xpc_object_t send_sync(xpc_connection_t c, xpc_object_t m) {
    return xpc_connection_send_message_with_reply_sync(c, m);
}

static int64_t ask_pid(xpc_connection_t c) {
    xpc_object_t m = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_string(m, "cmd", "pid");
    xpc_object_t r = send_sync(c, m);
    return xpc_get_type(r) == XPC_TYPE_DICTIONARY ? xpc_dictionary_get_int64(r, "pid") : -1;
}

static int run_xpc(NSString *work) {
    NSString *name = @"b-xpc";
    setup_t s = prepare(work, "com.apple.app-sandbox.read-write");
    __block int interrupted = 0;
    dispatch_queue_t q = dispatch_queue_create("spike", NULL);
    xpc_connection_t c = xpc_connection_create(SERVICE, q);
    xpc_connection_set_event_handler(c, ^(xpc_object_t ev) {
        if (ev == XPC_ERROR_CONNECTION_INTERRUPTED) interrupted++;
    });
    xpc_connection_resume(c);

    xpc_object_t m = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_string(m, "cmd", "probe");
    xpc_dictionary_set_fd(m, "tcp", s.tcp_helper);
    xpc_dictionary_set_fd(m, "unix", s.unix_helper);
    xpc_object_t xs = IOSurfaceCreateXPCObject(s.surface);
    xpc_dictionary_set_value(m, "surface", xs);
    xpc_dictionary_set_mach_send(m, "port", s.port);
    xpc_dictionary_set_int64(m, "listen_port", s.listen_port);
    xpc_dictionary_set_string(m, "bundle", [NSBundle mainBundle].bundlePath.fileSystemRepresentation);
    xpc_dictionary_set_string(m, "home_dir", NSHomeDirectory().fileSystemRepresentation);
    xpc_dictionary_set_string(m, "home_file", s.home_file.fileSystemRepresentation);
    xpc_dictionary_set_string(m, "share_ext", s.share_ext.fileSystemRepresentation);
    if (s.ext_token) xpc_dictionary_set_string(m, "ext_token", s.ext_token);
    xpc_dictionary_set_string(m, "share_bm", s.share_bm.fileSystemRepresentation);
    xpc_dictionary_set_data(m, "bookmark", s.bookmark.bytes, s.bookmark.length);
    xpc_dictionary_set_data(m, "sps", s.sps.bytes, s.sps.length);
    xpc_dictionary_set_data(m, "pps", s.pps.bytes, s.pps.length);
    xpc_dictionary_set_data(m, "frame", s.frame.bytes, s.frame.length);
    xpc_object_t r = send_sync(c, m);
    if (xpc_get_type(r) != XPC_TYPE_DICTIONARY) {
        char *d = xpc_copy_description(r);
        verdict("FAIL", name, @"launch", @(d));
        free(d);
        return 1;
    }
    int64_t pid1 = xpc_dictionary_get_int64(r, "pid");
    verdict("PASS", name, @"launch", [NSString stringWithFormat:@"the service answered from pid %lld", pid1]);
    judge(name, @(xpc_dictionary_get_string(r, "report") ?: ""));
    app_checks(name, &s);

    // One process per session? A second connection from the same app.
    xpc_connection_t c2 = xpc_connection_create(SERVICE, q);
    xpc_connection_set_event_handler(c2, ^(xpc_object_t ev) {});
    xpc_connection_resume(c2);
    int64_t pid2 = ask_pid(c2);
    verdict("INFO", name, @"second-connection",
            [NSString stringWithFormat:@"pid %lld, %@", pid2, pid2 == pid1 ? @"the same process" : @"another process"]);

    // A crash: what the app sees, and whether the next message starts it again.
    xpc_object_t crash = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_string(crash, "cmd", "crash");
    xpc_object_t cr = send_sync(c, crash);
    BOOL seen = cr == XPC_ERROR_CONNECTION_INTERRUPTED;
    verdict(seen ? "PASS" : "FAIL", name, @"crash-seen",
            seen ? @"the reply was XPC_ERROR_CONNECTION_INTERRUPTED" : @"no interruption reported");
    int64_t pid3 = ask_pid(c);
    verdict("INFO", name, @"after-crash",
            [NSString stringWithFormat:@"the same connection got pid %lld (%@); event handler saw %d interruption(s)",
                                       pid3, pid3 > 0 && pid3 != pid1 ? @"a new process" : @"no new process", interrupted]);
    return 0;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        NSString *work = nil;
        for (int i = 1; i + 1 < argc; i++)
            if (!strcmp(argv[i], "--work")) work = @(argv[i + 1]);
        check_pasteboard();
        if (!pasteboard_reachable) printf("INFO app pasteboard: unreachable from this session, pasteboard checks are not judged\n");
        if (argc >= 2 && !strcmp(argv[1], "spawn") && argc >= 4 && work) run_spawn(argc, argv, work);
        else if (argc >= 2 && !strcmp(argv[1], "xpc") && work) run_xpc(work);
        else {
            fprintf(stderr, "usage: spike-app spawn <name> <tool> --work DIR [...] | xpc --work DIR\n");
            return 64;
        }
    }
    return failures ? 1 : 0;
}
