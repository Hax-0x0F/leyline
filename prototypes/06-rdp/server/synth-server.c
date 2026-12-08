/*
 * A synthetic RDP server for prototype 6's local tests. Not Leyline code.
 *
 * It listens on 127.0.0.1 only, on a port that the system chooses, requires
 * NLA (CredSSP with NTLM) against a SAM file made for one run, and draws a
 * synthetic picture with uncompressed surface bits. Each event goes to the
 * log file as one JSON line, so the test driver can count connections and
 * logons: in RDP, every login attempt needs a new connection.
 *
 *   synth-server --cert c.pem --key k.pem --sam SAM --log log.jsonl
 *                [--mode static|animate|drop|reject] [--fps 30]
 *                [--codec none|gfx-raw|avc420|avc444|progressive|rfx]
 *                [--inbox DIR] [--arc]
 *
 * Modes: static draws one picture and then sends nothing; animate moves a
 * square at --fps; drop closes the connection two seconds after activation;
 * reject accepts NLA and then refuses the logon, which closes the
 * connection during the connection sequence.
 *
 * --codec none sends uncompressed surface bits without the graphics
 * pipeline; the others open GFX and use FreeRDP's encoder for that codec.
 * --arc sends an auto-reconnect cookie after the logon. Each key press
 * flips the colour of a marker in the bottom-right corner, so the test can
 * time input to picture. Commands come on standard input, one per line:
 * "drop" cuts the TCP connection without ending the session; the others
 * are the channels' (channels.c). Received files go into --inbox.
 *
 * Three commands change the server for the connections that follow, as
 * the reconnection tests need: "set-sam PATH" (another password, so the
 * next login is refused), "set-cert CERT KEY" (another identity) and
 * "refuse-next N" (close the next N connections at once, as a server that
 * is not reachable yet).
 */
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#include <freerdp/freerdp.h>
#include <freerdp/listener.h>
#include <freerdp/peer.h>
#include <freerdp/settings.h>
#include <freerdp/update.h>
#include <freerdp/crypto/certificate.h>
#include <freerdp/crypto/privatekey.h>
#include <freerdp/session.h>
#include <freerdp/channels/channels.h>
#include <winpr/wtsapi.h>
#include <winpr/crypto.h>
#include <winpr/sspi.h>
#include <winpr/synch.h>
#include <winpr/thread.h>

#include "channels.h"

#define TILE 64
#define MARKER 48

struct server_info
{
	const char* cert;
	const char* key;
	const char* sam;
	const char* mode;
	int fps;
	const char* codec;
	const char* inbox;
	BOOL arc;
};

static FILE* g_log;
static pthread_mutex_t g_log_lock = PTHREAD_MUTEX_INITIALIZER;
static int g_next_conn = 0;

static double now_ms(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1e6;
}

void log_event(int conn, const char* event, const char* fmt, ...)
{
	char extra[4096] = "";
	if (fmt)
	{
		va_list ap;
		va_start(ap, fmt);
		vsnprintf(extra, sizeof(extra), fmt, ap);
		va_end(ap);
	}
	pthread_mutex_lock(&g_log_lock);
	fprintf(g_log, "{\"t\":%.1f,\"conn\":%d,\"event\":\"%s\"%s%s}\n", now_ms(), conn, event,
	        extra[0] ? "," : "", extra);
	fflush(g_log);
	pthread_mutex_unlock(&g_log_lock);
}

typedef struct
{
	rdpContext base;
	int conn;
	BOOL activated;
	BOOL logged_on;
	UINT32 width;
	UINT32 height;
	BYTE* tile; /* TILE x TILE x 4, bottom-up for RDP_CODEC_ID_NONE */
	int square_x;
	int square_y;
	int dx;
	int dy;
	UINT32 frames;
	BOOL reject;
	SynthFrame frame;
	BOOL marker;
	SynthChannels* ch;
	UINT32 cmd_seen;
	BOOL dropped;
} SynthContext;

