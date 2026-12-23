#include <dev.h>

#include "quakedef.h"

#define RATE 44100
#define SLICE (RATE / 20)
#define DYNAMIC 8
#define FIRST_STATIC (DYNAMIC + NUM_AMBIENTS)
#define VOICES 128
#define SOUNDS 512

typedef struct {
	sfx_t *sfx;
	unsigned long long at;
	int entity;
	int channel;
	vec3_t origin;
	float volume;
	float falloff;
	int left;
	int right;
} voice_t;

cvar_t bgmvolume = {"bgmvolume", "1", true};
cvar_t volume = {"volume", "0.7", true};

static qboolean ready;
static voice_t voices[VOICES];
static int nvoices = FIRST_STATIC;
static sfx_t sounds[SOUNDS];
static int nsounds;
static double last;
static vec3_t ears, ears_right;

static unsigned int word(const byte *p, int n)
{
	unsigned int v = 0;

	while (n--)
		v = v << 8 | p[n];
	return v;
}

sfxcache_t *S_LoadSound(sfx_t *s)
{
	sfxcache_t *sc = Cache_Check(&s->cache);
	const byte *wav, *data = NULL;
	unsigned int size, at, n = 0;
	int rate = 0, width = 0, loop = -1;

	if (sc)
		return sc;
	wav = COM_LoadTempFile(va("sound/%s", s->name));
	size = com_filesize;
	if (!wav || size < 12 || memcmp(wav, "RIFF", 4)
			|| memcmp(wav + 8, "WAVE", 4))
		return NULL;
	for (at = 12; at + 8 <= size; at += 8 + n + (n & 1)) {
		const byte *p = wav + at + 8;

		n = word(p - 4, 4);
		if (n > size - at - 8)
			n = size - at - 8;
		if (memcmp(p - 8, "fmt ", 4) == 0 && n >= 16) {
			if (word(p, 2) != 1 || word(p + 2, 2) != 1)
				return NULL;
			rate = word(p + 4, 4);
			width = word(p + 14, 2) / 8;
		} else if (memcmp(p - 8, "cue ", 4) == 0 && n >= 28) {
			loop = word(p + 24, 4);
		} else if (memcmp(p - 8, "data", 4) == 0) {
			data = p;
			size = n;
			break;
		}
	}
	if (!data || rate < 1000 || rate > 96000 || (width != 1 && width != 2)
			|| size < (unsigned int)width)
		return NULL;
	sc = Cache_Alloc(&s->cache, sizeof *sc + size, s->name);
	if (!sc)
		return NULL;
	sc->length = size / width;
	sc->loopstart = loop >= 0 && loop < sc->length ? loop : -1;
	sc->speed = rate;
	sc->width = width;
	sc->stereo = 0;
	memcpy(sc->data, data, size);
	return sc;
}

static void place(voice_t *v)
{
	vec3_t to;
	float near, side, scale = v->volume * 255;

	if (v->entity == cl.viewentity) {
		v->left = v->right = scale;
		return;
	}
	VectorSubtract(v->origin, ears, to);
	near = 1 - VectorNormalize(to) * v->falloff;
	side = DotProduct(ears_right, to);
	if (near < 0)
		near = 0;
	v->left = scale * near * (1 - side);
	v->right = scale * near * (1 + side);
}

void S_Init(void)
{
	Cvar_RegisterVariable(&volume);
	Cvar_RegisterVariable(&bgmvolume);
	ready = bunix_audio_format(RATE, 2, 16) == 0;
	last = Sys_FloatTime();
	if (ready) {
		voices[DYNAMIC].sfx = S_PrecacheSound("ambience/water1.wav");
		voices[DYNAMIC + 1].sfx = S_PrecacheSound("ambience/wind2.wav");
	}
}

void S_Shutdown(void)
{
	if (ready)
		bunix_audio_stop();
	ready = false;
}

sfx_t *S_PrecacheSound(char *name)
{
	int i;

	if (!ready)
		return NULL;
	for (i = 0; i < nsounds; i++)
		if (strcmp(sounds[i].name, name) == 0)
			return &sounds[i];
	if (nsounds == SOUNDS || strlen(name) >= MAX_QPATH)
		return NULL;
	strcpy(sounds[nsounds].name, name);
	return &sounds[nsounds++];
}

void S_TouchSound(char *name)
{
	S_PrecacheSound(name);
}

void S_StartSound(int entity, int channel, sfx_t *sfx, vec3_t origin,
	float vol, float attenuation)
{
	voice_t *v, *best = NULL;
	unsigned long long most = 0;

	if (!ready || !sfx)
		return;
	for (v = voices; v < voices + DYNAMIC; v++) {
		if (channel != 0 && v->entity == entity
				&& (v->channel == channel || channel == -1)) {
			best = v;
			break;
		}
		if (v->sfx && v->entity == cl.viewentity
				&& entity != cl.viewentity)
			continue;
		if (!v->sfx) {
			best = v;
			most = ~0ull;
		} else if (!best || v->at > most) {
			best = v;
			most = v->at;
		}
	}
	if (!best)
		return;
	best->sfx = sfx;
	best->at = 0;
	best->entity = entity;
	best->channel = channel;
	VectorCopy(origin, best->origin);
	best->volume = vol;
	best->falloff = attenuation / 1000;
	place(best);
}

