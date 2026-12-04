/*
 * Virtual channels of prototype 6's synthetic server. Not Leyline code.
 *
 * The test driver sends commands on the server's standard input (one line
 * each, see channels_command) and reads what happened from the log. All
 * the channel servers come from libfreerdp-server3; the encoders are
 * FreeRDP's own (VideoToolbox for H.264 on macOS).
 */
#include "channels.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include <freerdp/channels/drdynvc.h>
#include <freerdp/channels/rdpgfx.h>
#include <freerdp/codec/color.h>
#include <freerdp/codec/h264.h>
#include <freerdp/codec/progressive.h>
#include <freerdp/codec/rfx.h>
#include <freerdp/server/cliprdr.h>
#include <freerdp/server/disp.h>
#include <freerdp/server/rdpdr.h>
#include <freerdp/server/rdpgfx.h>
#include <winpr/crypto.h>
#include <winpr/string.h>
#include <winpr/sysinfo.h>
#include <winpr/user.h>
#include <winpr/wtsapi.h>

/* Format ids that the server announces; the client maps them by name. */
#define FMT_HTML 0xD010
#define FMT_FILES 0xD011
#define FD_SIZE 592
#define MAX_FILES 4096
#define CHUNK (1024 * 1024)

/* Dynamic channels that a client in Leyline must never accept. The server
 * tries to open each; a client without the plugin refuses. */
static const char* const PROBE_DVCS[] = { "AUDIO_INPUT", "URBDRC",
	                                      "RDCamera_Device_Enumerator",
	                                      "Microsoft::Windows::RDS::Input" };
#define PROBE_COUNT (sizeof(PROBE_DVCS) / sizeof(PROBE_DVCS[0]))

typedef struct
{
	char rel[1024]; /* relative path with '\\' separators, UTF-8 */
	BOOL dir;
	UINT64 size;
	char local[2048];
} FileEntry;

struct synth_channels
{
	freerdp_peer* client;
	int conn;
	HANDLE vcm;
	char codec[32];
	char inbox[1024];
	SynthResize resize;
	pthread_mutex_t lock;

	/* clipboard */
	CliprdrServerContext* cliprdr;
	BOOL cliprdr_started;
	UINT32 client_formats[64];
	char client_format_names[64][64];
	UINT32 client_format_count;
	BYTE* offer_text;
	size_t offer_text_len;
	BYTE* offer_html;
	size_t offer_html_len;
	BYTE* offer_dib;
	size_t offer_dib_len;
	FileEntry* offer_files;
	UINT32 offer_file_count;
	char pending_get[32]; /* format name asked for with clip-get */
	/* files from the client */
	FileEntry* in_files;
	UINT32 in_count;
	UINT32 in_index;
	UINT64 in_pos;
	int in_fd;
	UINT64 in_total;
	UINT64 in_stop_after;
	UINT32 stream_id;

	/* drive */
	RdpdrServerContext* rdpdr;
	BOOL rdpdr_started;
	UINT32 drive_id;
	BOOL drive_present;
	UINT32 open_file_id;
	BOOL open_file;
	/* a running copy from the drive */
	UINT32 copy_file_id;
	int copy_fd;
	UINT64 copy_pos;
	char copy_name[256];
	WINPR_DIGEST_CTX* copy_hash;
	int copy_state; /* 0 none, 1 opening, 2 reading */

	/* display control and graphics */
	DispServerContext* disp;
	BOOL disp_opened;
	RdpgfxServerContext* gfx;
	BOOL gfx_opened;
	BOOL gfx_ready;
	UINT32 gfx_version;
	UINT16 surface_id;
	UINT32 frame_id;
	H264_CONTEXT* h264;
	RFX_CONTEXT* rfx;
	PROGRESSIVE_CONTEXT* progressive;
	UINT32 enc_width;
	UINT32 enc_height;
	BOOL first_full;

	HANDLE probes[PROBE_COUNT];
	BOOL probe_done[PROBE_COUNT];
	UINT64 probes_opened_at;
};

static UINT64 tick_ms(void)
{
	return GetTickCount64();
}

void sha256_hex(const BYTE* data, size_t len, char out[65])
{
	BYTE d[32] = { 0 };
	if (!winpr_Digest(WINPR_MD_SHA256, data, len, d, sizeof(d)))
		memset(d, 0, sizeof(d));
	for (size_t i = 0; i < 32; i++)
		(void)sprintf(out + 2 * i, "%02x", d[i]);
	out[64] = '\0';
}

static char* hex_of(const BYTE* data, size_t len)
{
	char* s = calloc(2 * len + 1, 1);
	if (!s)
		return NULL;
	for (size_t i = 0; i < len; i++)
		(void)sprintf(s + 2 * i, "%02x", data[i]);
	return s;
}

static BYTE* unhex(const char* s, size_t* len)
{
	const size_t n = strlen(s) / 2;
	BYTE* b = malloc(n + 1);
	if (!b)
		return NULL;
	for (size_t i = 0; i < n; i++)
	{
		unsigned v = 0;
		if (sscanf(s + 2 * i, "%2x", &v) != 1)
		{
			free(b);
			return NULL;
		}
		b[i] = (BYTE)v;
	}
	b[n] = 0;
	*len = n;
	return b;
}

static BYTE* read_file(const char* path, size_t* len)
{
	FILE* f = fopen(path, "rb");
	if (!f)
		return NULL;
	(void)fseek(f, 0, SEEK_END);
	const long n = ftell(f);
	(void)fseek(f, 0, SEEK_SET);
	BYTE* b = malloc(n > 0 ? (size_t)n : 1);
	if (b && n > 0 && fread(b, 1, (size_t)n, f) != (size_t)n)
	{
		free(b);
		b = NULL;
	}
	(void)fclose(f);
	*len = n > 0 ? (size_t)n : 0;
	return b;
}

/* Writes a short JSON-safe copy of a name (ASCII letters kept, others as ?). */
static void json_safe(const char* in, char* out, size_t outlen)
{
	size_t j = 0;
	for (size_t i = 0; in[i] && j + 1 < outlen; i++)
	{
		const unsigned char c = (unsigned char)in[i];
		out[j++] = (c < 32 || c == '"' || c == '\\') ? '?' : (char)c;
	}
	out[j] = 0;
}

/* ---- clipboard -------------------------------------------------------- */

static UINT32 client_format_id(SynthChannels* ch, const char* want)
{
	for (UINT32 i = 0; i < ch->client_format_count; i++)
	{
		const char* n = ch->client_format_names[i];
		if ((strcmp(want, "text") == 0 && ch->client_formats[i] == CF_UNICODETEXT) ||
		    (strcmp(want, "dib") == 0 && ch->client_formats[i] == CF_DIB) ||
		    (strcmp(want, "html") == 0 && strcmp(n, "HTML Format") == 0) ||
		    (strcmp(want, "files") == 0 && strcmp(n, "FileGroupDescriptorW") == 0))
			return ch->client_formats[i];
	}
	return 0;
}