/* Commands from standard input, kept for the connection that is active. */
static pthread_mutex_t g_cmd_lock = PTHREAD_MUTEX_INITIALIZER;
static char* g_cmds[1024];
static UINT32 g_cmd_count = 0;
static int g_active_conn = 0;

/* What new connections use; changed by the set-* commands. Under
 * g_cmd_lock; the strings are never freed while the server runs. */
static const char* g_sam;
static const char* g_cert;
static const char* g_key;
static int g_refuse_left = 0;

/* Handles a command that changes the server rather than one connection.
 * Returns FALSE for every other command. */
static BOOL server_command(const char* line)
{
	char a[1024] = "", b[1024] = "";
	if (sscanf(line, "set-sam %1023s", a) == 1)
	{
		pthread_mutex_lock(&g_cmd_lock);
		g_sam = strdup(a);
		pthread_mutex_unlock(&g_cmd_lock);
		log_event(0, "set", "\"what\":\"sam\"");
		return TRUE;
	}
	if (sscanf(line, "set-cert %1023s %1023s", a, b) == 2)
	{
		pthread_mutex_lock(&g_cmd_lock);
		g_cert = strdup(a);
		g_key = strdup(b);
		pthread_mutex_unlock(&g_cmd_lock);
		log_event(0, "set", "\"what\":\"cert\"");
		return TRUE;
	}
	int n = 0;
	if (sscanf(line, "refuse-next %d", &n) == 1)
	{
		pthread_mutex_lock(&g_cmd_lock);
		g_refuse_left = n;
		pthread_mutex_unlock(&g_cmd_lock);
		log_event(0, "set", "\"what\":\"refuse\",\"n\":%d", n);
		return TRUE;
	}
	return FALSE;
}

static void* stdin_thread(void* arg)
{
	(void)arg;
	char line[65536];
	while (fgets(line, sizeof(line), stdin))
	{
		line[strcspn(line, "\r\n")] = 0;
		if (server_command(line))
			continue;
		pthread_mutex_lock(&g_cmd_lock);
		if (g_cmd_count < 1024)
			g_cmds[g_cmd_count++] = strdup(line);
		pthread_mutex_unlock(&g_cmd_lock);
	}
	return NULL;
}

static UINT32 background(UINT32 x, UINT32 y, UINT32 w, UINT32 h)
{
	if ((x % 128) == 0 || (y % 128) == 0)
		return 0xFF404040;
	const UINT32 r = (x * 255) / (w ? w : 1);
	const UINT32 g = (y * 255) / (h ? h : 1);
	const UINT32 b = 0x60;
	return 0xFF000000 | (r << 16) | (g << 8) | b; /* BGRA in memory, little endian */
}

static BOOL in_square(const SynthContext* c, UINT32 x, UINT32 y)
{
	return (int)x >= c->square_x && (int)x < c->square_x + TILE && (int)y >= c->square_y &&
	       (int)y < c->square_y + TILE;
}

/* The marker: a square in the bottom-right corner that changes colour with
 * each key press. */
static BOOL in_marker(const SynthContext* c, UINT32 x, UINT32 y)
{
	return x + MARKER >= c->width && y + MARKER >= c->height;
}

static UINT32 pixel_at(const SynthContext* c, UINT32 x, UINT32 y)
{
	if (in_marker(c, x, y))
		return c->marker ? 0xFF00C000 : 0xFFC00000;
	return in_square(c, x, y) ? 0xFFF0F0F0 : background(x, y, c->width, c->height);
}

/* Draws an area of the frame buffer again. */
static void render(SynthContext* c, int ax, int ay, int aw, int ah)
{
	for (int y = ay; y < ay + ah; y++)
	{
		UINT32* line = (UINT32*)(c->frame.data + (size_t)y * c->frame.stride);
		for (int x = ax; x < ax + aw; x++)
			line[x] = pixel_at(c, (UINT32)x, (UINT32)y);
	}
}

