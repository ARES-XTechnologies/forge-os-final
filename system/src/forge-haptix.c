/*
 * haptiX — FORGE OS immersive haptics engine (AresX Technologies)
 *
 * Listens to the game's sound as it plays and turns it into touch, for every game and
 * every controller:
 *
 *   - Sound-to-touch: the audio is split into layers (sub-bass, low, mid "crack", footstep
 *     band, voice band). Explosions become heavy thumps, gunshots sharp kicks, engines a
 *     steady purr that follows the revs, footsteps and impacts light taps. Music and voices
 *     are recognised (tonal, steady, speech-band) and left out, so cutscenes don't buzz.
 *   - 3D: the left/right balance of each layer moves the feeling between the grips.
 *   - Premium motors on any pad: an over-drive kick so slow motors spin up instantly, a
 *     floor so small effects are actually felt, a curve tuned per controller type, and
 *     textures (fast amplitude patterns) so one cheap motor can feel like gravel, metal or an
 *     engine. The kernel mixes our effect with the game's own rumble.
 *   - DualSense (USB): true HD haptics through its voice-coil actuators (the controller's
 *     4-channel audio device), with the game's own haptics detected and blended.
 *   - DualSense adaptive triggers: a recoil kick on the right trigger when a shot is heard
 *     while you hold it, unless the game drives the triggers itself.
 *   - Moments: big bursts of action are reported ("MOMENT <score>") so FORGE can save a clip.
 *
 * Build:  cc -O2 -Wall -o forge-haptix forge-haptix.c -lm
 * Usage:  forge-haptix [--mode cinematic|competitive] [--strength 0..2] [--spatial 0|1]
 *                      [--hd 0|1] [--triggers 0|1] [--moments 0|1] [--test file.f32]
 * Output (stdout, one line each): READY, DEVICES <n> HD <0|1>, MOMENT <score>
 *
 * Diagnostics (Settings > haptiX > Controllers):
 *   forge-haptix --list          one line per controller:
 *                                PAD <path>\t<bus usb|bluetooth|other>\t<rumble 0|1>\t<vid:pid>\t<name>
 *                                (rumble 0 with a reason: PAD ... then NOTE <path> <why>)
 *   forge-haptix --pulse <path>  play a short test vibration on one controller:
 *                                PULSE OK | PULSE FAIL <reason>
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/hidraw.h>
#include <linux/input.h>
#include <math.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define RATE 48000
#define BLOCK 240                 /* 5 ms */
#define DT ((float)BLOCK / RATE)
#define MAXDEV 8
#define BITS_PER_LONG (sizeof(long) * 8)
#define TEST_BIT(b, a) ((a[(b) / BITS_PER_LONG] >> ((b) % BITS_PER_LONG)) & 1)

/* ------------------------------------------------------------------ options */
static int opt_competitive = 0, opt_spatial = 1, opt_hd = 1, opt_triggers = 1, opt_moments = 1;
static float opt_strength = 1.0f;
static const char *opt_test = NULL;
static volatile sig_atomic_t running = 1;

static void on_signal(int s) { (void)s; running = 0; }
static double now_s(void) {
	struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts);
	return ts.tv_sec + ts.tv_nsec * 1e-9;
}
static float clampf(float v, float a, float b) { return v < a ? a : (v > b ? b : v); }
static float coef(float tau) { return expf(-DT / tau); }

/* ------------------------------------------------------------------ biquad (RBJ) */
typedef struct { float b0, b1, b2, a1, a2, z1, z2; } Biquad;

static void bq_set(Biquad *f, int type, float freq, float q) {
	float w0 = 2.0f * (float)M_PI * freq / RATE, cw = cosf(w0), sw = sinf(w0);
	float al = sw / (2.0f * q), b0, b1, b2, a0, a1, a2;
	if (type == 0) {            /* low-pass */
		b0 = (1 - cw) / 2; b1 = 1 - cw; b2 = (1 - cw) / 2;
	} else if (type == 1) {     /* high-pass */
		b0 = (1 + cw) / 2; b1 = -(1 + cw); b2 = (1 + cw) / 2;
	} else {                    /* band-pass (constant peak gain) */
		b0 = al; b1 = 0; b2 = -al;
	}
	a0 = 1 + al; a1 = -2 * cw; a2 = 1 - al;
	f->b0 = b0 / a0; f->b1 = b1 / a0; f->b2 = b2 / a0; f->a1 = a1 / a0; f->a2 = a2 / a0;
	f->z1 = f->z2 = 0;
}
static inline float bq(Biquad *f, float x) {
	float y = f->b0 * x + f->z1;
	f->z1 = f->b1 * x - f->a1 * y + f->z2;
	f->z2 = f->b2 * x - f->a2 * y;
	return y;
}