static UINT cb_client_caps(CliprdrServerContext* context, const CLIPRDR_CAPABILITIES* caps)
{
	SynthChannels* ch = context->custom;
	UINT32 flags = 0;
	const BYTE* p = (const BYTE*)caps->capabilitySets;
	for (UINT32 i = 0; i < caps->cCapabilitiesSets; i++)
	{
		const CLIPRDR_CAPABILITY_SET* set = (const CLIPRDR_CAPABILITY_SET*)p;
		if (set->capabilitySetType == CB_CAPSTYPE_GENERAL)
			flags = ((const CLIPRDR_GENERAL_CAPABILITY_SET*)set)->generalFlags;
		p += set->capabilitySetLength;
	}
	log_event(ch->conn, "clip_client_caps", "\"flags\":%u", flags);
	return CHANNEL_RC_OK;
}

static UINT cb_client_format_list(CliprdrServerContext* context, const CLIPRDR_FORMAT_LIST* list)
{
	SynthChannels* ch = context->custom;
	char names[2048] = "";
	pthread_mutex_lock(&ch->lock);
	ch->client_format_count = 0;
	for (UINT32 i = 0; i < list->numFormats && i < 64; i++)
	{
		ch->client_formats[i] = list->formats[i].formatId;
		const char* n = list->formats[i].formatName ? list->formats[i].formatName : "";
		json_safe(n, ch->client_format_names[i], sizeof(ch->client_format_names[i]));
		ch->client_format_count++;
		char one[128];
		(void)snprintf(one, sizeof(one), "%s{\"id\":%u,\"name\":\"%s\"}", i ? "," : "",
		               list->formats[i].formatId, ch->client_format_names[i]);
		(void)strncat(names, one, sizeof(names) - strlen(names) - 1);
	}
	pthread_mutex_unlock(&ch->lock);
	log_event(ch->conn, "clip_client_formats", "\"count\":%u,\"formats\":[%s]", list->numFormats,
	          names);
	const CLIPRDR_FORMAT_LIST_RESPONSE r = { .common.msgFlags = CB_RESPONSE_OK };
	return context->ServerFormatListResponse(context, &r);
}

static UINT cb_client_format_list_response(CliprdrServerContext* context,
                                           const CLIPRDR_FORMAT_LIST_RESPONSE* r)
{
	SynthChannels* ch = context->custom;
	log_event(ch->conn, "clip_format_list_response", "\"ok\":%s",
	          (r->common.msgFlags & CB_RESPONSE_OK) ? "true" : "false");
	return CHANNEL_RC_OK;
}

static UINT send_data_response(CliprdrServerContext* context, const BYTE* data, size_t len)
{
	CLIPRDR_FORMAT_DATA_RESPONSE r = { 0 };
	r.common.msgFlags = data ? CB_RESPONSE_OK : CB_RESPONSE_FAIL;
	r.common.dataLen = data ? (UINT32)len : 0;
	r.requestedFormatData = data;
	return context->ServerFormatDataResponse(context, &r);
}

static void put_u32(BYTE* p, UINT32 v)
{
	p[0] = (BYTE)v;
	p[1] = (BYTE)(v >> 8);
	p[2] = (BYTE)(v >> 16);
	p[3] = (BYTE)(v >> 24);
}

static UINT32 get_u32(const BYTE* p)
{
	return (UINT32)p[0] | ((UINT32)p[1] << 8) | ((UINT32)p[2] << 16) | ((UINT32)p[3] << 24);
}

/* FileGroupDescriptorW for the offered files. */
static BYTE* build_fgd(SynthChannels* ch, size_t* len)
{
	*len = 4 + (size_t)ch->offer_file_count * FD_SIZE;
	BYTE* b = calloc(1, *len);
	if (!b)
		return NULL;
	put_u32(b, ch->offer_file_count);
	for (UINT32 i = 0; i < ch->offer_file_count; i++)
	{
		BYTE* d = b + 4 + (size_t)i * FD_SIZE;
		const FileEntry* e = &ch->offer_files[i];
		put_u32(d, 0x4 | 0x40 | 0x4000); /* attributes, size, progress UI */
		put_u32(d + 36, e->dir ? 0x10 : 0x80);
		put_u32(d + 64, (UINT32)(e->size >> 32));
		put_u32(d + 68, (UINT32)e->size);
		size_t wlen = 0;
		WCHAR* w = ConvertUtf8ToWCharAlloc(e->rel, &wlen);
		if (w)
		{
			memcpy(d + 72, w, (wlen < 259 ? wlen : 259) * sizeof(WCHAR));
			free(w);
		}
	}
	return b;
}

static UINT cb_client_data_request(CliprdrServerContext* context,
                                   const CLIPRDR_FORMAT_DATA_REQUEST* req)
{
	SynthChannels* ch = context->custom;
	const UINT32 id = req->requestedFormatId;
	log_event(ch->conn, "clip_data_requested", "\"format\":%u", id);
	if (id == CF_UNICODETEXT && ch->offer_text)
		return send_data_response(context, ch->offer_text, ch->offer_text_len);
	if (id == FMT_HTML && ch->offer_html)
		return send_data_response(context, ch->offer_html, ch->offer_html_len);
	if (id == CF_DIB && ch->offer_dib)
		return send_data_response(context, ch->offer_dib, ch->offer_dib_len);
	if (id == FMT_FILES && ch->offer_files)
	{
		size_t n = 0;
		BYTE* fgd = build_fgd(ch, &n);
		const UINT rc = send_data_response(context, fgd, n);
		free(fgd);
		return rc;
	}
	return send_data_response(context, NULL, 0);
}

static UINT cb_client_file_request(CliprdrServerContext* context,
                                   const CLIPRDR_FILE_CONTENTS_REQUEST* req)
{
	SynthChannels* ch = context->custom;
	CLIPRDR_FILE_CONTENTS_RESPONSE r = { 0 };
	r.streamId = req->streamId;
	BYTE* buf = NULL;
	BYTE size8[8];
	if (req->listIndex < ch->offer_file_count)
	{
		const FileEntry* e = &ch->offer_files[req->listIndex];
		if (req->dwFlags & FILECONTENTS_SIZE)
		{
			put_u32(size8, (UINT32)e->size);
			put_u32(size8 + 4, (UINT32)(e->size >> 32));
			r.requestedData = size8;
			r.cbRequested = 8;
		}
		else
		{
			const UINT64 pos = ((UINT64)req->nPositionHigh << 32) | req->nPositionLow;
			buf = malloc(req->cbRequested ? req->cbRequested : 1);
			const int fd = open(e->local, O_RDONLY);
			ssize_t n = -1;
			if (fd >= 0 && buf)
			{
				n = pread(fd, buf, req->cbRequested, (off_t)pos);
				close(fd);
			}
			if (n >= 0)
			{
				r.requestedData = buf;
				r.cbRequested = (UINT32)n;
			}
		}
	}
	r.common.msgFlags = r.requestedData ? CB_RESPONSE_OK : CB_RESPONSE_FAIL;
	r.common.dataLen = 4 + r.cbRequested;
	const UINT rc = context->ServerFileContentsResponse(context, &r);
	free(buf);
	return rc;
}

static void files_finish(SynthChannels* ch, const char* how)
{
	if (ch->in_fd >= 0)
		close(ch->in_fd);
	ch->in_fd = -1;
	log_event(ch->conn, "clip_files_received",
	          "\"result\":\"%s\",\"files\":%u,\"of\":%u,\"bytes\":%llu", how, ch->in_index,
	          ch->in_count, (unsigned long long)ch->in_total);
	free(ch->in_files);
	ch->in_files = NULL;
	ch->in_count = 0;
}