static BOOL frame_alloc(SynthContext* c)
{
	free(c->frame.data);
	c->frame.width = c->width;
	c->frame.height = c->height;
	c->frame.stride = c->width * 4;
	c->frame.data = calloc(c->height, c->frame.stride);
	if (!c->frame.data)
		return FALSE;
	render(c, 0, 0, (int)c->width, (int)c->height);
	return TRUE;
}

/* Sends one rectangle (at most TILE x TILE) as uncompressed surface bits. */
static BOOL send_rect(freerdp_peer* client, UINT32 x0, UINT32 y0, UINT32 w, UINT32 h)
{
	SynthContext* c = (SynthContext*)client->context;
	rdpUpdate* update = client->context->update;
	UINT32* px = (UINT32*)c->tile;
	for (UINT32 row = 0; row < h; row++)
	{
		/* bottom-up rows: the client flips them */
		UINT32* line = px + (h - 1 - row) * w;
		memcpy(line, c->frame.data + (size_t)(y0 + row) * c->frame.stride + x0 * 4, w * 4);
	}
	SURFACE_BITS_COMMAND cmd = { 0 };
	cmd.cmdType = CMDTYPE_SET_SURFACE_BITS;
	cmd.destLeft = (UINT16)x0;
	cmd.destTop = (UINT16)y0;
	cmd.destRight = (UINT16)(x0 + w);
	cmd.destBottom = (UINT16)(y0 + h);
	cmd.bmp.bpp = 32;
	cmd.bmp.codecID = RDP_CODEC_ID_NONE;
	cmd.bmp.width = (UINT16)w;
	cmd.bmp.height = (UINT16)h;
	cmd.bmp.bitmapDataLength = w * h * 4;
	cmd.bmp.bitmapData = c->tile;
	return update->SurfaceBits(update->context, &cmd);
}

static BOOL clip_area(const SynthContext* c, int* ax, int* ay, int* aw, int* ah)
{
	if (*ax < 0)
	{
		*aw += *ax;
		*ax = 0;
	}
	if (*ay < 0)
	{
		*ah += *ay;
		*ay = 0;
	}
	if (*ax + *aw > (int)c->width)
		*aw = (int)c->width - *ax;
	if (*ay + *ah > (int)c->height)
		*ah = (int)c->height - *ay;
	return *aw > 0 && *ah > 0;
}

static BOOL send_frame_marker(freerdp_peer* client, UINT16 action)
{
	SynthContext* c = (SynthContext*)client->context;
	rdpUpdate* update = client->context->update;
	SURFACE_FRAME_MARKER m = { .frameAction = action, .frameId = c->frames };
	if (!update->SurfaceFrameMarker)
		return TRUE;
	return update->SurfaceFrameMarker(update->context, &m);
}

/* Draws an area again and sends it, with GFX or as surface bits. */
static BOOL send_area(freerdp_peer* client, int ax, int ay, int aw, int ah)
{
	SynthContext* c = (SynthContext*)client->context;
	if (!clip_area(c, &ax, &ay, &aw, &ah))
		return TRUE;
	render(c, ax, ay, aw, ah);
	if (strcmp(((const struct server_info*)client->ContextExtra)->codec, "none") != 0)
	{
		/* Before the pipeline is ready, the full frame follows with it. */
		if (!channels_gfx_ready(c->ch))
			return TRUE;
		return channels_gfx_frame(c->ch, &c->frame, (UINT32)ax, (UINT32)ay, (UINT32)aw,
		                          (UINT32)ah);
	}
	c->frames++;
	if (!send_frame_marker(client, SURFACECMD_FRAMEACTION_BEGIN))
		return FALSE;
	for (int y = ay; y < ay + ah; y += TILE)
		for (int x = ax; x < ax + aw; x += TILE)
		{
			const int w = (x + TILE > ax + aw) ? ax + aw - x : TILE;
			const int h = (y + TILE > ay + ah) ? ay + ah - y : TILE;
			if (!send_rect(client, (UINT32)x, (UINT32)y, (UINT32)w, (UINT32)h))
				return FALSE;
		}
	return send_frame_marker(client, SURFACECMD_FRAMEACTION_END);
}

