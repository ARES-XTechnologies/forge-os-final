shader_type canvas_item;
// FORGE OS: water-drop lens. While a liquid-glass highlight is sliding, the text and icons
// under it swell as if a drop of water were rolling over them (dome magnification, a soft
// refracted rim and a little specular glint), then it relaxes back to flat when it stops.
// Needs a BackBufferCopy right before it so it sees the content it sits on.

uniform sampler2D screen_tex : hint_screen_texture, filter_linear_mipmap, repeat_disable;
uniform vec2 size = vec2(400.0, 80.0);
uniform vec2 rect_pos = vec2(0.0);      // shape box inside this rect (px)
uniform vec2 rect_size = vec2(400.0, 80.0);
uniform float radius = 26.0;
uniform float strength = 0.0;           // 0 = invisible, 1 = full drop
uniform vec2 dir = vec2(0.0, 1.0);      // direction of travel (for the leading bulge)
uniform bool morph = false;
uniform vec4 morph_a = vec4(0.0);       // centre.xy, half.xy (relative to shape box centre)
uniform vec4 morph_b = vec4(0.0);
uniform float morph_ra = 20.0;
uniform float morph_rb = 20.0;
uniform float morph_k = 24.0;

float sd_round_box(vec2 p, vec2 b, float r) {
	vec2 q = abs(p) - b + vec2(r);
	return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}
float smin(float a, float b, float k) {
	float h = clamp(0.5 + 0.5 * (b - a) / k, 0.0, 1.0);
	return mix(b, a, h) - k * h * (1.0 - h);
}
float shape(vec2 p, vec2 hb) {
	if (!morph) return sd_round_box(p, hb, min(radius, min(hb.x, hb.y)));
	float da = sd_round_box(p - morph_a.xy, morph_a.zw, min(morph_ra, min(morph_a.z, morph_a.w)));
	float db = sd_round_box(p - morph_b.xy, morph_b.zw, min(morph_rb, min(morph_b.z, morph_b.w)));
	return smin(da, db, morph_k);
}

void fragment() {
	vec2 px = UV * size;
	vec2 hb = rect_size * 0.5;
	vec2 p = px - rect_pos - hb;
	float d = shape(p, hb);
	float aa = 1.2;
	float inside = 1.0 - smoothstep(-aa, aa, d);
	if (inside <= 0.0 || strength <= 0.001) {
		COLOR = vec4(0.0);
	} else {
		// depth inside the drop: 0 at the rim, 1 a little way in
		vec2 c = vec2(0.0);
		float rr = min(radius, min(hb.x, hb.y));
		if (morph) {
			float da = sd_round_box(p - morph_a.xy, morph_a.zw, min(morph_ra, min(morph_a.z, morph_a.w)));
			float db = sd_round_box(p - morph_b.xy, morph_b.zw, min(morph_rb, min(morph_b.z, morph_b.w)));
			// magnify around the centre of whichever blob this pixel belongs to
			float wa = clamp(0.5 + 0.5 * (db - da) / max(morph_k, 1.0), 0.0, 1.0);
			c = mix(morph_b.xy, morph_a.xy, wa);
			rr = mix(min(morph_rb, min(morph_b.z, morph_b.w)), min(morph_ra, min(morph_a.z, morph_a.w)), wa);
		}
		float depth = clamp(-d / max(rr * 0.8, 6.0), 0.0, 1.0);
		float dome = sqrt(depth);                       // round water-drop profile
		vec2 e = vec2(1.0, 0.0);
		vec2 n = normalize(vec2(shape(p + e.xy, hb) - shape(p - e.xy, hb),
				shape(p + e.yx, hb) - shape(p - e.yx, hb)) + 1e-5);
		// magnify toward the local centre of the drop (the text gets "fat")
		float zoom = 1.0 + 0.16 * strength * dome;
		vec2 src = c + (p - c) / zoom;
		// rim refraction: the edge bends the image inward, strongest near the rim
		float rim = pow(1.0 - depth, 2.0);
		src -= n * rim * 5.0 * strength;
		// leading edge bulges a touch more in the direction of travel
		src += dir * 2.5 * strength * dome;
		vec2 suv = (src + rect_pos + hb - px) * SCREEN_PIXEL_SIZE + SCREEN_UV;
		// a hint of dispersion at the rim, like a real drop
		float ca = rim * 0.9 * strength;
		vec2 off = n * ca * SCREEN_PIXEL_SIZE;
		vec3 col = vec3(textureLod(screen_tex, suv + off, 0.0).r,
				textureLod(screen_tex, suv, 0.0).g,
				textureLod(screen_tex, suv - off, 0.0).b);
		// slight brightening of the lens body and a soft specular glint up-left
		col *= 1.0 + 0.05 * strength * dome;
		float glint = pow(clamp(dot(n, normalize(vec2(-0.5, -1.0))), 0.0, 1.0), 6.0) * rim;
		col += vec3(glint) * 0.35 * strength;
		COLOR = vec4(col, inside * smoothstep(0.0, 0.25, strength));
	}
}