/* Asks for the next range of the current file, or moves on. */
static UINT files_next(SynthChannels* ch)
{
	CliprdrServerContext* context = ch->cliprdr;
	while (ch->in_index < ch->in_count)
	{
		FileEntry* e = &ch->in_files[ch->in_index];
		char path[2200];
		(void)snprintf(path, sizeof(path), "%s/clip/%s", ch->inbox, e->rel);
		if (e->dir)
		{
			(void)mkdir(path, 0700);
			ch->in_index++;
			continue;
		}
		if (ch->in_fd < 0)
		{
			ch->in_fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0600);
			ch->in_pos = 0;
			if (ch->in_fd < 0)
			{
				log_event(ch->conn, "error", "\"what\":\"inbox open\",\"errno\":%d", errno);
				files_finish(ch, "error");
				return CHANNEL_RC_OK;
			}
		}
		if (ch->in_pos >= e->size)
		{
			close(ch->in_fd);
			ch->in_fd = -1;
			ch->in_index++;
			continue;
		}
		if (ch->in_stop_after && ch->in_total >= ch->in_stop_after)
		{
			/* As if a person cancelled the copy on the server. */
			files_finish(ch, "cancelled");
			return CHANNEL_RC_OK;
		}
		const UINT64 left = e->size - ch->in_pos;
		CLIPRDR_FILE_CONTENTS_REQUEST req = { 0 };
		req.streamId = ++ch->stream_id;
		req.listIndex = ch->in_index;
		req.dwFlags = FILECONTENTS_RANGE;
		req.nPositionLow = (UINT32)ch->in_pos;
		req.nPositionHigh = (UINT32)(ch->in_pos >> 32);
		req.cbRequested = left < CHUNK ? (UINT32)left : CHUNK;
		return context->ServerFileContentsRequest(context, &req);
	}
	files_finish(ch, "complete");
	return CHANNEL_RC_OK;
}

static UINT cb_client_file_response(CliprdrServerContext* context,
                                    const CLIPRDR_FILE_CONTENTS_RESPONSE* r)
{
	SynthChannels* ch = context->custom;
	if (!ch->in_files)
		return CHANNEL_RC_OK;
	if (!(r->common.msgFlags & CB_RESPONSE_OK))
	{
		log_event(ch->conn, "clip_file_response_failed", "\"index\":%u", ch->in_index);
		files_finish(ch, "refused");
		return CHANNEL_RC_OK;
	}
	if (r->cbRequested == 0)
	{
		files_finish(ch, "short");
		return CHANNEL_RC_OK;
	}
	if (write(ch->in_fd, r->requestedData, r->cbRequested) != (ssize_t)r->cbRequested)
	{
		files_finish(ch, "write_error");
		return CHANNEL_RC_OK;
	}
	ch->in_pos += r->cbRequested;
	ch->in_total += r->cbRequested;
	return files_next(ch);
}

/* Parses a FileGroupDescriptorW from the client and starts the copy. */
static void files_start(SynthChannels* ch, const BYTE* data, size_t len)
{
	if (len < 4)
	{
		log_event(ch->conn, "clip_files_received", "\"result\":\"bad_descriptor\"");
		return;
	}
	const UINT32 n = get_u32(data);
	if (n > MAX_FILES || len < 4 + (size_t)n * FD_SIZE)
	{
		log_event(ch->conn, "clip_files_received", "\"result\":\"bad_descriptor\"");
		return;
	}
	ch->in_files = calloc(n ? n : 1, sizeof(FileEntry));
	ch->in_count = n;
	ch->in_index = 0;
	ch->in_total = 0;
	ch->in_fd = -1;
	char base[1100];
	(void)snprintf(base, sizeof(base), "%s/clip", ch->inbox);
	(void)mkdir(base, 0700);
	for (UINT32 i = 0; i < n; i++)
	{
		const BYTE* d = data + 4 + (size_t)i * FD_SIZE;
		FileEntry* e = &ch->in_files[i];
		e->dir = (get_u32(d + 36) & 0x10) != 0;
		e->size = ((UINT64)get_u32(d + 64) << 32) | get_u32(d + 68);
		WCHAR w[261] = { 0 };
		memcpy(w, d + 72, 520);
		size_t ulen = 0;
		char* u = ConvertWCharNToUtf8Alloc(w, 260, &ulen);
		if (u)
		{
			/* Windows separators become folders here; ".." is refused. */
			for (char* p = u; *p; p++)
				if (*p == '\\')
					*p = '/';
			if (strstr(u, "..") || u[0] == '/')
				e->rel[0] = 0;
			else
				(void)snprintf(e->rel, sizeof(e->rel), "%s", u);
			free(u);
		}
		if (!e->rel[0])
		{
			log_event(ch->conn, "clip_files_received", "\"result\":\"bad_name\"");
			free(ch->in_files);
			ch->in_files = NULL;
			return;
		}
	}
	log_event(ch->conn, "clip_files_offered", "\"files\":%u", n);
	(void)files_next(ch);
}

static UINT cb_client_data_response(CliprdrServerContext* context,
                                    const CLIPRDR_FORMAT_DATA_RESPONSE* r)
{
	SynthChannels* ch = context->custom;
	const BOOL ok = (r->common.msgFlags & CB_RESPONSE_OK) != 0;
	const size_t len = r->common.dataLen;
	char what[32];
	pthread_mutex_lock(&ch->lock);
	(void)snprintf(what, sizeof(what), "%s", ch->pending_get);
	ch->pending_get[0] = 0;
	pthread_mutex_unlock(&ch->lock);
	if (ok && strcmp(what, "files") == 0)
	{
		files_start(ch, r->requestedFormatData, len);
		return CHANNEL_RC_OK;
	}
	char sha[65] = "";
	if (ok)
		sha256_hex(r->requestedFormatData, len, sha);
	char* text = NULL;
	if (ok && strcmp(what, "text") == 0 && len >= 2)
	{
		size_t ulen = 0;
		char* u = ConvertWCharNToUtf8Alloc((const WCHAR*)r->requestedFormatData, len / 2, &ulen);
		if (u)
		{
			text = hex_of((const BYTE*)u, strlen(u));
			free(u);
		}
	}
	else if (ok && strcmp(what, "html") == 0)
		text = hex_of(r->requestedFormatData, len);
	log_event(ch->conn, "clip_received",
	          "\"format\":\"%s\",\"ok\":%s,\"length\":%zu,\"sha256\":\"%s\",\"utf8_hex\":\"%s\"",
	          what, ok ? "true" : "false", ok ? len : (size_t)0, sha, text ? text : "");
	free(text);
	return CHANNEL_RC_OK;
}

static UINT cb_lock(CliprdrServerContext* context, const CLIPRDR_LOCK_CLIPBOARD_DATA* l)
{
	SynthChannels* ch = context->custom;
	log_event(ch->conn, "clip_lock", "\"id\":%u", l->clipDataId);
	return CHANNEL_RC_OK;
}

static UINT cb_unlock(CliprdrServerContext* context, const CLIPRDR_UNLOCK_CLIPBOARD_DATA* l)
{
	SynthChannels* ch = context->custom;
	log_event(ch->conn, "clip_unlock", "\"id\":%u", l->clipDataId);
	return CHANNEL_RC_OK;
}