static BOOL step_animation(freerdp_peer* client)
{
	SynthContext* c = (SynthContext*)client->context;
	const int ox = c->square_x;
	const int oy = c->square_y;
	c->square_x += c->dx;
	c->square_y += c->dy;
	if (c->square_x < 0 || c->square_x + TILE > (int)c->width)
	{
		c->dx = -c->dx;
		c->square_x += 2 * c->dx;
	}
	if (c->square_y < 0 || c->square_y + TILE > (int)c->height)
	{
		c->dy = -c->dy;
		c->square_y += 2 * c->dy;
	}
	/* the union of the old and the new square */
	const int x0 = ox < c->square_x ? ox : c->square_x;
	const int y0 = oy < c->square_y ? oy : c->square_y;
	const int x1 = (ox > c->square_x ? ox : c->square_x) + TILE;
	const int y1 = (oy > c->square_y ? oy : c->square_y) + TILE;
	return send_area(client, x0, y0, x1 - x0, y1 - y0);
}

/* A new desktop size from display control: GFX makes a new surface. */
static BOOL synth_resize(freerdp_peer* client, UINT32 width, UINT32 height)
{
	SynthContext* c = (SynthContext*)client->context;
	if (width < 200 || height < 200 || width > 8192 || height > 8192)
		return FALSE;
	c->width = width;
	c->height = height;
	c->square_x = 32;
	c->square_y = 32;
	if (!frame_alloc(c))
		return FALSE;
	if (!channels_gfx_ready(c->ch))
	{
		log_event(c->conn, "resize_refused", "\"why\":\"no graphics pipeline\"");
		return FALSE;
	}
	log_event(c->conn, "resized", "\"width\":%u,\"height\":%u", width, height);
	return channels_gfx_reset(c->ch, &c->frame);
}

static BOOL synth_context_new(freerdp_peer* client, rdpContext* ctx)
{
	SynthContext* c = (SynthContext*)ctx;
	WINPR_UNUSED(client);
	c->tile = calloc(TILE * TILE, 4);
	c->dx = 8;
	c->dy = 5;
	c->square_x = 32;
	c->square_y = 32;
	return c->tile != NULL;
}

static void synth_context_free(freerdp_peer* client, rdpContext* ctx)
{
	SynthContext* c = (SynthContext*)ctx;
	WINPR_UNUSED(client);
	if (c)
	{
		free(c->tile);
		free(c->frame.data);
	}
}

static BOOL synth_logon(freerdp_peer* client, const SEC_WINNT_AUTH_IDENTITY* identity,
                        BOOL automatic)
{
	SynthContext* c = (SynthContext*)client->context;
	char user[128] = "";
	if (identity && identity->User && (identity->Flags & SEC_WINNT_AUTH_IDENTITY_UNICODE))
	{
		/* ASCII user names only, for the log */
		const WCHAR* w = (const WCHAR*)identity->User;
		size_t n = identity->UserLength < sizeof(user) - 1 ? identity->UserLength : sizeof(user) - 1;
		for (size_t i = 0; i < n; i++)
			user[i] = (w[i] < 128 && w[i] >= 32 && w[i] != '"' && w[i] != '\\') ? (char)w[i] : '?';
	}
	c->logged_on = TRUE;
	log_event(c->conn, "logon", "\"user\":\"%s\",\"automatic\":%s", user,
	          automatic ? "true" : "false");
	if (c->reject)
	{
		log_event(c->conn, "logon_refused", NULL);
		return FALSE;
	}
	return TRUE;
}