/* ------------------------------------------------------------------ analysis */
enum { B_SUB, B_LOW, B_MID, B_FOOT, B_VOICE, NB };
typedef struct {
	Biquad f[2][NB][2];        /* [channel][band][cascade] */
	float fast[2][NB], slow[2][NB];
	float loud;                /* long-term loudness for auto gain */
	float sub_peak, sub_rms;   /* crest factor of the sub band (noise vs tone) */
	float noisy;               /* 0 tonal (music/voice) .. 1 noisy (explosions, engines) */
	float zc_rate;             /* low band zero crossings per second (engine pitch) */
	float prev_low;
	/* impulses */
	float imp_boom, imp_shot, imp_tap;
	double last_shot, last_boom, last_tap;
	float pan[NB];
	/* moments */
	float action;              /* decaying sum of event strength */
	double last_moment;
	int events_window;
	double window_start;
	/* waveform for HD haptics */
	float hd_l[BLOCK], hd_r[BLOCK];
	float burst_phase, burst_env, burst_freq;
	double clock;              /* stream time (seconds of audio processed) */
	float ring_pk[4], ring_sq[4];
	int ring_i;
	float noisy_now, noisy_prev, noisy_prev2;
} Analyzer;

static void an_init(Analyzer *a) {
	memset(a, 0, sizeof(*a));
	for (int c = 0; c < 2; c++) {
		bq_set(&a->f[c][B_SUB][0], 0, 95, 0.707f);  bq_set(&a->f[c][B_SUB][1], 0, 95, 0.707f);
		bq_set(&a->f[c][B_LOW][0], 2, 170, 0.9f);   bq_set(&a->f[c][B_LOW][1], 1, 70, 0.707f);
		bq_set(&a->f[c][B_MID][0], 2, 2600, 0.8f);  bq_set(&a->f[c][B_MID][1], 1, 900, 0.707f);
		bq_set(&a->f[c][B_FOOT][0], 2, 520, 1.3f);  bq_set(&a->f[c][B_FOOT][1], 1, 200, 0.707f);
		bq_set(&a->f[c][B_VOICE][0], 2, 1100, 0.65f); bq_set(&a->f[c][B_VOICE][1], 1, 280, 0.707f);
	}
	a->loud = 0.05f;
	a->noisy = 0.5f;
	a->window_start = 0;
	a->last_moment = -1000;
}

/* Motor targets produced by one block of audio (0..1). */
typedef struct { float heavy_l, heavy_r, light_l, light_r, texture; int shot, boom; } Feel;

