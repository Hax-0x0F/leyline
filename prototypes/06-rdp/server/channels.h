/*
 * Virtual channels of the synthetic server: clipboard (cliprdr), drives
 * (rdpdr), display control (disp), the graphics pipeline (rdpgfx) with
 * FreeRDP's own encoders, and probes of channels that the client must never
 * open. Not Leyline code.
 */
#ifndef SYNTH_CHANNELS_H
#define SYNTH_CHANNELS_H

#include <freerdp/freerdp.h>
#include <freerdp/peer.h>

typedef struct synth_channels SynthChannels;

/* What the server draws, top-down BGRX, owned by the peer. */
typedef struct
{
	BYTE* data;
	UINT32 width;
	UINT32 height;
	UINT32 stride;
} SynthFrame;

/* Called by the channels when the client asks for another desktop size. */
typedef BOOL (*SynthResize)(freerdp_peer* client, UINT32 width, UINT32 height);

void log_event(int conn, const char* event, const char* fmt, ...);
void sha256_hex(const BYTE* data, size_t len, char out[65]);

/* codec: none (no GFX), gfx-raw, planar is not used, avc420, avc444, progressive, rfx */
SynthChannels* channels_new(freerdp_peer* client, int conn, const char* codec, const char* inbox,
                            SynthResize resize);
void channels_free(SynthChannels* ch);
DWORD channels_handles(SynthChannels* ch, HANDLE* handles, DWORD max);
BOOL channels_check(SynthChannels* ch, BOOL activated);
/* TRUE while the graphics pipeline is open and its surface exists. */
BOOL channels_gfx_ready(SynthChannels* ch);
BOOL channels_gfx_frame(SynthChannels* ch, const SynthFrame* f, UINT32 x, UINT32 y, UINT32 w,
                        UINT32 h);
/* A new desktop size: the GFX surface is made again. */
BOOL channels_gfx_reset(SynthChannels* ch, const SynthFrame* f);
void channels_command(SynthChannels* ch, const char* line);

#endif