static UINT announce(SynthChannels* ch)
{
	CLIPRDR_FORMAT formats[4] = { 0 };
	UINT32 n = 0;
	if (ch->offer_text)
		formats[n++] = (CLIPRDR_FORMAT){ CF_UNICODETEXT, NULL };
	if (ch->offer_html)
		formats[n++] = (CLIPRDR_FORMAT){ FMT_HTML, "HTML Format" };
	if (ch->offer_dib)
		formats[n++] = (CLIPRDR_FORMAT){ CF_DIB, NULL };
	if (ch->offer_files)
		formats[n++] = (CLIPRDR_FORMAT){ FMT_FILES, "FileGroupDescriptorW" };
	CLIPRDR_FORMAT_LIST list = { 0 };
	list.numFormats = n;
	list.formats = formats;
	log_event(ch->conn, "clip_announced", "\"formats\":%u", n);
	return ch->cliprdr->ServerFormatList(ch->cliprdr, &list);
}

static void clear_offer(SynthChannels* ch)
{
	free(ch->offer_text);
	free(ch->offer_html);
	free(ch->offer_dib);
	free(ch->offer_files);
	ch->offer_text = ch->offer_html = ch->offer_dib = NULL;
	ch->offer_files = NULL;
	ch->offer_file_count = 0;
}

static void walk(SynthChannels* ch, const char* root, const char* rel)
{
	char dir[2048];
	(void)snprintf(dir, sizeof(dir), "%s%s%s", root, rel[0] ? "/" : "", rel);
	DIR* d = opendir(dir);
	if (!d)
		return;
	struct dirent* de = NULL;
	while ((de = readdir(d)) && ch->offer_file_count < MAX_FILES)
	{
		if (de->d_name[0] == '.')
			continue;
		FileEntry* e = &ch->offer_files[ch->offer_file_count];
		char r[1024];
		(void)snprintf(r, sizeof(r), "%s%s%s", rel, rel[0] ? "/" : "", de->d_name);
		(void)snprintf(e->local, sizeof(e->local), "%s/%s", root, r);
		struct stat st;
		if (stat(e->local, &st) != 0)
			continue;
		(void)snprintf(e->rel, sizeof(e->rel), "%s", r);
		for (char* p = e->rel; *p; p++)
			if (*p == '/')
				*p = '\\';
		e->dir = S_ISDIR(st.st_mode);
		e->size = e->dir ? 0 : (UINT64)st.st_size;
		ch->offer_file_count++;
		if (e->dir)
			walk(ch, root, r);
	}
	closedir(d);
}

static void request_format(SynthChannels* ch, const char* what)
{
	const UINT32 id = client_format_id(ch, what);
	pthread_mutex_lock(&ch->lock);
	(void)snprintf(ch->pending_get, sizeof(ch->pending_get), "%s", what);
	pthread_mutex_unlock(&ch->lock);
	if (id == 0)
	{
		/* The client offers no such format: nothing can be pasted. */
		log_event(ch->conn, "clip_received",
		          "\"format\":\"%s\",\"ok\":false,\"length\":0,\"offered\":false", what);
		ch->pending_get[0] = 0;
		return;
	}
	CLIPRDR_FORMAT_DATA_REQUEST req = { 0 };
	req.requestedFormatId = id;
	if (ch->cliprdr->ServerFormatDataRequest(ch->cliprdr, &req) != CHANNEL_RC_OK)
		log_event(ch->conn, "error", "\"what\":\"data request\"");
}

/* ---- drive ------------------------------------------------------------- */

static UINT cb_device_announce(RdpdrServerContext* context, const RdpdrDevice* device)
{
	SynthChannels* ch = context->data;
	char name[16] = "";
	json_safe(device->PreferredDosName, name, sizeof(name) < 9 ? sizeof(name) : 9);
	log_event(ch->conn, "device_announced", "\"id\":%u,\"type\":%u,\"name\":\"%s\"",
	          device->DeviceId, device->DeviceType, name);
	if (device->DeviceType == RDPDR_DTYP_FILESYSTEM)
	{
		ch->drive_id = device->DeviceId;
		ch->drive_present = TRUE;
	}
	return CHANNEL_RC_OK;
}

static UINT cb_device_remove(RdpdrServerContext* context, UINT32 id, const RdpdrDevice* device)
{
	SynthChannels* ch = context->data;
	WINPR_UNUSED(device);
	log_event(ch->conn, "device_removed", "\"id\":%u", id);
	if (id == ch->drive_id)
		ch->drive_present = FALSE;
	return CHANNEL_RC_OK;
}

static UINT cb_drive_create(RdpdrServerContext* context, const RdpdrDevice* device)
{
	WINPR_UNUSED(context);
	WINPR_UNUSED(device);
	return CHANNEL_RC_OK;
}

static UINT cb_drive_delete(RdpdrServerContext* context, UINT32 id)
{
	WINPR_UNUSED(context);
	WINPR_UNUSED(id);
	return CHANNEL_RC_OK;
}

#define CB_OPEN ((void*)1)
#define CB_COPY ((void*)2)

static void copy_end(SynthChannels* ch, const char* how, UINT32 status)
{
	char sha[65] = "";
	BYTE d[32] = { 0 };
	if (ch->copy_hash)
	{
		if (winpr_Digest_Final(ch->copy_hash, d, sizeof(d)))
			for (size_t i = 0; i < 32; i++)
				(void)sprintf(sha + 2 * i, "%02x", d[i]);
		winpr_Digest_Free(ch->copy_hash);
		ch->copy_hash = NULL;
	}
	if (ch->copy_fd >= 0)
		close(ch->copy_fd);
	ch->copy_fd = -1;
	ch->copy_state = 0;
	log_event(ch->conn, "drive_copy", "\"result\":\"%s\",\"status\":%u,\"bytes\":%llu,\"sha256\":\"%s\"",
	          how, status, (unsigned long long)ch->copy_pos, how[0] == 'c' ? sha : "");
}

static void cb_open_complete(RdpdrServerContext* context, void* cb, UINT32 status, UINT32 dev,
                             UINT32 file)
{
	SynthChannels* ch = context->data;
	WINPR_UNUSED(dev);
	if (cb == CB_OPEN)
	{
		ch->open_file = status == 0;
		ch->open_file_id = file;
		log_event(ch->conn, "drive_open", "\"status\":%u,\"file\":%u", status, file);
		return;
	}
	if (status != 0)
	{
		copy_end(ch, "failed", status);
		return;
	}
	ch->copy_file_id = file;
	ch->copy_state = 2;
	ch->copy_pos = 0;
	if (context->DriveReadFileEx(context, CB_COPY, ch->drive_id, file, 65536, 0) != CHANNEL_RC_OK)
		copy_end(ch, "failed", 1);
}

static void cb_read_complete(RdpdrServerContext* context, void* cb, UINT32 status,
                             const char* buffer, UINT32 length)
{
	SynthChannels* ch = context->data;
	if (cb == CB_OPEN)
	{
		log_event(ch->conn, "drive_read", "\"status\":%u,\"length\":%u", status, length);
		return;
	}
	if (ch->copy_state != 2)
		return;
	if (status != 0)
	{
		copy_end(ch, "failed", status);
		return;
	}
	if (length == 0)
	{
		copy_end(ch, "complete", 0);
		return;
	}
	if (ch->copy_hash)
		(void)winpr_Digest_Update(ch->copy_hash, (const BYTE*)buffer, length);
	if (ch->copy_fd >= 0)
		(void)write(ch->copy_fd, buffer, length);
	ch->copy_pos += length;
	log_event(ch->conn, "drive_progress", "\"bytes\":%llu", (unsigned long long)ch->copy_pos);
	/* A slow copy, so that the switch can stop it in the middle. */
	usleep(20000);
	if (context->DriveReadFileEx(context, CB_COPY, ch->drive_id, ch->copy_file_id, 65536,
	                             ch->copy_pos) != CHANNEL_RC_OK)
		copy_end(ch, "failed", 2);
}

