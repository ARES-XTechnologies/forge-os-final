shader_type canvas_item;
render_mode unshaded;
// FORGE OS: the focused game card's reflection on a dark glossy floor.
// A mirror image of the whole card (glass frame, rounded corners and artwork) that is
// crisp where it touches the floor and gets softer and fainter further away
// (contact-hardening, like a ray-traced glossy surface), with a gentle vertical streak,
// a fresnel fade, and a soft pool of light tinted with the artwork's own colour.

uniform sampler2D art : source_color, filter_linear_mipmap;
uniform sampler2D soft : source_color, filter_linear_mipmap;
uniform bool has_art = false;
uniform bool has_soft = false;
uniform vec2 art_size = vec2(600.0, 900.0);
uniform vec2 size = vec2(400.0, 200.0);       // this rect (px)
uniform vec2 card_pos = vec2(0.0);            // top-left of the mirrored card in this rect
uniform vec2 card_size = vec2(214.0, 321.0);  // on-screen (scaled) card size
uniform float scale = 1.0;
uniform float radius = 26.0;
uniform float inset = 7.0;
uniform bool framed = true;
uniform float floor_y = 0.0;                  // floor line in this rect (px)
uniform float strength = 0.0;                 // 0..1 focus fade
uniform float clarity = 1.0;                  // 1 = clear, 0 = very soft
// 0 = mirror (straight, clear), 1 = angled (floor seen at an angle, slightly blurred),
// 2 = glow (angled, heavily blurred light on a glossy floor with a curved sheen)
uniform int style = 1;
uniform vec4 pool_color : source_color = vec4(0.5, 0.6, 1.0, 1.0);
uniform vec4 fallback_a : source_color = vec4(0.18, 0.22, 0.45, 1.0);
uniform vec4 fallback_b : source_color = vec4(0.45, 0.2, 0.55, 1.0);