static BOOL synth_post_connect(freerdp_peer* client)
{
	SynthContext* c = (SynthContext*)client->context;
	rdpSettings* s = client->context->settings;
	c->width = freerdp_settings_get_uint32(s, FreeRDP_DesktopWidth);
	c->height = freerdp_settings_get_uint32(s, FreeRDP_DesktopHeight);
	/* An auto-reconnect cookie in the client's info, as a reconnection
	 * sends it. The client info arrives after NLA, so it is read here. */
	const ARC_CS_PRIVATE_PACKET* cookie =
	    freerdp_settings_get_pointer(s, FreeRDP_ClientAutoReconnectCookie);
	const BOOL has_cookie = cookie && cookie->cbLen == 28;
	/* The static channels the client named in its MCS Connect Initial,
	 * with their options, as "name:0xOPTIONS". */
	char channels[512] = "";
	const UINT32 count = freerdp_settings_get_uint32(s, FreeRDP_ChannelCount);
	for (UINT32 i = 0; i < count; i++)
	{
		const CHANNEL_DEF* def = freerdp_settings_get_pointer_array(s, FreeRDP_ChannelDefArray, i);
		if (!def)
			continue;
		char one[40];
		(void)snprintf(one, sizeof(one), "%s\"%.8s:0x%08" PRIx32 "\"", i ? "," : "", def->name,
		               def->options);
		(void)strncat(channels, one, sizeof(channels) - strlen(channels) - 1);
	}
	log_event(c->conn, "client_channels", "\"channels\":[%s]", channels);
	log_event(c->conn, "post_connect",
	          "\"width\":%u,\"height\":%u,\"keyboard_layout\":%u,\"gfx\":%s,\"arc_cookie\":%s,"
	          "\"arc_logon_id\":%u",
	          c->width, c->height, freerdp_settings_get_uint32(s, FreeRDP_KeyboardLayout),
	          freerdp_settings_get_bool(s, FreeRDP_SupportGraphicsPipeline) ? "true" : "false",
	          has_cookie ? "true" : "false", has_cookie ? cookie->logonId : 0);
	return frame_alloc(c);
}

static BOOL synth_activate(freerdp_peer* client)
{
	SynthContext* c = (SynthContext*)client->context;
	const struct server_info* info = (const struct server_info*)client->ContextExtra;
	c->activated = TRUE;
	/* The newest active connection takes the commands that follow; set
	 * before the ARC cookie goes out, so that a command sent on seeing it
	 * is not missed. */
	pthread_mutex_lock(&g_cmd_lock);
	g_active_conn = c->conn;
	c->cmd_seen = g_cmd_count;
	pthread_mutex_unlock(&g_cmd_lock);
	log_event(c->conn, "activated", NULL);
	if (info->arc)
	{
		logon_info_ex ex = { 0 };
		ex.haveCookie = TRUE;
		ex.LogonId = 0x4C59 + (UINT32)c->conn;
		if (winpr_RAND(ex.ArcRandomBits, sizeof(ex.ArcRandomBits)) != 0)
			return FALSE;
		rdpUpdate* update = client->context->update;
		const BOOL ok = update->SaveSessionInfo &&
		                update->SaveSessionInfo(client->context, INFO_TYPE_LOGON_EXTENDED_INF, &ex);
		log_event(c->conn, "arc_cookie_sent", "\"ok\":%s,\"logon_id\":%u", ok ? "true" : "false",
		          ex.LogonId);
	}
	if (!send_area(client, 0, 0, (int)c->width, (int)c->height))
		return FALSE;
	log_event(c->conn, "first_frame_sent", NULL);
	return TRUE;
}

/* A key press flips the marker; the test times it from the app. */
static void key_marker(SynthContext* c, BOOL down)
{
	if (!down || !c->activated)
		return;
	c->marker = !c->marker;
	freerdp_peer* client = c->base.peer;
	(void)send_area(client, (int)c->width - MARKER, (int)c->height - MARKER, MARKER, MARKER);
}

static BOOL synth_keyboard(rdpInput* input, UINT16 flags, UINT8 code)
{
	SynthContext* c = (SynthContext*)input->context;
	log_event(c->conn, "key", "\"flags\":%u,\"code\":%u", flags, code);
	key_marker(c, (flags & KBD_FLAGS_RELEASE) == 0);
	return TRUE;
}