static void cb_close_complete(RdpdrServerContext* context, void* cb, UINT32 status)
{
	WINPR_UNUSED(context);
	WINPR_UNUSED(cb);
	WINPR_UNUSED(status);
}

/* ---- graphics ------------------------------------------------------------ */

static BOOL is_gfx(const SynthChannels* ch)
{
	return strcmp(ch->codec, "none") != 0;
}

static UINT cb_caps_advertise(RdpgfxServerContext* context, const RDPGFX_CAPS_ADVERTISE_PDU* adv)
{
	SynthChannels* ch = context->custom;
	const RDPGFX_CAPSET* best = NULL;
	char versions[512] = "";
	for (UINT16 i = 0; i < adv->capsSetCount; i++)
	{
		const RDPGFX_CAPSET* c = &adv->capsSets[i];
		char one[32];
		(void)snprintf(one, sizeof(one), "%s\"%08x/%x\"", i ? "," : "", c->version, c->flags);
		(void)strncat(versions, one, sizeof(versions) - strlen(versions) - 1);
		/* The highest 10.x version, which is what H.264 444 needs. */
		if ((c->version >> 16) == 0x000A && (!best || c->version > best->version) &&
		    c->version <= RDPGFX_CAPVERSION_107)
			best = c;
	}
	if (!best && adv->capsSetCount > 0)
		best = &adv->capsSets[0];
	if (!best)
		return ERROR_INTERNAL_ERROR;
	RDPGFX_CAPSET confirm = *best;
	ch->gfx_version = confirm.version;
	log_event(ch->conn, "gfx_caps", "\"advertised\":[%s],\"confirmed\":\"%08x\",\"flags\":%u",
	          versions, confirm.version, confirm.flags);
	RDPGFX_CAPS_CONFIRM_PDU pdu = { .capsSet = &confirm };
	return context->CapsConfirm(context, &pdu);
}

static UINT cb_frame_ack(RdpgfxServerContext* context, const RDPGFX_FRAME_ACKNOWLEDGE_PDU* ack)
{
	WINPR_UNUSED(context);
	WINPR_UNUSED(ack);
	return CHANNEL_RC_OK;
}

static BOOL encoders_reset(SynthChannels* ch, UINT32 w, UINT32 h)
{
	ch->enc_width = w;
	ch->enc_height = h;
	if (strcmp(ch->codec, "avc420") == 0 || strcmp(ch->codec, "avc444") == 0)
	{
		/* A new encoder for each size: reusing one after a size change
		 * crashed this server with AVC444 (h264_context_reset). */
		h264_context_free(ch->h264);
		ch->h264 = NULL;
		{
			ch->h264 = h264_context_new(TRUE);
			if (!ch->h264)
				return FALSE;
		}
		if (!h264_context_reset(ch->h264, w, h) ||
		    !h264_context_set_option(ch->h264, H264_CONTEXT_OPTION_RATECONTROL,
		                             H264_RATECONTROL_VBR) ||
		    !h264_context_set_option(ch->h264, H264_CONTEXT_OPTION_BITRATE, 10000000) ||
		    !h264_context_set_option(ch->h264, H264_CONTEXT_OPTION_FRAMERATE, 60))
			return FALSE;
	}
	else if (strcmp(ch->codec, "rfx") == 0)
	{
		if (!ch->rfx)
		{
			ch->rfx = rfx_context_new_ex(TRUE, 0);
			if (!ch->rfx)
				return FALSE;
		}
		if (!rfx_context_reset(ch->rfx, w, h) || !rfx_context_set_mode(ch->rfx, RLGR3))
			return FALSE;
		rfx_context_set_pixel_format(ch->rfx, PIXEL_FORMAT_BGRX32);
	}
	else if (strcmp(ch->codec, "progressive") == 0)
	{
		if (!ch->progressive)
		{
			ch->progressive = progressive_context_new(TRUE);
			if (!ch->progressive)
				return FALSE;
		}
		if (!progressive_context_reset(ch->progressive))
			return FALSE;
	}
	return TRUE;
}

BOOL channels_gfx_reset(SynthChannels* ch, const SynthFrame* f)
{
	RdpgfxServerContext* g = ch->gfx;
	if (!g || !ch->gfx_opened || ch->gfx_version == 0)
		return FALSE;
	if (ch->surface_id)
	{
		const RDPGFX_DELETE_SURFACE_PDU del = { .surfaceId = ch->surface_id };
		if (g->DeleteSurface(g, &del) != CHANNEL_RC_OK)
			return FALSE;
	}
	MONITOR_DEF mon = { .left = 0,
		                .top = 0,
		                .right = (INT32)f->width - 1,
		                .bottom = (INT32)f->height - 1,
		                .flags = MONITOR_PRIMARY };
	const RDPGFX_RESET_GRAPHICS_PDU reset = {
		.width = f->width, .height = f->height, .monitorCount = 1, .monitorDefArray = &mon
	};
	if (g->ResetGraphics(g, &reset) != CHANNEL_RC_OK)
		return FALSE;
	ch->surface_id++;
	const RDPGFX_CREATE_SURFACE_PDU create = { .surfaceId = ch->surface_id,
		                                       .width = (UINT16)f->width,
		                                       .height = (UINT16)f->height,
		                                       .pixelFormat = GFX_PIXEL_FORMAT_XRGB_8888 };
	if (g->CreateSurface(g, &create) != CHANNEL_RC_OK)
		return FALSE;
	const RDPGFX_MAP_SURFACE_TO_OUTPUT_PDU map = { .surfaceId = ch->surface_id };
	if (g->MapSurfaceToOutput(g, &map) != CHANNEL_RC_OK)
		return FALSE;
	if (!encoders_reset(ch, f->width, f->height))
	{
		log_event(ch->conn, "error", "\"what\":\"encoder %s\"", ch->codec);
		return FALSE;
	}
	ch->gfx_ready = TRUE;
	log_event(ch->conn, "gfx_surface", "\"surface\":%u,\"width\":%u,\"height\":%u,\"codec\":\"%s\"",
	          ch->surface_id, f->width, f->height, ch->codec);
	return channels_gfx_frame(ch, f, 0, 0, f->width, f->height);
}

BOOL channels_gfx_ready(SynthChannels* ch)
{
	return ch && ch->gfx_ready;
}

static UINT send_cmd(SynthChannels* ch, RDPGFX_SURFACE_COMMAND* cmd)
{
	RDPGFX_START_FRAME_PDU start = { .timestamp = (UINT32)tick_ms(), .frameId = ++ch->frame_id };
	RDPGFX_END_FRAME_PDU end = { .frameId = ch->frame_id };
	return ch->gfx->SurfaceFrameCommand(ch->gfx, cmd, &start, &end);
}