static void an_block(Analyzer *a, const float *in, Feel *out) {
	float e[2][NB] = {{0}}, lowsig[2][BLOCK];
	float sub_pk = 0, sub_sq = 0, mono_sq = 0;
	int zc = 0;
	for (int i = 0; i < BLOCK; i++) {
		for (int c = 0; c < 2; c++) {
			float x = in[i * 2 + c];
			for (int b = 0; b < NB; b++) {
				float y = bq(&a->f[c][b][1], bq(&a->f[c][b][0], x));
				e[c][b] += y * y;
				if (b == B_LOW) lowsig[c][i] = y;
				if (b == B_SUB) {
					float ay = fabsf(y);
					if (ay > sub_pk) sub_pk = ay;
					sub_sq += y * y;
				}
			}
			mono_sq += x * x;
		}
		float lm = lowsig[0][i] + lowsig[1][i];
		if ((lm > 0) != (a->prev_low > 0)) zc++;
		a->prev_low = lm;
	}
	/* auto gain: everything is judged relative to how loud the game usually is */
	float mono_rms = sqrtf(mono_sq / (BLOCK * 2));
	float lc = mono_rms > a->loud ? coef(2.0f) : coef(8.0f);
	a->loud = lc * a->loud + (1 - lc) * mono_rms;
	float norm = clampf(0.6f / fmaxf(a->loud, 0.002f), 2.0f, 120.0f);
	int silent = mono_rms < 0.0008f;

	float zr = zc / DT / 2.0f;
	a->zc_rate = 0.9f * a->zc_rate + 0.1f * zr;
	/* crest factor of the sub band over the last 20 ms (one full cycle of the lowest bass):
	   a pure tone (music bass) is ~1.4, rumble and explosions (noise) are 2.5+ */
	a->ring_pk[a->ring_i] = sub_pk;
	a->ring_sq[a->ring_i] = sub_sq;
	a->ring_i = (a->ring_i + 1) & 3;
	float pk4 = 0, sq4 = 0, sqmin = 1e30f, sqmax = 0;
	for (int i = 0; i < 4; i++) {
		pk4 = fmaxf(pk4, a->ring_pk[i]); sq4 += a->ring_sq[i];
		sqmin = fminf(sqmin, a->ring_sq[i]); sqmax = fmaxf(sqmax, a->ring_sq[i]);
	}
	float rms4 = sqrtf(sq4 / (BLOCK * 8));
	float crest = rms4 > 1e-6f ? pk4 / rms4 : 0.0f;
	/* only judge once the sound has filled the whole window (a tone starting looks "spiky") */
	float noisy_now = (rms4 > 1e-5f && sqmin > 0.08f * sqmax) ? clampf((crest - 1.5f) / 1.0f, 0, 1) : a->noisy_now * 0.5f;
	a->noisy_prev = a->noisy_now;
	a->noisy_now = noisy_now;
	float noisy_held = fminf(noisy_now, fminf(a->noisy_prev, a->noisy_prev2));   /* noisy for 3 blocks */
	a->noisy_prev2 = a->noisy_prev;
	a->noisy = 0.97f * a->noisy + 0.03f * noisy_now;

	float fa = coef(0.003f), fr = coef(0.045f), sa = coef(0.5f);
	float lvl[NB];
	for (int b = 0; b < NB; b++) {
		for (int c = 0; c < 2; c++) {
			float r = sqrtf(e[c][b] / BLOCK) * norm;
			float k = r > a->fast[c][b] ? fa : fr;
			a->fast[c][b] = k * a->fast[c][b] + (1 - k) * r;
			a->slow[c][b] = sa * a->slow[c][b] + (1 - sa) * r;
		}
		float L = a->fast[0][b], R = a->fast[1][b];
		lvl[b] = 0.5f * (L + R);
		a->pan[b] = (L - R) / fmaxf(L + R, 1e-6f);   /* +1 left .. -1 right */
	}
	float slow_sub = 0.5f * (a->slow[0][B_SUB] + a->slow[1][B_SUB]);
	float slow_mid = 0.5f * (a->slow[0][B_MID] + a->slow[1][B_MID]);
	float slow_foot = 0.5f * (a->slow[0][B_FOOT] + a->slow[1][B_FOOT]);
	float slow_voice = 0.5f * (a->slow[0][B_VOICE] + a->slow[1][B_VOICE]);
	a->clock += DT;
	double t = a->clock;

	/* speech: voice band dominates and there's little low end */
	float speech = clampf((slow_voice - 1.6f * (slow_sub + 0.5f * slow_mid)) / fmaxf(slow_voice, 1e-4f), 0, 1);

	/* onsets: a layer jumping well above its own recent average */
	float on_sub = (lvl[B_SUB] - 1.8f * slow_sub) / fmaxf(slow_sub + 0.05f, 0.05f);
	float on_mid = (lvl[B_MID] - 2.2f * slow_mid) / fmaxf(slow_mid + 0.04f, 0.04f);
	float on_foot = (lvl[B_FOOT] - 2.0f * slow_foot) / fmaxf(slow_foot + 0.03f, 0.03f);
	out->shot = out->boom = 0;
	if (!silent) {
		/* a boom is broadband noise in the low end; a bass note (tonal) is not */
		if (on_sub > 0.9f && lvl[B_SUB] > 0.25f && noisy_held > 0.3f && t - a->last_boom > 0.18) {
			float s = clampf(0.45f + on_sub * 0.18f, 0, 1);
			a->imp_boom = fmaxf(a->imp_boom, s);
			a->last_boom = t; out->boom = 1;
			a->action += s * 1.4f; a->events_window++;
			a->burst_env = 1.0f; a->burst_freq = 55.0f;
		}
		/* a shot is a sharp, bright crack; a voice starting a word is mostly in the speech band */
		if (on_mid > 1.1f && lvl[B_MID] > 0.18f && lvl[B_VOICE] < 1.5f * lvl[B_MID] && t - a->last_shot > 0.06) {
			float s = clampf(0.35f + on_mid * 0.14f, 0, 1);
			a->imp_shot = fmaxf(a->imp_shot, s);
			a->last_shot = t; out->shot = 1;
			a->action += s; a->events_window++;
			if (a->burst_env < 0.6f) { a->burst_env = 0.8f; a->burst_freq = 150.0f; }
		}
		if (on_foot > 1.2f && lvl[B_FOOT] > 0.08f && t - a->last_tap > 0.12 && speech < 0.5f) {
			a->imp_tap = fmaxf(a->imp_tap, clampf(0.25f + on_foot * 0.1f, 0, 0.7f));
			a->last_tap = t;
		}
	}
	a->imp_boom *= coef(0.22f);
	a->imp_shot *= coef(0.045f);
	a->imp_tap *= coef(0.03f);
	a->action *= coef(3.0f);

	/* sustained rumble: noisy low end only (engines, wind, earthquakes), never music */
	float cont = clampf((lvl[B_SUB] * 0.9f + lvl[B_LOW] * 0.35f) - 0.08f, 0, 1);
	cont *= (0.06f + 0.94f * a->noisy * a->noisy) * (1.0f - 0.85f * speech);
	float detail = clampf(lvl[B_LOW] * 0.5f * a->noisy - 0.05f, 0, 0.6f);
	if (opt_competitive) { cont *= 0.2f; detail *= 0.3f; }
	float boom = a->imp_boom * (opt_competitive ? 0.6f : 1.0f);
	float shot = a->imp_shot;
	float tap = a->imp_tap * (opt_competitive ? 1.8f : 1.0f);

	float heavy = clampf(cont + boom + shot * 0.45f, 0, 1.4f);
	float light = clampf(shot + tap + detail * 0.6f, 0, 1.4f);
	/* engine texture: a buzz that follows the engine's pitch */
	out->texture = clampf(cont * a->noisy, 0, 1) * (opt_competitive ? 0.0f : 0.35f);

	float pl = 0.5f, pr = 0.5f;
	if (opt_spatial) {
		float p = clampf(0.6f * a->pan[B_SUB] + 0.4f * a->pan[B_MID], -1, 1);
		pl = 0.5f + 0.45f * p; pr = 1.0f - pl;
	}
	out->heavy_l = heavy * pl * 2.0f; out->heavy_r = heavy * pr * 2.0f;
	out->light_l = light * pl * 2.0f; out->light_r = light * pr * 2.0f;

	/* HD haptics waveform (DualSense voice coils): the game's own low end + a synthesized
	   burst on each hit, so it feels like the real thing rather than a buzz */
	float g = norm * 0.35f * opt_strength * (1.0f - 0.85f * speech) * (0.3f + 0.7f * a->noisy);
	for (int i = 0; i < BLOCK; i++) {
		float b = 0;
		if (a->burst_env > 0.002f) {
			a->burst_phase += 2.0f * (float)M_PI * a->burst_freq / RATE;
			if (a->burst_phase > 2.0f * (float)M_PI) a->burst_phase -= 2.0f * (float)M_PI;
			b = sinf(a->burst_phase) * a->burst_env * 0.9f;
			a->burst_env *= (a->burst_freq < 100 ? 0.99985f : 0.9993f);
		}
		a->hd_l[i] = clampf(lowsig[0][i] * g + b * pl * 2.0f, -1, 1);
		a->hd_r[i] = clampf(lowsig[1][i] * g + b * pr * 2.0f, -1, 1);
	}

	/* Moments: lots of big events packed into a few seconds */
	if (t - a->window_start > 4.0) { a->window_start = t; a->events_window = 0; }
	if (opt_moments && a->action > 5.5f && a->events_window >= 4 && t - a->last_moment > 60.0) {
		a->last_moment = t;
		printf("MOMENT %.1f\n", a->action);
		fflush(stdout);
	}
}