static BOOL synth_unicode(rdpInput* input, UINT16 flags, UINT16 code)
{
	SynthContext* c = (SynthContext*)input->context;
	log_event(c->conn, "unicode", "\"flags\":%u,\"code\":%u", flags, code);
	key_marker(c, (flags & KBD_FLAGS_RELEASE) == 0);
	return TRUE;
}

static BOOL synth_mouse(rdpInput* input, UINT16 flags, UINT16 x, UINT16 y)
{
	SynthContext* c = (SynthContext*)input->context;
	/* moves are frequent; log only buttons */
	if (flags & (PTR_FLAGS_BUTTON1 | PTR_FLAGS_BUTTON2 | PTR_FLAGS_BUTTON3))
		log_event(c->conn, "mouse", "\"flags\":%u,\"x\":%u,\"y\":%u", flags, x, y);
	return TRUE;
}

/* Runs the commands that arrived since the last call, if this connection
 * is the active one. Returns FALSE after "drop". */
static BOOL run_commands(freerdp_peer* client)
{
	SynthContext* c = (SynthContext*)client->context;
	for (;;)
	{
		char* line = NULL;
		pthread_mutex_lock(&g_cmd_lock);
		if (g_active_conn == c->conn && c->cmd_seen < g_cmd_count)
			line = g_cmds[c->cmd_seen];
		if (g_active_conn == c->conn && c->cmd_seen < g_cmd_count)
			c->cmd_seen++;
		pthread_mutex_unlock(&g_cmd_lock);
		if (!line)
			return TRUE;
		if (strcmp(line, "drop") == 0)
		{
			/* Cut the connection as a network outage would: no
			 * disconnect PDU, and the session's logon stays. */
			log_event(c->conn, "drop", "\"by\":\"command\"");
			c->dropped = TRUE;
			return FALSE;
		}
		channels_command(c->ch, line);
	}
}

