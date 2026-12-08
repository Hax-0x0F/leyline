// What the spike's helper receives from the app, however it was started.
// probes.m runs the same checks for every option, so the results compare.
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#include <mach/mach.h>

typedef struct {
    int tcp_fd;              // a connected TCP socket from the app, or -1
    int unix_fd;             // a Unix socket on which a descriptor arrives, or -1
    IOSurfaceRef surface;    // an IOSurface that the app created, or NULL
    mach_port_t app_port;    // a send right to a port of the app
    int listen_port;         // the app's listener, for the connection that must fail
    const char *bundle;      // the app bundle, where a packaged FreeRDP lives
    const char *home_dir;    // the real home folder, from the app
    const char *home_file;   // a file in the home folder that must stay unreadable
    const char *own_dir;     // the helper's writable folder; NULL: the user temp folder
    const char *share_ext;   // a folder shared through a sandbox extension
    const char *ext_token;   // that extension, issued by the app
    const char *share_bm;    // a folder shared through a URL bookmark
    NSData *bookmark;        // that bookmark, made by the app without security scope
    NSData *sps, *pps;       // H.264 parameter sets that the app's encoder made
    NSData *frame;           // one H.264 key frame from it, length-prefixed (AVCC)
} spike_in;

// Runs every probe and returns one line per probe:
// "probe <name> allowed|denied <detail>".
NSString *spike_run_probes(const spike_in *in);