/* ------------------------------------------------------------------ controllers */
typedef struct {
	int fd, id, bus, is_ds, active;
	char name[128], path[64];
	float floor_h, floor_l, kick, gamma;
	float sent_h, sent_l, prev_th, prev_tl;
	int kick_h, kick_l;
	double last_send;
	float min_interval;
} Pad;

static Pad pads[MAXDEV];
static int npads = 0;

static void pad_profile(Pad *p) {
	/* motor floor (smallest magnitude a motor really spins at), spin-up kick, response curve */
	p->floor_h = 0.10f; p->floor_l = 0.08f; p->kick = 1.7f; p->gamma = 0.75f;
	if (strcasestr(p->name, "xbox") || strcasestr(p->name, "x-box") || strcasestr(p->name, "xinput")) {
		p->floor_h = 0.07f; p->floor_l = 0.05f; p->kick = 1.5f; p->gamma = 0.8f;
	} else if (strcasestr(p->name, "dualsense") || strcasestr(p->name, "wireless controller") || strcasestr(p->name, "dualshock")) {
		p->floor_h = 0.05f; p->floor_l = 0.04f; p->kick = 1.3f; p->gamma = 0.85f;
	} else if (strcasestr(p->name, "8bitdo") || strcasestr(p->name, "gamesir") || strcasestr(p->name, "pro controller")) {
		p->floor_h = 0.09f; p->floor_l = 0.07f; p->kick = 1.6f; p->gamma = 0.78f;
	}
	p->min_interval = p->bus == BUS_BLUETOOTH ? 0.016f : 0.008f;   /* 60 Hz on Bluetooth, 120 Hz wired */
}

static int pad_known(const char *path) {
	for (int i = 0; i < npads; i++) if (pads[i].active && !strcmp(pads[i].path, path)) return 1;
	return 0;
}

static void pads_scan(void) {
	DIR *d = opendir("/dev/input");
	if (!d) return;
	struct dirent *de;
	while ((de = readdir(d)) && npads < MAXDEV) {
		if (strncmp(de->d_name, "event", 5)) continue;
		char path[64];
		snprintf(path, sizeof path, "/dev/input/%s", de->d_name);
		if (pad_known(path)) continue;
		int fd = open(path, O_RDWR | O_NONBLOCK | O_CLOEXEC);
		if (fd < 0) continue;
		unsigned long ff[(FF_CNT + BITS_PER_LONG - 1) / BITS_PER_LONG] = {0};
		struct input_id iid;
		char name[128] = "", phys[64] = "";
		if (ioctl(fd, EVIOCGBIT(EV_FF, sizeof ff), ff) < 0 || !TEST_BIT(FF_RUMBLE, ff) ||
		    ioctl(fd, EVIOCGID, &iid) < 0) { close(fd); continue; }
		ioctl(fd, EVIOCGNAME(sizeof name), name);
		ioctl(fd, EVIOCGPHYS(sizeof phys), phys);
		/* skip virtual pads (Steam's, our own controller mouse): they forward elsewhere */
		if (iid.bustype == BUS_VIRTUAL || phys[0] == 0 || strcasestr(name, "forge")) { close(fd); continue; }
		Pad *p = NULL;
		for (int i = 0; i < MAXDEV; i++) if (!pads[i].active) { p = &pads[i]; break; }
		if (!p) { close(fd); break; }
		memset(p, 0, sizeof *p);
		p->fd = fd; p->id = -1; p->bus = iid.bustype; p->active = 1;
		snprintf(p->name, sizeof p->name, "%s", name);
		snprintf(p->path, sizeof p->path, "%s", path);
		p->is_ds = iid.vendor == 0x054c && (iid.product == 0x0ce6 || iid.product == 0x0df2);
		pad_profile(p);
		npads++;
		fprintf(stderr, "haptiX: %s (%s)\n", name, path);
	}
	closedir(d);
}