static DWORD WINAPI peer_thread(LPVOID arg)
{
	freerdp_peer* client = (freerdp_peer*)arg;
	const struct server_info* info = (const struct server_info*)client->ContextExtra;
	HANDLE handles[32];
	int conn = __atomic_add_fetch(&g_next_conn, 1, __ATOMIC_SEQ_CST);

	client->ContextSize = sizeof(SynthContext);
	client->ContextNew = synth_context_new;
	client->ContextFree = synth_context_free;
	if (!freerdp_peer_context_new(client))
	{
		freerdp_peer_free(client);
		return 0;
	}
	SynthContext* c = (SynthContext*)client->context;
	c->conn = conn;
	c->reject = strcmp(info->mode, "reject") == 0;
	log_event(conn, "accept", NULL);
	rdpSettings* s = client->context->settings;

	pthread_mutex_lock(&g_cmd_lock);
	const char* key_path = g_key;
	const char* cert_path = g_cert;
	const char* sam_path = g_sam;
	pthread_mutex_unlock(&g_cmd_lock);
	rdpPrivateKey* key = freerdp_key_new_from_file_enc(key_path, NULL);
	rdpCertificate* cert = freerdp_certificate_new_from_file(cert_path);
	if (!key || !cert || !freerdp_settings_set_pointer_len(s, FreeRDP_RdpServerRsaKey, key, 1) ||
	    !freerdp_settings_set_pointer_len(s, FreeRDP_RdpServerCertificate, cert, 1))
	{
		log_event(conn, "error", "\"what\":\"certificate or key\"");
		goto out;
	}
	const BOOL gfx = strcmp(info->codec, "none") != 0;
	/* NLA only: no fallback to TLS or RDP security, where a client could
	 * send its password after the connection. */
	if (!freerdp_settings_set_bool(s, FreeRDP_NlaSecurity, TRUE) ||
	    !freerdp_settings_set_bool(s, FreeRDP_TlsSecurity, FALSE) ||
	    !freerdp_settings_set_bool(s, FreeRDP_RdpSecurity, FALSE) ||
	    !freerdp_settings_set_bool(s, FreeRDP_ExtSecurity, FALSE) ||
	    !freerdp_settings_set_string(s, FreeRDP_NtlmSamFile, sam_path) ||
	    !freerdp_settings_set_uint32(s, FreeRDP_ColorDepth, 32) ||
	    !freerdp_settings_set_bool(s, FreeRDP_SurfaceCommandsEnabled, TRUE) ||
	    !freerdp_settings_set_bool(s, FreeRDP_SurfaceFrameMarkerEnabled, TRUE) ||
	    !freerdp_settings_set_bool(s, FreeRDP_SupportGraphicsPipeline, gfx) ||
	    !freerdp_settings_set_bool(s, FreeRDP_SupportDisplayControl, TRUE) ||
	    !freerdp_settings_set_bool(s, FreeRDP_GfxH264, TRUE) ||
	    !freerdp_settings_set_bool(s, FreeRDP_GfxAVC444, TRUE) ||
	    !freerdp_settings_set_uint32(s, FreeRDP_MultifragMaxRequestSize, 0xFFFFFF))
		goto out;

	client->PostConnect = synth_post_connect;
	client->Activate = synth_activate;
	client->Logon = synth_logon;
	client->context->input->KeyboardEvent = synth_keyboard;
	client->context->input->UnicodeKeyboardEvent = synth_unicode;
	client->context->input->MouseEvent = synth_mouse;

	if (!client->Initialize(client))
		goto out;
	c->ch = channels_new(client, conn, info->codec, info->inbox, synth_resize);
	if (!c->ch)
	{
		log_event(conn, "error", "\"what\":\"channels\"");
		goto out;
	}

	const BOOL animate = strcmp(info->mode, "animate") == 0;
	const BOOL drop = strcmp(info->mode, "drop") == 0;
	const DWORD period = (DWORD)(1000 / (info->fps > 0 ? info->fps : 30));
	double next = 0;
	double activated_at = 0;
	BOOL gfx_sent = FALSE;
	for (;;)
	{
		DWORD count = client->GetEventHandles(client, handles, 31);
		if (count == 0)
			break;
		count += channels_handles(c->ch, handles + count, 32 - count);
		DWORD timeout = 50; /* commands from standard input */
		if (c->activated && (animate || drop) && period < timeout)
			timeout = period;
		const DWORD status = WaitForMultipleObjects(count, handles, FALSE, timeout);
		if (status == WAIT_FAILED)
			break;
		if (!client->CheckFileDescriptor(client))
			break;
		if (!channels_check(c->ch, c->activated))
			break;
		if (!c->activated)
			continue;
		if (gfx && !gfx_sent && c->ch && channels_gfx_ready(c->ch) == FALSE)
		{
			/* The surface is made once the client confirmed the caps. */
			if (channels_gfx_reset(c->ch, &c->frame))
				gfx_sent = TRUE;
		}
		else if (gfx && !gfx_sent)
			gfx_sent = TRUE;
		if (!run_commands(client))
			break;
		const double t = now_ms();
		if (activated_at == 0)
			activated_at = t;
		if (drop && t - activated_at > 2000)
		{
			log_event(conn, "drop", NULL);
			break;
		}
		if (animate && t >= next && (!gfx || channels_gfx_ready(c->ch)))
		{
			next = t + period;
			if (!step_animation(client))
				break;
		}
	}
out:
	log_event(conn, "closed", "\"logged_on\":%s,\"activated\":%s,\"frames\":%u",
	          c->logged_on ? "true" : "false", c->activated ? "true" : "false", c->frames);
	channels_free(c->ch);
	c->ch = NULL;
	if (c->dropped)
	{
		/* No disconnect PDU: close the socket under FreeRDP. */
		rdpSettings* ps = client->context->settings;
		WINPR_UNUSED(ps);
		const int fd = client->sockfd;
		if (fd >= 0)
			(void)shutdown(fd, SHUT_RDWR);
	}
	else
		client->Disconnect(client);
	freerdp_peer_context_free(client);
	freerdp_peer_free(client);
	return 0;
}