BOOL channels_gfx_frame(SynthChannels* ch, const SynthFrame* f, UINT32 x, UINT32 y, UINT32 w,
                        UINT32 h)
{
	if (!ch->gfx_ready)
		return FALSE;
	RDPGFX_SURFACE_COMMAND cmd = { 0 };
	cmd.surfaceId = ch->surface_id;
	cmd.format = PIXEL_FORMAT_BGRX32;
	UINT rc = CHANNEL_RC_OK;
	if (strcmp(ch->codec, "avc420") == 0 || strcmp(ch->codec, "avc444") == 0)
	{
		/* H.264 encodes the whole surface; the region names what changed. */
		cmd.left = 0;
		cmd.top = 0;
		cmd.right = f->width;
		cmd.bottom = f->height;
		cmd.width = f->width;
		cmd.height = f->height;
		RECTANGLE_16 rect = { (UINT16)x, (UINT16)y, (UINT16)(x + w), (UINT16)(y + h) };
		if (strcmp(ch->codec, "avc420") == 0)
		{
			RDPGFX_AVC420_BITMAP_STREAM avc = { 0 };
			const INT32 r = avc420_compress(ch->h264, f->data, PIXEL_FORMAT_BGRX32, f->stride,
			                                f->width, f->height, &rect, &avc.data, &avc.length,
			                                &avc.meta);
			if (r < 0)
				return FALSE;
			if (r > 0)
			{
				cmd.codecId = RDPGFX_CODECID_AVC420;
				cmd.extra = &avc;
				rc = send_cmd(ch, &cmd);
			}
			free_h264_metablock(&avc.meta);
		}
		else
		{
			RDPGFX_AVC444_BITMAP_STREAM avc = { 0 };
			const INT32 r = avc444_compress(
			    ch->h264, f->data, PIXEL_FORMAT_BGRX32, f->stride, f->width, f->height, 1, &rect,
			    &avc.LC, &avc.bitstream[0].data, &avc.bitstream[0].length, &avc.bitstream[1].data,
			    &avc.bitstream[1].length, &avc.bitstream[0].meta, &avc.bitstream[1].meta);
			if (r < 0)
				return FALSE;
			if (r > 0)
			{
				avc.cbAvc420EncodedBitstream1 =
				    4 + 10 * avc.bitstream[0].meta.numRegionRects + avc.bitstream[0].length;
				cmd.codecId = RDPGFX_CODECID_AVC444;
				cmd.extra = &avc;
				rc = send_cmd(ch, &cmd);
			}
			free_h264_metablock(&avc.bitstream[0].meta);
			free_h264_metablock(&avc.bitstream[1].meta);
		}
	}
	else if (strcmp(ch->codec, "progressive") == 0)
	{
		cmd.left = 0;
		cmd.top = 0;
		cmd.right = f->width;
		cmd.bottom = f->height;
		cmd.width = f->width;
		cmd.height = f->height;
		REGION16 region;
		region16_init(&region);
		RECTANGLE_16 rect = { (UINT16)x, (UINT16)y, (UINT16)(x + w), (UINT16)(y + h) };
		(void)region16_union_rect(&region, &region, &rect);
		const int r = progressive_compress(ch->progressive, f->data, f->stride * f->height,
		                                   PIXEL_FORMAT_BGRX32, f->width, f->height, f->stride,
		                                   &region, &cmd.data, &cmd.length);
		region16_uninit(&region);
		if (r < 0)
			return FALSE;
		if (r > 0)
		{
			cmd.codecId = RDPGFX_CODECID_CAPROGRESSIVE;
			rc = send_cmd(ch, &cmd);
		}
	}
	else if (strcmp(ch->codec, "rfx") == 0)
	{
		wStream* s = Stream_New(NULL, 4096);
		RFX_RECT rect = { (UINT16)x, (UINT16)y, (UINT16)w, (UINT16)h };
		if (!s || !rfx_compose_message(ch->rfx, s, &rect, 1, f->data, f->width, f->height,
		                               f->stride))
		{
			Stream_Free(s, TRUE);
			return FALSE;
		}
		cmd.codecId = RDPGFX_CODECID_CAVIDEO;
		cmd.left = 0;
		cmd.top = 0;
		cmd.right = f->width;
		cmd.bottom = f->height;
		cmd.width = f->width;
		cmd.height = f->height;
		cmd.data = Stream_Buffer(s);
		cmd.length = (UINT32)Stream_GetPosition(s);
		rc = send_cmd(ch, &cmd);
		Stream_Free(s, TRUE);
	}
	else
	{
		/* gfx-raw: uncompressed rectangles */
		BYTE* buf = malloc((size_t)w * h * 4);
		if (!buf)
			return FALSE;
		for (UINT32 row = 0; row < h; row++)
			memcpy(buf + (size_t)row * w * 4, f->data + (size_t)(y + row) * f->stride + x * 4,
			       (size_t)w * 4);
		cmd.codecId = RDPGFX_CODECID_UNCOMPRESSED;
		cmd.left = x;
		cmd.top = y;
		cmd.right = x + w;
		cmd.bottom = y + h;
		cmd.width = w;
		cmd.height = h;
		cmd.data = buf;
		cmd.length = w * h * 4;
		rc = send_cmd(ch, &cmd);
		free(buf);
	}
	return rc == CHANNEL_RC_OK;
}

static UINT cb_monitor_layout(DispServerContext* context,
                              const DISPLAY_CONTROL_MONITOR_LAYOUT_PDU* pdu)
{
	SynthChannels* ch = context->custom;
	if (pdu->NumMonitors < 1)
		return CHANNEL_RC_OK;
	const DISPLAY_CONTROL_MONITOR_LAYOUT* m = &pdu->Monitors[0];
	log_event(ch->conn, "monitor_layout",
	          "\"monitors\":%u,\"width\":%u,\"height\":%u,\"desktop_scale\":%u,\"device_scale\":%u",
	          pdu->NumMonitors, m->Width, m->Height, m->DesktopScaleFactor, m->DeviceScaleFactor);
	if (ch->resize && !ch->resize(ch->client, m->Width & ~1u, m->Height & ~1u))
		log_event(ch->conn, "error", "\"what\":\"resize\"");
	return CHANNEL_RC_OK;
}

/* ---- lifetime ------------------------------------------------------------ */