static void pad_drop(Pad *p) {
	if (!p->active) return;
	close(p->fd);
	p->active = 0;
	npads--;
}

static float shape(Pad *p, float v, float flo, int *kick, float *prev) {
	float out = 0;
	if (v > 0.05f) out = flo + (1.0f - flo) * powf(clampf(v, 0, 1), p->gamma);   /* below this: nothing (no idle hum) */
	/* spin-up kick when the target jumps, for 2 updates */
	if (v - *prev > 0.12f) *kick = 2;
	if (*kick > 0) { out = clampf(out * p->kick, 0, 1); (*kick)--; }
	*prev = v;
	return out;
}

static void pad_rumble(Pad *p, float h, float l, double t) {
	float sh = shape(p, h, p->floor_h, &p->kick_h, &p->prev_th);
	float sl = shape(p, l, p->floor_l, &p->kick_l, &p->prev_tl);
	int changed = fabsf(sh - p->sent_h) > 0.01f || fabsf(sl - p->sent_l) > 0.01f;
	if (t - p->last_send < p->min_interval) return;
	if (!changed && t - p->last_send < 0.06) return;
	struct ff_effect e;
	memset(&e, 0, sizeof e);
	e.type = FF_RUMBLE;
	e.id = p->id;
	e.u.rumble.strong_magnitude = (uint16_t)(sh * 65535.0f);
	e.u.rumble.weak_magnitude = (uint16_t)(sl * 65535.0f);
	e.replay.length = 120;            /* if haptiX stops, the motors stop on their own */
	if (ioctl(p->fd, EVIOCSFF, &e) < 0) {
		if (errno == ENODEV || errno == EIO) pad_drop(p);
		return;
	}
	p->id = e.id;
	struct input_event ev;
	memset(&ev, 0, sizeof ev);
	ev.type = EV_FF; ev.code = p->id; ev.value = 1;
	if (write(p->fd, &ev, sizeof ev) < 0 && (errno == ENODEV || errno == EIO)) pad_drop(p);
	p->sent_h = sh; p->sent_l = sl; p->last_send = t;
}

static int pad_axis(Pad *p, int code) {
	struct input_absinfo ai;
	if (ioctl(p->fd, EVIOCGABS(code), &ai) < 0) return 0;
	int range = ai.maximum - ai.minimum;
	return range > 0 ? (ai.value - ai.minimum) * 255 / range : 0;
}

/* ------------------------------------------------------------------ DualSense extras */
static FILE *hd_out = NULL;
static char hd_sink[256] = "";
static float hd_mix = 1.0f;      /* lowered when the game sends its own haptics */
static int hidraw_fd = -1, hidraw_bt = 0;
static uint8_t ds_seq = 0;
static int native_triggers = 0;

static void ds_find_sink(void) {
	hd_sink[0] = 0;
	FILE *f = popen("pactl list short sinks 2>/dev/null", "r");
	if (!f) return;
	char line[512];
	while (fgets(line, sizeof line, f)) {
		if (!strcasestr(line, "dualsense") && !strcasestr(line, "054c_0ce6") && !strcasestr(line, "Wireless_Controller")) continue;
		char *tab = strchr(line, '\t');
		if (!tab) continue;
		char *name = tab + 1, *end = strchr(name, '\t');
		if (end) *end = 0;
		snprintf(hd_sink, sizeof hd_sink, "%s", name);
		break;
	}
	pclose(f);
}

static void hd_start(void) {
	if (hd_out || !opt_hd) return;
	ds_find_sink();
	if (!hd_sink[0]) return;
	char cmd[512];
	snprintf(cmd, sizeof cmd, "exec pacat --playback --raw --format=float32le --rate=%d --channels=4 "
	         "--channel-map=front-left,front-right,rear-left,rear-right --latency-msec=12 -d '%s' 2>/dev/null", RATE, hd_sink);
	hd_out = popen(cmd, "w");
	if (hd_out) {
		setvbuf(hd_out, NULL, _IOFBF, BLOCK * 16);
		fprintf(stderr, "haptiX: HD haptics on %s\n", hd_sink);
	}
}

static void hd_stop(void) {
	if (hd_out) { pclose(hd_out); hd_out = NULL; }
}