void S_StaticSound(sfx_t *sfx, vec3_t origin, float vol, float attenuation)
{
	voice_t *v;

	if (!ready || !sfx || nvoices == VOICES)
		return;
	v = &voices[nvoices++];
	memset(v, 0, sizeof *v);
	v->sfx = sfx;
	v->entity = -1;
	VectorCopy(origin, v->origin);
	v->volume = vol / 255;
	v->falloff = attenuation / 64000;
}

void S_StopSound(int entity, int channel)
{
	voice_t *v;

	for (v = voices; v < voices + DYNAMIC; v++)
		if (v->entity == entity && v->channel == channel)
			v->sfx = NULL;
}

void S_StopAllSounds(qboolean clear)
{
	voice_t *v;

	(void)clear;
	for (v = voices; v < voices + DYNAMIC; v++)
		v->sfx = NULL;
	nvoices = FIRST_STATIC;
}

static int sample(const sfxcache_t *sc, int i)
{
	return sc->width == 1 ? (sc->data[i] - 128) << 8
		: (short)word(sc->data + i * 2, 2);
}

static void mix(voice_t *v, int *out, int frames)
{
	const sfxcache_t *sc = S_LoadSound(v->sfx);
	unsigned long long step, end;
	int i;

	if (!sc) {
		v->sfx = NULL;
		return;
	}
	step = ((unsigned long long)sc->speed << 16) / RATE;
	end = (unsigned long long)sc->length << 16;
	for (i = 0; i < frames; i++, v->at += step) {
		int at, now, next;

		if (v->at >= end) {
			if (sc->loopstart < 0) {
				v->sfx = NULL;
				return;
			}
			v->at = (unsigned long long)sc->loopstart << 16;
		}
		if (!v->left && !v->right)
			continue;
		at = v->at >> 16;
		now = sample(sc, at);
		next = at + 1 < sc->length ? sample(sc, at + 1) : now;
		now += (next - now) * (int)(v->at >> 1 & 0x7FFF) >> 15;
		out[i * 2] += now * v->left >> 8;
		out[i * 2 + 1] += now * v->right >> 8;
	}
}

static void ambience(float seconds)
{
	mleaf_t *leaf = cl.worldmodel ? Mod_PointInLeaf(ears, cl.worldmodel) : NULL;
	int i;

	for (i = 0; i < 2; i++) {
		voice_t *v = &voices[DYNAMIC + i];
		float want = leaf ? leaf->ambient_sound_level[i] * 0.3f : 0;
		float change = 100 * seconds;

		if (want < 8)
			want = 0;
		if (fabs(want - v->volume) <= change)
			v->volume = want;
		else
			v->volume += want > v->volume ? change : -change;
		v->left = v->right = v->volume;
	}
}

static void play(void)
{
	static int sum[SLICE * 2];
	static short out[SLICE * 2];
	double now = Sys_FloatTime(), elapsed = now - last;
	int frames, i;

	if (!ready || elapsed < 0.008)
		return;
	last = now;
	if (elapsed > 0.05)
		elapsed = 0.05;
	frames = elapsed * RATE;
	ambience(elapsed);
	memset(sum, 0, sizeof sum);
	for (i = 0; i < nvoices; i++)
		if (voices[i].sfx)
			mix(&voices[i], sum, frames);
	for (i = 0; i < frames * 2; i++) {
		int s = sum[i] * volume.value;
		out[i] = s < -32768 ? -32768 : s > 32767 ? 32767 : s;
	}
	bunix_audio_write(out, frames * 4);
}

void S_Update(vec3_t origin, vec3_t forward, vec3_t right, vec3_t up)
{
	int i;

	(void)forward, (void)up;
	VectorCopy(origin, ears);
	VectorCopy(right, ears_right);
	for (i = 0; i < nvoices; i++)
		if (voices[i].sfx && (i < DYNAMIC || i >= FIRST_STATIC))
			place(&voices[i]);
	play();
}

void S_ExtraUpdate(void)
{
	play();
}

void S_LocalSound(char *name)
{
	S_StartSound(cl.viewentity, -1, S_PrecacheSound(name), vec3_origin, 1, 1);
}

void S_ClearBuffer(void)
{
}

void S_AmbientOff(void)
{
}

void S_AmbientOn(void)
{
}

void S_ClearPrecache(void)
{
}

void S_BeginPrecaching(void)
{
}

void S_EndPrecaching(void)
{
}