SynthChannels* channels_new(freerdp_peer* client, int conn, const char* codec, const char* inbox,
                            SynthResize resize)
{
	SynthChannels* ch = calloc(1, sizeof(SynthChannels));
	if (!ch)
		return NULL;
	ch->client = client;
	ch->conn = conn;
	ch->resize = resize;
	ch->in_fd = -1;
	ch->copy_fd = -1;
	pthread_mutex_init(&ch->lock, NULL);
	(void)snprintf(ch->codec, sizeof(ch->codec), "%s", codec ? codec : "none");
	(void)snprintf(ch->inbox, sizeof(ch->inbox), "%s", inbox ? inbox : "/dev/null");
	ch->vcm = WTSOpenServerA((LPSTR)client->context);
	if (!ch->vcm || ch->vcm == INVALID_HANDLE_VALUE)
	{
		free(ch);
		return NULL;
	}

	ch->cliprdr = cliprdr_server_context_new(ch->vcm);
	if (ch->cliprdr)
	{
		CliprdrServerContext* c = ch->cliprdr;
		c->custom = ch;
		c->rdpcontext = client->context;
		c->useLongFormatNames = TRUE;
		c->streamFileClipEnabled = TRUE;
		c->fileClipNoFilePaths = TRUE;
		c->canLockClipData = FALSE;
		c->hasHugeFileSupport = TRUE;
		c->autoInitializationSequence = TRUE;
		c->ClientCapabilities = cb_client_caps;
		c->ClientFormatList = cb_client_format_list;
		c->ClientFormatListResponse = cb_client_format_list_response;
		c->ClientFormatDataRequest = cb_client_data_request;
		c->ClientFormatDataResponse = cb_client_data_response;
		c->ClientFileContentsRequest = cb_client_file_request;
		c->ClientFileContentsResponse = cb_client_file_response;
		c->ClientLockClipboardData = cb_lock;
		c->ClientUnlockClipboardData = cb_unlock;
	}

	ch->rdpdr = rdpdr_server_context_new(ch->vcm);
	if (ch->rdpdr)
	{
		RdpdrServerContext* r = ch->rdpdr;
		r->data = ch;
		r->rdpcontext = client->context;
		/* The server accepts every kind, so that the log shows what the
		 * client offers. */
		r->supported = RDPDR_DTYP_FILESYSTEM | RDPDR_DTYP_PRINT | RDPDR_DTYP_SERIAL |
		               RDPDR_DTYP_PARALLEL | RDPDR_DTYP_SMARTCARD;
		r->ReceiveDeviceAnnounce = cb_device_announce;
		r->ReceiveDeviceRemove = cb_device_remove;
		r->OnDriveCreate = cb_drive_create;
		r->OnDriveDelete = cb_drive_delete;
		r->OnDriveOpenFileComplete = cb_open_complete;
		r->OnDriveReadFileComplete = cb_read_complete;
		r->OnDriveCloseFileComplete = cb_close_complete;
	}

	ch->disp = disp_server_context_new(ch->vcm);
	if (ch->disp)
	{
		ch->disp->custom = ch;
		ch->disp->rdpcontext = client->context;
		ch->disp->MaxNumMonitors = 1;
		ch->disp->MaxMonitorAreaFactorA = 8192;
		ch->disp->MaxMonitorAreaFactorB = 8192;
		ch->disp->DispMonitorLayout = cb_monitor_layout;
	}

	if (is_gfx(ch))
	{
		ch->gfx = rdpgfx_server_context_new(ch->vcm);
		if (ch->gfx)
		{
			ch->gfx->custom = ch;
			ch->gfx->rdpcontext = client->context;
			ch->gfx->CapsAdvertise = cb_caps_advertise;
			ch->gfx->FrameAcknowledge = cb_frame_ack;
		}
	}
	return ch;
}

void channels_free(SynthChannels* ch)
{
	if (!ch)
		return;
	for (size_t i = 0; i < PROBE_COUNT; i++)
		if (ch->probes[i])
			(void)WTSVirtualChannelClose(ch->probes[i]);
	if (ch->gfx)
	{
		if (ch->gfx_opened)
			(void)ch->gfx->Close(ch->gfx);
		rdpgfx_server_context_free(ch->gfx);
	}
	if (ch->disp)
	{
		if (ch->disp_opened)
			(void)ch->disp->Close(ch->disp);
		disp_server_context_free(ch->disp);
	}
	if (ch->cliprdr)
	{
		if (ch->cliprdr_started)
			(void)ch->cliprdr->Stop(ch->cliprdr);
		cliprdr_server_context_free(ch->cliprdr);
	}
	if (ch->rdpdr)
	{
		if (ch->rdpdr_started)
			(void)ch->rdpdr->Stop(ch->rdpdr);
		rdpdr_server_context_free(ch->rdpdr);
	}
	h264_context_free(ch->h264);
	rfx_context_free(ch->rfx);
	progressive_context_free(ch->progressive);
	clear_offer(ch);
	free(ch->in_files);
	if (ch->in_fd >= 0)
		close(ch->in_fd);
	if (ch->copy_fd >= 0)
		close(ch->copy_fd);
	if (ch->copy_hash)
		winpr_Digest_Free(ch->copy_hash);
	WTSCloseServer(ch->vcm);
	pthread_mutex_destroy(&ch->lock);
	free(ch);
}

DWORD channels_handles(SynthChannels* ch, HANDLE* handles, DWORD max)
{
	if (!ch || max < 1)
		return 0;
	handles[0] = WTSVirtualChannelManagerGetEventHandle(ch->vcm);
	return 1;
}

static void log_static_channels(SynthChannels* ch)
{
	const rdpSettings* s = ch->client->context->settings;
	const UINT32 n = freerdp_settings_get_uint32(s, FreeRDP_ChannelCount);
	char names[512] = "";
	for (UINT32 i = 0; i < n; i++)
	{
		const CHANNEL_DEF* def = freerdp_settings_get_pointer_array(s, FreeRDP_ChannelDefArray, i);
		if (!def)
			continue;
		char one[32];
		char safe[16];
		json_safe(def->name, safe, 9);
		(void)snprintf(one, sizeof(one), "%s\"%s\"", i ? "," : "", safe);
		(void)strncat(names, one, sizeof(names) - strlen(names) - 1);
	}
	log_event(ch->conn, "static_channels", "\"names\":[%s]", names);
}

BOOL channels_check(SynthChannels* ch, BOOL activated)
{
	if (!ch)
		return TRUE;
	/* Static channel servers start once the session is active: cliprdr
	 * speaks first, and data before the end of licensing makes the client
	 * fail the connection. */
	if (activated && !ch->cliprdr_started && ch->cliprdr &&
	    WTSVirtualChannelManagerIsChannelJoined(ch->vcm, CLIPRDR_SVC_CHANNEL_NAME))
	{
		log_static_channels(ch);
		ch->cliprdr_started = ch->cliprdr->Start(ch->cliprdr) == CHANNEL_RC_OK;
		log_event(ch->conn, "cliprdr_started", "\"ok\":%s", ch->cliprdr_started ? "true" : "false");
	}
	if (activated && !ch->rdpdr_started && ch->rdpdr &&
	    WTSVirtualChannelManagerIsChannelJoined(ch->vcm, RDPDR_SVC_CHANNEL_NAME))
	{
		ch->rdpdr_started = ch->rdpdr->Start(ch->rdpdr) == CHANNEL_RC_OK;
		log_event(ch->conn, "rdpdr_started", "\"ok\":%s", ch->rdpdr_started ? "true" : "false");
	}
	if (WTSVirtualChannelManagerIsChannelJoined(ch->vcm, DRDYNVC_SVC_CHANNEL_NAME) &&
	    WTSVirtualChannelManagerGetDrdynvcState(ch->vcm) == DRDYNVC_STATE_READY)
	{
		if (ch->disp && !ch->disp_opened)
		{
			ch->disp_opened = ch->disp->Open(ch->disp) == CHANNEL_RC_OK;
			log_event(ch->conn, "disp_opened", "\"ok\":%s", ch->disp_opened ? "true" : "false");
		}
		if (ch->gfx && !ch->gfx_opened)
		{
			ch->gfx_opened = ch->gfx->Open(ch->gfx);
			log_event(ch->conn, "gfx_opened", "\"ok\":%s", ch->gfx_opened ? "true" : "false");
		}
		if (!ch->probes_opened_at)
		{
			ch->probes_opened_at = tick_ms();
			for (size_t i = 0; i < PROBE_COUNT; i++)
				ch->probes[i] = WTSVirtualChannelOpenEx(WTS_CURRENT_SESSION, (LPSTR)PROBE_DVCS[i],
				                                        WTS_CHANNEL_OPTION_DYNAMIC);
		}
	}
	if (ch->probes_opened_at)
	{
		for (size_t i = 0; i < PROBE_COUNT; i++)
		{
			if (ch->probe_done[i])
				continue;
			BOOL ready = FALSE;
			if (ch->probes[i])
			{
				void* buf = NULL;
				DWORD len = 0;
				if (WTSVirtualChannelQuery(ch->probes[i], WTSVirtualChannelReady, &buf, &len) &&
				    buf)
					ready = *(BOOL*)buf;
				WTSFreeMemory(buf);
			}
			if (ready || tick_ms() - ch->probes_opened_at > 2000)
			{
				ch->probe_done[i] = TRUE;
				log_event(ch->conn, "dvc_probe", "\"name\":\"%s\",\"opened\":%s", PROBE_DVCS[i],
				          ready ? "true" : "false");
			}
		}
	}
	/* WTSVirtualChannelManagerOpen tries to open drdynvc once only: called
	 * before the client joined it, it never sends the capabilities. So the
	 * manager opens it only once the session is active and drdynvc joined
	 * (server.c, WTSVirtualChannelManagerOpen, 3.34.0). */
	const BOOL open = activated &&
	                  WTSVirtualChannelManagerIsChannelJoined(ch->vcm, DRDYNVC_SVC_CHANNEL_NAME);
	return WTSVirtualChannelManagerCheckFileDescriptorEx(ch->vcm, open);
}