/* Is the game driving the DualSense itself (its own haptics stream / trigger writes)? */
static void ds_check_native(void) {
	if (hd_sink[0]) {
		char cmd[400];
		snprintf(cmd, sizeof cmd, "s=$(pactl list short sinks 2>/dev/null | awk -F'\\t' '$2==\"%s\"{print $1}'); "
		         "pactl list short sink-inputs 2>/dev/null | awk -F'\\t' -v s=\"$s\" '$2==s' | wc -l", hd_sink);
		FILE *f = popen(cmd, "r");
		int n = 0;
		if (f) { if (fscanf(f, "%d", &n) != 1) n = 0; pclose(f); }
		hd_mix = n > 1 ? 0.35f : 1.0f;       /* blend under the game's own haptics */
	}
	native_triggers = 0;
	if (hidraw_fd < 0) return;
	char self[64], target[64];
	snprintf(self, sizeof self, "/proc/self/fd/%d", hidraw_fd);
	ssize_t n = readlink(self, target, sizeof target - 1);
	if (n <= 0) return;
	target[n] = 0;
	DIR *pd = opendir("/proc");
	if (!pd) return;
	struct dirent *de;
	pid_t me = getpid();
	while ((de = readdir(pd)) && !native_triggers) {
		pid_t pid = atoi(de->d_name);
		if (pid <= 0 || pid == me) continue;
		char fdd[64];
		snprintf(fdd, sizeof fdd, "/proc/%d/fd", pid);
		DIR *fds = opendir(fdd);
		if (!fds) continue;
		struct dirent *fe;
		while ((fe = readdir(fds))) {
			char lp[128], lt[64];
			snprintf(lp, sizeof lp, "%s/%s", fdd, fe->d_name);
			ssize_t m = readlink(lp, lt, sizeof lt - 1);
			if (m <= 0) continue;
			lt[m] = 0;
			if (!strcmp(lt, target)) {
				char cp[64], comm[64] = "";
				snprintf(cp, sizeof cp, "/proc/%d/comm", pid);
				FILE *cf = fopen(cp, "r");
				if (cf) { if (!fgets(comm, sizeof comm, cf)) comm[0] = 0; fclose(cf); }
				if (!strstr(comm, "steam") && !strstr(comm, "forge")) native_triggers = 1;
				break;
			}
		}
		closedir(fds);
	}
	closedir(pd);
}

static void ds_find_hidraw(void) {
	if (hidraw_fd >= 0 || !opt_triggers) return;
	DIR *d = opendir("/sys/class/hidraw");
	if (!d) return;
	struct dirent *de;
	while ((de = readdir(d))) {
		if (strncmp(de->d_name, "hidraw", 6)) continue;
		char p[256], buf[512] = "";
		snprintf(p, sizeof p, "/sys/class/hidraw/%s/device/uevent", de->d_name);
		FILE *f = fopen(p, "r");
		if (!f) continue;
		size_t n = fread(buf, 1, sizeof buf - 1, f);
		buf[n] = 0;
		fclose(f);
		if (!strcasestr(buf, "0000054C:00000CE6") && !strcasestr(buf, "0000054C:00000DF2")) continue;
		snprintf(p, sizeof p, "/dev/%s", de->d_name);
		int fd = open(p, O_RDWR | O_NONBLOCK | O_CLOEXEC);
		if (fd < 0) continue;
		hidraw_fd = fd;
		hidraw_bt = strstr(buf, "HID_ID=0005:") != NULL;
		fprintf(stderr, "haptiX: adaptive triggers on %s (%s)\n", p, hidraw_bt ? "Bluetooth" : "USB");
		break;
	}
	closedir(d);
}

static uint32_t crc32_bytes(uint32_t crc, const uint8_t *b, size_t n) {
	crc = ~crc;
	for (size_t i = 0; i < n; i++) {
		crc ^= b[i];
		for (int k = 0; k < 8; k++) crc = (crc >> 1) ^ (0xEDB88320u & (-(int32_t)(crc & 1)));
	}
	return ~crc;
}

/* mode 0x01 = solid resistance from `start` with `force`; mode 0 = off. side 0 = right, 1 = left */
static void ds_trigger(int side, uint8_t mode, uint8_t start, uint8_t force) {
	if (hidraw_fd < 0) return;
	uint8_t r[78];
	memset(r, 0, sizeof r);
	int base, len;
	if (hidraw_bt) {
		r[0] = 0x31; r[1] = (uint8_t)(ds_seq << 4); r[2] = 0x10; base = 3; len = 78;
		ds_seq = (ds_seq + 1) & 0x0f;
	} else {
		r[0] = 0x02; base = 1; len = 48;
	}
	r[base + 0] = side == 0 ? 0x04 : 0x08;                 /* valid_flag0: this trigger only */
	int off = base + (side == 0 ? 10 : 21);
	r[off] = mode; r[off + 1] = start; r[off + 2] = force;
	if (hidraw_bt) {
		uint8_t seed = 0xA2;
		uint32_t c = crc32_bytes(0, &seed, 1);
		c = crc32_bytes(c, r, 74);
		r[74] = c & 0xff; r[75] = (c >> 8) & 0xff; r[76] = (c >> 16) & 0xff; r[77] = (c >> 24) & 0xff;
	}
	if (write(hidraw_fd, r, len) < 0 && (errno == ENODEV || errno == EIO)) { close(hidraw_fd); hidraw_fd = -1; }
}

/* ------------------------------------------------------------------ main */
static FILE *open_capture(void) {
	if (opt_test) return fopen(opt_test, "rb");
	/* the console's sound output (what you hear), raw 32-bit float stereo */
	FILE *f = popen("exec parec --raw --format=float32le --rate=48000 --channels=2 --latency-msec=8 "
	                "-d @DEFAULT_MONITOR@ 2>/dev/null", "r");
	return f;
}

/* ------------------------------------------------------------------ diagnostics */
static const char *bus_name(int b) {
	return b == BUS_USB ? "usb" : b == BUS_BLUETOOTH ? "bluetooth" : "other";
}