static BOOL peer_accepted(freerdp_listener* listener, freerdp_peer* client)
{
	pthread_mutex_lock(&g_cmd_lock);
	const BOOL refuse = g_refuse_left > 0;
	if (refuse)
		g_refuse_left--;
	pthread_mutex_unlock(&g_cmd_lock);
	if (refuse)
	{
		/* As a server that is not reachable yet: the connection closes
		 * before TLS, so no login can happen on it. */
		log_event(0, "refused", NULL);
		(void)shutdown(client->sockfd, SHUT_RDWR);
		(void)close(client->sockfd);
		client->sockfd = -1;
		freerdp_peer_free(client);
		return TRUE;
	}
	client->ContextExtra = listener->info;
	HANDLE t = CreateThread(NULL, 0, peer_thread, client, 0, NULL);
	if (!t)
		return FALSE;
	(void)CloseHandle(t);
	return TRUE;
}

static const char* arg(int argc, char** argv, const char* name, const char* def)
{
	for (int i = 1; i + 1 < argc; i++)
		if (strcmp(argv[i], name) == 0)
			return argv[i + 1];
	return def;
}

int main(int argc, char** argv)
{
	struct server_info info = {
		.cert = arg(argc, argv, "--cert", NULL),
		.key = arg(argc, argv, "--key", NULL),
		.sam = arg(argc, argv, "--sam", NULL),
		.mode = arg(argc, argv, "--mode", "static"),
		.fps = atoi(arg(argc, argv, "--fps", "30")),
		.codec = arg(argc, argv, "--codec", "none"),
		.inbox = arg(argc, argv, "--inbox", NULL),
		.arc = FALSE,
	};
	for (int i = 1; i < argc; i++)
		if (strcmp(argv[i], "--arc") == 0)
			info.arc = TRUE;
	g_sam = info.sam;
	g_cert = info.cert;
	g_key = info.key;
	const char* log_path = arg(argc, argv, "--log", NULL);
	if (!info.cert || !info.key || !info.sam || !log_path)
	{
		fprintf(stderr, "usage: synth-server --cert C --key K --sam S --log L [--mode M] [--fps N]\n");
		return 2;
	}
	g_log = fopen(log_path, "a");
	if (!g_log)
		return 1;
	signal(SIGPIPE, SIG_IGN);
	/* Virtual channels go through FreeRDP's WTS API. */
	if (!WTSRegisterWtsApiFunctionTable(FreeRDP_InitWtsApi()))
		return 1;
	pthread_t reader;
	if (pthread_create(&reader, NULL, stdin_thread, NULL) != 0)
		return 1;
	(void)pthread_detach(reader);

	/* 127.0.0.1 only, on a port that the system chooses. */
	int fd = socket(AF_INET, SOCK_STREAM, 0);
	struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = 0 };
	a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
	socklen_t alen = sizeof(a);
	if (fd < 0 || bind(fd, (struct sockaddr*)&a, sizeof(a)) != 0 || listen(fd, 16) != 0 ||
	    getsockname(fd, (struct sockaddr*)&a, &alen) != 0)
	{
		log_event(0, "error", "\"what\":\"listen\",\"errno\":%d", errno);
		return 1;
	}

	freerdp_listener* listener = freerdp_listener_new();
	if (!listener)
		return 1;
	listener->info = &info;
	listener->PeerAccepted = peer_accepted;
	if (!listener->OpenFromSocket(listener, fd))
	{
		log_event(0, "error", "\"what\":\"OpenFromSocket\"");
		return 1;
	}
	log_event(0, "listening", "\"port\":%u,\"mode\":\"%s\"", ntohs(a.sin_port), info.mode);

	HANDLE handles[32];
	for (;;)
	{
		DWORD count = listener->GetEventHandles(listener, handles, 32);
		if (count == 0)
			break;
		if (WaitForMultipleObjects(count, handles, FALSE, INFINITE) == WAIT_FAILED)
			break;
		if (!listener->CheckFileDescriptor(listener))
			break;
	}
	freerdp_listener_free(listener);
	return 0;
}