static void drive_copy(SynthChannels* ch, const char* path)
{
	if (!ch->rdpdr || ch->copy_state)
		return;
	char name[256];
	json_safe(path, name, sizeof(name));
	for (char* p = name; *p; p++)
		if (*p == '\\' || *p == '/')
			*p = '_';
	char out[1400];
	(void)snprintf(out, sizeof(out), "%s/drive-%s", ch->inbox, name);
	ch->copy_fd = open(out, O_WRONLY | O_CREAT | O_TRUNC, 0600);
	ch->copy_hash = winpr_Digest_New();
	if (ch->copy_hash && !winpr_Digest_Init(ch->copy_hash, WINPR_MD_SHA256))
	{
		winpr_Digest_Free(ch->copy_hash);
		ch->copy_hash = NULL;
	}
	ch->copy_pos = 0;
	ch->copy_state = 1;
	/* GENERIC_READ, FILE_OPEN */
	if (ch->rdpdr->DriveOpenFile(ch->rdpdr, CB_COPY, ch->drive_id, path, 0x80000000, 1) !=
	    CHANNEL_RC_OK)
		copy_end(ch, "failed", 3);
}

void channels_command(SynthChannels* ch, const char* line)
{
	char verb[32] = "";
	const char* rest = strchr(line, ' ');
	(void)snprintf(verb, sizeof(verb), "%.*s", (int)(rest ? (size_t)(rest - line) : strlen(line)),
	               line);
	rest = rest ? rest + 1 : "";
	log_event(ch->conn, "command", "\"verb\":\"%s\"", verb);
	if (strcmp(verb, "clip-text") == 0 || strcmp(verb, "clip-html") == 0 ||
	    strcmp(verb, "clip-dib") == 0 || strcmp(verb, "clip-files") == 0)
	{
		if (!ch->cliprdr_started)
		{
			log_event(ch->conn, "error", "\"what\":\"no clipboard channel\"");
			return;
		}
		clear_offer(ch);
		if (strcmp(verb, "clip-text") == 0)
		{
			size_t n = 0;
			BYTE* u = unhex(rest, &n);
			size_t wlen = 0;
			WCHAR* w = u ? ConvertUtf8ToWCharAlloc((const char*)u, &wlen) : NULL;
			free(u);
			ch->offer_text = (BYTE*)w;
			ch->offer_text_len = (wlen + 1) * sizeof(WCHAR);
		}
		else if (strcmp(verb, "clip-html") == 0)
		{
			size_t n = 0;
			BYTE* frag = unhex(rest, &n);
			if (!frag)
				return;
			/* CF_HTML: a header with byte offsets, then the document. */
			const char* pre = "<html><body>\r\n<!--StartFragment-->";
			const char* post = "<!--EndFragment-->\r\n</body></html>";
			const char* fmt = "Version:0.9\r\nStartHTML:%010zu\r\nEndHTML:%010zu\r\n"
			                  "StartFragment:%010zu\r\nEndFragment:%010zu\r\n";
			char hdr[256];
			const size_t hlen = (size_t)snprintf(hdr, sizeof(hdr), fmt, (size_t)0, (size_t)0,
			                                     (size_t)0, (size_t)0);
			const size_t sh = hlen, sf = hlen + strlen(pre), ef = sf + n,
			             eh = ef + strlen(post);
			(void)snprintf(hdr, sizeof(hdr), fmt, sh, eh, sf, ef);
			ch->offer_html_len = eh + 1;
			ch->offer_html = calloc(1, ch->offer_html_len);
			if (ch->offer_html)
			{
				memcpy(ch->offer_html, hdr, hlen);
				memcpy(ch->offer_html + hlen, pre, strlen(pre));
				memcpy(ch->offer_html + sf, frag, n);
				memcpy(ch->offer_html + ef, post, strlen(post));
			}
			free(frag);
		}
		else if (strcmp(verb, "clip-dib") == 0)
			ch->offer_dib = read_file(rest, &ch->offer_dib_len);
		else
		{
			ch->offer_files = calloc(MAX_FILES, sizeof(FileEntry));
			ch->offer_file_count = 0;
			if (ch->offer_files)
				walk(ch, rest, "");
			log_event(ch->conn, "clip_files_listed", "\"entries\":%u", ch->offer_file_count);
		}
		(void)announce(ch);
	}
	else if (strcmp(verb, "clip-get") == 0)
	{
		if (ch->cliprdr_started)
			request_format(ch, rest);
	}
	else if (strcmp(verb, "clip-get-files") == 0)
	{
		ch->in_stop_after = (UINT64)strtoull(rest, NULL, 10);
		if (ch->cliprdr_started)
			request_format(ch, "files");
	}
	else if (strcmp(verb, "drive-open") == 0)
	{
		if (ch->rdpdr && ch->rdpdr->DriveOpenFile(ch->rdpdr, CB_OPEN, ch->drive_id, rest,
		                                          0x80000000, 1) != CHANNEL_RC_OK)
			log_event(ch->conn, "drive_open", "\"status\":-1");
	}
	else if (strcmp(verb, "drive-read-open") == 0)
	{
		if (ch->rdpdr && ch->rdpdr->DriveReadFileEx(ch->rdpdr, CB_OPEN, ch->drive_id,
		                                            ch->open_file_id, 4096, 0) != CHANNEL_RC_OK)
			log_event(ch->conn, "drive_read", "\"status\":-1,\"length\":0");
	}
	else if (strcmp(verb, "drive-copy") == 0)
		drive_copy(ch, rest);
	else
		log_event(ch->conn, "error", "\"what\":\"unknown command\"");
}