/* Every real game controller (has buttons + sticks), whether it can rumble or not. */
static int diag_list(void) {
	DIR *d = opendir("/dev/input");
	if (!d) { printf("ERROR no /dev/input\n"); return 1; }
	struct dirent *de;
	int n = 0;
	while ((de = readdir(d))) {
		if (strncmp(de->d_name, "event", 5)) continue;
		char path[64];
		snprintf(path, sizeof path, "/dev/input/%s", de->d_name);
		int fd = open(path, O_RDWR | O_NONBLOCK | O_CLOEXEC);
		int ro = 0;
		if (fd < 0) { fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC); ro = 1; }
		if (fd < 0) continue;
		unsigned long keys[(KEY_CNT + BITS_PER_LONG - 1) / BITS_PER_LONG] = {0};
		unsigned long ff[(FF_CNT + BITS_PER_LONG - 1) / BITS_PER_LONG] = {0};
		struct input_id iid;
		char name[128] = "", phys[64] = "";
		ioctl(fd, EVIOCGBIT(EV_KEY, sizeof keys), keys);
		/* a gamepad has a south/A button or a joystick trigger button */
		if (!TEST_BIT(BTN_SOUTH, keys) && !TEST_BIT(BTN_TRIGGER, keys)) { close(fd); continue; }
		ioctl(fd, EVIOCGID, &iid);
		ioctl(fd, EVIOCGNAME(sizeof name), name);
		ioctl(fd, EVIOCGPHYS(sizeof phys), phys);
		if (iid.bustype == BUS_VIRTUAL || phys[0] == 0 || strcasestr(name, "forge") || strcasestr(name, "steam virtual")) { close(fd); continue; }
		int rumble = ioctl(fd, EVIOCGBIT(EV_FF, sizeof ff), ff) >= 0 && TEST_BIT(FF_RUMBLE, ff);
		for (char *c = name; *c; c++) if (*c == '\t' || *c == '\n') *c = ' ';
		printf("PAD %s\t%s\t%d\t%04x:%04x\t%s\n", path, bus_name(iid.bustype), rumble, iid.vendor, iid.product, name);
		if (!rumble)
			printf("NOTE %s %s\n", path, iid.bustype == BUS_BLUETOOTH ?
				"connected over Bluetooth in a mode that has no vibration" : "this mode reports no vibration motors");
		else if (ro)
			printf("NOTE %s no permission to send vibration (input group / udev rule)\n", path);
		close(fd);
		n++;
	}
	closedir(d);
	printf("END %d\n", n);
	return 0;
}

/* A short, unmistakable test: strong-weak-strong. */
static int diag_pulse(const char *path) {
	int fd = open(path, O_RDWR | O_CLOEXEC);
	if (fd < 0) { printf("PULSE FAIL can't open (%s)\n", strerror(errno)); return 1; }
	unsigned long ff[(FF_CNT + BITS_PER_LONG - 1) / BITS_PER_LONG] = {0};
	if (ioctl(fd, EVIOCGBIT(EV_FF, sizeof ff), ff) < 0 || !TEST_BIT(FF_RUMBLE, ff)) {
		printf("PULSE FAIL controller has no vibration in this mode\n"); close(fd); return 1;
	}
	const float steps[][3] = {{1.0f, 0.4f, 180}, {0.0f, 0.0f, 90}, {0.35f, 1.0f, 140}, {0.0f, 0.0f, 90}, {1.0f, 1.0f, 260}};
	struct ff_effect e;
	memset(&e, 0, sizeof e);
	e.type = FF_RUMBLE;
	e.id = -1;
	for (unsigned i = 0; i < sizeof steps / sizeof steps[0]; i++) {
		e.u.rumble.strong_magnitude = (uint16_t)(steps[i][0] * 65535.0f);
		e.u.rumble.weak_magnitude = (uint16_t)(steps[i][1] * 65535.0f);
		e.replay.length = (uint16_t)steps[i][2];
		if (ioctl(fd, EVIOCSFF, &e) < 0) { printf("PULSE FAIL driver refused the effect (%s)\n", strerror(errno)); close(fd); return 1; }
		struct input_event ev;
		memset(&ev, 0, sizeof ev);
		ev.type = EV_FF; ev.code = e.id; ev.value = 1;
		if (write(fd, &ev, sizeof ev) < 0) { printf("PULSE FAIL couldn't play (%s)\n", strerror(errno)); close(fd); return 1; }
		usleep((useconds_t)steps[i][2] * 1000);
	}
	ioctl(fd, EVIOCRMFF, e.id);
	close(fd);
	printf("PULSE OK\n");
	return 0;
}