float sd_round_box(vec2 p, vec2 b, float r) {
	vec2 q = abs(p) - b + vec2(r);
	return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

vec2 cover_uv(vec2 uv01, vec2 box) {
	float ra = art_size.x / art_size.y;
	float rs = box.x / box.y;
	vec2 uv = uv01 - 0.5;
	if (ra > rs) { uv.x *= rs / ra; } else { uv.y *= ra / rs; }
	return uv + 0.5;
}

vec3 art_at(vec2 uv01, vec2 box, float blur_px) {
	if (!has_art)
		return mix(fallback_a.rgb, fallback_b.rgb, uv01.y * 0.8 + uv01.x * 0.2);
	vec2 uv = cover_uv(uv01, box);
	// near: a small gaussian (golden-spiral taps) on the sharp art, stretched vertically
	vec3 acc = vec3(0.0);
	float wsum = 0.0;
	vec2 texel = 1.0 / box;
	for (int i = 0; i < 12; i++) {
		float fi = float(i) + 0.5;
		float r = sqrt(fi / 12.0);
		float a = fi * 2.39996;
		vec2 o = vec2(cos(a) * 0.55, sin(a) * 1.6) * r * blur_px;
		float w = exp(-r * r * 2.0);
		acc += textureLod(art, uv + o * texel, clamp(log2(max(blur_px * 0.35, 1.0)), 0.0, 2.0)).rgb * w;
		wsum += w;
	}
	vec3 near = acc / wsum;
	if (!has_soft)
		return near;
	vec3 far = textureLod(soft, uv, 0.0).rgb;
	if (blur_px > 24.0) {
		// very soft: a wide gaussian over the pre-blurred copy (only light and colour remain)
		vec3 acc2 = vec3(0.0);
		float ws = 0.0;
		for (int i = 0; i < 24; i++) {
			float fi = float(i) + 0.5;
			float r = sqrt(fi / 24.0);
			float a = fi * 2.39996;
			vec2 o = vec2(cos(a), sin(a) * 1.4) * r * blur_px * 1.6;
			float w = exp(-r * r * 1.5);
			acc2 += textureLod(soft, uv + o * texel, 2.5).rgb * w;
			ws += w;
		}
		return acc2 / ws;
	}
	return mix(near, far, smoothstep(6.0, 22.0, blur_px));
}

void fragment() {
	float mod_a = COLOR.a;
	vec2 px = UV * size;
	vec3 out_col = vec3(0.0);
	float out_a = 0.0;

	// ---- the mirrored card
	vec2 q = px - card_pos;                         // q.y = 0 at the card's bottom edge (mirrored)
	vec2 half_c = card_size * 0.5;
	if (style > 0) {
		// A floor seen at an angle: the reflection is squashed into a short band and
		// spreads wider as it comes toward you (the sides run out diagonally).
		float squash = style == 2 ? 0.34 : 0.42;
		float spread = style == 2 ? 0.9 : 0.55;
		float sy = max(q.y, 0.0) / squash;
		float widen = 1.0 + spread * sy / card_size.y;
		q = vec2(half_c.x + (q.x - half_c.x) / widen, q.y >= 0.0 ? sy : q.y);
	}
	float d = sd_round_box(q - half_c, half_c, radius * scale);
	float dist = max(px.y - floor_y, 0.0);         // distance below the floor line
	if (d < 1.0 && q.y >= -1.0) {
		vec2 uv01 = vec2(q.x / card_size.x, 1.0 - q.y / card_size.y);   // flipped
		float blur = mix(1.5, 4.0, 1.0 - clarity) + q.y * mix(0.10, 0.22, 1.0 - clarity);
		if (style == 1) blur = 3.0 + q.y * 0.08;     // a slight, even softness
		if (style == 2) blur = 30.0;                 // only the light and colours remain
		float ins = framed ? inset * scale : 0.0;
		vec2 inner = card_size - vec2(ins) * 2.0;
		float di = sd_round_box(q - half_c, inner * 0.5, max((radius - ins + 1.0) * scale, 2.0));
		vec3 col;
		if (di < 0.0 || !framed || style == 2) {
			vec2 iuv = vec2((q.x - ins) / inner.x, 1.0 - (q.y - ins) / inner.y);
			col = art_at(clamp(iuv, 0.0, 1.0), inner, blur);
			// the glass sheen the card has, mirrored (it was brighter at the top)
			col *= 1.0 - 0.14 * smoothstep(-12.0, 0.0, di);
		} else {
			// the glass frame: a tinted pane with a bright rim
			vec3 tint = mix(vec3(0.16, 0.18, 0.24), pool_color.rgb * 0.5, 0.35);
			float rim = smoothstep(-2.5, 0.0, d) + smoothstep(1.5, 0.0, abs(di)) * 0.6;
			col = tint + vec3(0.55) * rim;
		}
		float edge = clamp(0.5 - d, 0.0, 1.0);
		if (style == 2) edge = smoothstep(12.0, -18.0, d);   // no hard outline, just light
		// fresnel: strongest right at the contact line, fading with distance
		float k = clamp(dist / 130.0, 0.0, 1.0);
		float fres = mix(0.8, 0.0, pow(k, 0.75)) * mix(0.85, 1.0, clarity);
		if (style == 1) fres = mix(0.7, 0.0, pow(clamp(dist / 95.0, 0.0, 1.0), 0.8));
		if (style == 2) fres = mix(0.66, 0.0, pow(clamp(dist / 85.0, 0.0, 1.0), 0.9));
		// darker, slightly cooler floor reflection (floors absorb some light)
		col *= vec3(0.86, 0.88, 0.94);
		out_col = col;
		out_a = edge * fres;
	}

	// ---- light pool: the card's colour spilling onto the floor
	vec2 pc = vec2(card_pos.x + half_c.x, floor_y + 4.0);
	vec2 e = (px - pc) / vec2(card_size.x * 0.6, 40.0 + 24.0 * scale);
	float pool = exp(-dot(e, e) * 1.6) * 0.34 * smoothstep(floor_y - 6.0, floor_y + 3.0, px.y);
	// a faint specular line along the contact edge (the floor catching the card's rim)
	float line = exp(-pow((px.y - floor_y) / 1.6, 2.0)) * smoothstep(card_size.x * 0.55, card_size.x * 0.2, abs(px.x - pc.x)) * 0.22;
	vec3 pcol = pool_color.rgb;
	float pa = clamp(pool + line, 0.0, 1.0);
	if (style == 2) {
		// a curved sheen: the glossy floor catches the light in a soft arc under the card
		vec2 ac = vec2(pc.x, floor_y + 78.0);
		vec2 e2 = (px - ac) / vec2(card_size.x * 0.72, 74.0);
		float r = length(e2);
		float arc = exp(-pow((r - 1.0) / 0.16, 2.0)) * smoothstep(8.0, -30.0, px.y - ac.y)
				* smoothstep(floor_y - 2.0, floor_y + 8.0, px.y);
		float sheen = arc * 0.36 * smoothstep(card_size.x * 0.95, card_size.x * 0.5, abs(px.x - ac.x));
		pcol = mix(pcol, vec3(0.85, 0.87, 0.92), sheen / max(pa + sheen, 0.001));
		pa = clamp(pa + sheen, 0.0, 1.0);
	}
	// contact shadow / dark gloss under the card, so the reflection reads on any wallpaper
	vec2 s = (px - pc - vec2(0.0, 30.0)) / vec2(card_size.x * 0.75, 90.0);
	float sh = exp(-dot(s, s) * 1.4) * 0.42 * smoothstep(floor_y - 4.0, floor_y + 6.0, px.y);
	// composite: reflection over pool over shadow
	float a2 = pa + sh * (1.0 - pa);
	vec3 c2 = a2 > 0.0 ? (pcol * pa) / a2 : vec3(0.0);
	float a = out_a + a2 * (1.0 - out_a);
	vec3 col = a > 0.0 ? (out_col * out_a + c2 * a2 * (1.0 - out_a)) / a : vec3(0.0);
	COLOR = vec4(col, a * strength * mod_a);
}