int main(int argc, char **argv) {
	if (argc >= 2 && !strcmp(argv[1], "--list")) return diag_list();
	if (argc >= 3 && !strcmp(argv[1], "--pulse")) return diag_pulse(argv[2]);
	for (int i = 1; i < argc; i++) {
		const char *a = argv[i], *v = i + 1 < argc ? argv[i + 1] : "";
		if (!strcmp(a, "--mode")) { opt_competitive = !strcmp(v, "competitive"); i++; }
		else if (!strcmp(a, "--strength")) { opt_strength = clampf(atof(v), 0, 2); i++; }
		else if (!strcmp(a, "--spatial")) { opt_spatial = atoi(v); i++; }
		else if (!strcmp(a, "--hd")) { opt_hd = atoi(v); i++; }
		else if (!strcmp(a, "--triggers")) { opt_triggers = atoi(v); i++; }
		else if (!strcmp(a, "--moments")) { opt_moments = atoi(v); i++; }
		else if (!strcmp(a, "--test")) { opt_test = v; i++; }
	}
	signal(SIGINT, on_signal);
	signal(SIGTERM, on_signal);
	signal(SIGPIPE, SIG_IGN);

	Analyzer an;
	an_init(&an);
	FILE *cap = open_capture();
	if (!cap) { fprintf(stderr, "haptiX: no audio capture\n"); return 1; }
	if (!opt_test) {
		pads_scan();
		ds_find_hidraw();
		hd_start();
	}
	printf("READY\n");
	printf("DEVICES %d HD %d\n", npads, hd_out ? 1 : 0);
	fflush(stdout);

	float buf[BLOCK * 2], quad[BLOCK * 4];
	double last_scan = now_s(), last_native = 0, tex_phase = 0;
	int trig_off_r = 0, trig_off_l = 0;
	long blocks = 0;
	while (running) {
		size_t got = fread(buf, sizeof(float), BLOCK * 2, cap);
		if (got < BLOCK * 2) {
			if (opt_test || feof(cap)) break;
			continue;
		}
		Feel fe;
		an_block(&an, buf, &fe);
		double t = now_s();
		blocks++;
		float k = opt_strength;
		/* engine texture: modulate the light motor at a rate that follows the engine pitch */
		float tf = clampf(an.zc_rate / 8.0f, 14.0f, 34.0f);
		tex_phase += 2.0 * M_PI * tf * DT;
		float tex = fe.texture * (0.5f + 0.5f * (float)sin(tex_phase));
		float hl = clampf(fe.heavy_l * k, 0, 1), hr = clampf(fe.heavy_r * k, 0, 1);
		float ll = clampf((fe.light_l + tex) * k, 0, 1), lr = clampf((fe.light_r + tex) * k, 0, 1);
		if (opt_test) {
			if (blocks % 20 == 0)
				printf("t=%.2f heavy=%.2f/%.2f light=%.2f/%.2f noisy=%.2f%s%s\n", blocks * DT, hl, hr, ll, lr, an.noisy,
				       fe.boom ? " BOOM" : "", fe.shot ? " SHOT" : "");
			else if (fe.boom || fe.shot)
				printf("t=%.2f%s%s\n", blocks * DT, fe.boom ? " BOOM" : "", fe.shot ? " SHOT" : "");
			continue;
		}
		/* motors: the heavy (left) motor takes the deep layer, the light (right) motor the
		   detail; 3D balance moves both between the grips */
		for (int i = 0; i < MAXDEV; i++) {
			Pad *p = &pads[i];
			if (!p->active) continue;
			if (p->is_ds && hd_out && p->bus == BUS_USB) continue;   /* gets HD haptics instead */
			float strong = clampf(0.75f * hl + 0.25f * hr + 0.25f * (ll - lr > 0 ? ll - lr : 0), 0, 1);
			float weak = clampf(0.75f * lr + 0.25f * ll + 0.3f * (hr - hl > 0 ? hr - hl : 0), 0, 1);
			pad_rumble(p, strong, weak, t);
			/* adaptive trigger recoil while the trigger is held */
			if (p->is_ds && opt_triggers && hidraw_fd >= 0 && !native_triggers) {
				if (fe.shot && pad_axis(p, ABS_RZ) > 40) { ds_trigger(0, 0x01, 0x00, 0xE0); trig_off_r = 10; }
				if (fe.boom && pad_axis(p, ABS_Z) > 40) { ds_trigger(1, 0x01, 0x00, 0xB0); trig_off_l = 14; }
			}
		}
		if (trig_off_r > 0 && --trig_off_r == 0) ds_trigger(0, 0x00, 0, 0);
		if (trig_off_l > 0 && --trig_off_l == 0) ds_trigger(1, 0x00, 0, 0);
		if (hd_out) {
			for (int i = 0; i < BLOCK; i++) {
				quad[i * 4 + 0] = 0; quad[i * 4 + 1] = 0;
				quad[i * 4 + 2] = an.hd_l[i] * hd_mix;
				quad[i * 4 + 3] = an.hd_r[i] * hd_mix;
			}
			if (fwrite(quad, sizeof(float), BLOCK * 4, hd_out) < BLOCK * 4) hd_stop();
			else fflush(hd_out);
		}
		if (t - last_scan > 3.0) {
			last_scan = t;
			int before = npads, hd_before = hd_out != NULL;
			pads_scan();
			ds_find_hidraw();
			if (!hd_out) hd_start();
			if (npads != before || (hd_out != NULL) != hd_before) {
				printf("DEVICES %d HD %d\n", npads, hd_out ? 1 : 0);
				fflush(stdout);
			}
		}
		if (t - last_native > 2.0) { last_native = t; ds_check_native(); }
	}
	/* leave everything quiet */
	for (int i = 0; i < MAXDEV; i++) if (pads[i].active) { pad_rumble(&pads[i], 0, 0, now_s() + 1); pad_drop(&pads[i]); }
	if (trig_off_r) ds_trigger(0, 0, 0, 0);
	if (trig_off_l) ds_trigger(1, 0, 0, 0);
	hd_stop();
	if (opt_test) fclose(cap); else pclose(cap);
	return 0;
}
