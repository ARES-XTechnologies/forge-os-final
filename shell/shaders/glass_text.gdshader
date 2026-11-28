// FORGE OS — liquid-glass text (lock screen clock).
// Drawn on a Label that uses an MSDF font: the distance field tells every pixel how far it is
// from the edge of the letter. Near the edge the "glass" bends the picture behind it (a
// rounded bevel), the inside is a clear, slightly frosted and brightened view of the
// wallpaper, a light catches the top-left rims, and the letters melt away towards the bottom.
shader_type canvas_item;
render_mode unshaded;

uniform sampler2D screen_tex : hint_screen_texture, filter_linear_mipmap;
uniform float refract_px = 34.0;      // how far the bevel bends the background
uniform float frost = 1.6;            // blur (mip level) of the view through the glass
uniform vec4 tint : source_color = vec4(0.78, 0.92, 1.0, 1.0);
uniform float tint_amount = 0.30;
uniform float brightness = 1.15;
uniform float rim = 0.75;
uniform float opacity = 1.0;
uniform float box_height = 600.0;     // label height in its own pixels (for the bottom fade)
uniform float fade_from = 0.62;       // fade starts at this fraction of the height
uniform float fade_to = 1.02;
uniform float bevel_width = 0.55;     // 0..1 of the distance band used for the bevel
uniform bool flat_glass = true;       // liquid glass like FORGE's panels; false: rounded 3D glass
uniform bool full_flat = false;       // (old frosted look, kept for reference)
uniform bool ui_glass = false;        // 2D glass that matches FORGE's UI glass style
uniform int ui_style = 0;             // 0 liquid, 1 mist, 2 frosted, 3 matte (as Settings › Appearance)
uniform float ui_refraction = 1.0;
uniform float ui_dispersion = 1.0;
uniform float ui_tint = 0.10;
uniform float ui_brightness = 1.0;
uniform vec4 ui_tint_color : source_color = vec4(0.62, 0.72, 1.0, 1.0);

varying vec2 local_pos;

void vertex() {
	local_pos = VERTEX;
}

float median3(vec3 c) {
	return max(min(c.r, c.g), min(max(c.r, c.g), c.b));
}

float sdf_at(sampler2D tex, vec2 uv) {
	return median3(texture(tex, uv).rgb) - 0.5;
}

void fragment() {
	float sd = sdf_at(TEXTURE, UV);                  // > 0 inside the letter
	// Anti-aliasing width from screen derivatives, capped so the seams between letter
	// quads (where the derivative jumps) never show up as faint lines.
	float w = clamp(fwidth(sd), 0.008, 0.06);
	float cover = smoothstep(-w, w, sd);
	// Godot's font atlas also stores a true distance in alpha: use it to throw away the
	// multi-channel artefacts far from the letter (they showed as lines around each digit).
	float true_sd = texture(TEXTURE, UV).a - 0.5;
	cover *= smoothstep(-0.12, -0.04, true_sd);
	// 0 right at the edge, 1 deep inside
	float depth = clamp(sd / (0.5 * bevel_width), 0.0, 1.0);
	// Surface normal from the distance field itself (smooth, unlike pixel derivatives)
	vec2 px = TEXTURE_PIXEL_SIZE * 1.5;
	vec2 g = vec2(sdf_at(TEXTURE, UV + vec2(px.x, 0.0)) - sdf_at(TEXTURE, UV - vec2(px.x, 0.0)),
	              sdf_at(TEXTURE, UV + vec2(0.0, px.y)) - sdf_at(TEXTURE, UV - vec2(0.0, px.y)));
	float gl = length(g);
	vec2 n = gl > 1e-6 ? g / gl : vec2(0.0);         // points into the letter
	vec3 col;
	if (ui_glass) {
		// Exactly the recipe of FORGE's glass panels, on a flat 2D letter: a thin bevel at the
		// edge that bends the scene (with a hint of colour split), the body per glass style,
		// and the same thin light arcs (top-left key, bottom-right echo) plus a hairline rim.
		float blur = 0.0, veil = 0.0, sat = 1.22, bend = 1.15, spec = 1.1, solid = 0.0, clear = 1.0;
		if (ui_style == 1) { blur = 0.8; veil = 0.06; sat = 1.18; bend = 1.0; spec = 1.0; clear = 0.0; }
		if (ui_style == 2) { blur = 3.4; veil = 0.16; sat = 1.08; bend = 0.35; spec = 0.75; clear = 0.0; }
		if (ui_style == 3) { blur = 5.2; veil = 0.03; sat = 0.92; bend = 0.0; spec = 0.45; solid = 1.0; clear = 0.0; }
		float gb = ui_brightness;
		float h = clamp(depth / 0.32, 0.0, 1.0);             // 0 at the rim, 1 on the flat face
		float slope = 1.0 - sqrt(1.0 - (1.0 - h) * (1.0 - h));
		if (ui_style == 3) {
			// Matte (max performance): a solid slab, no reading of the screen at all
			col = mix(vec3(0.10, 0.11, 0.17), ui_tint_color.rgb * 0.35, 0.35) + 0.06 * gb + 0.55;
		} else {
			vec2 disp = n * slope * slope * refract_px * 0.75 * ui_refraction * bend;
			float k = 0.10 * ui_dispersion * ui_refraction * bend * (1.0 - h);
			vec2 uvs = SCREEN_UV - disp * SCREEN_PIXEL_SIZE;
			col.r = textureLod(screen_tex, uvs - disp * SCREEN_PIXEL_SIZE * k, blur).r;
			col.g = textureLod(screen_tex, uvs, blur).g;
			col.b = textureLod(screen_tex, uvs + disp * SCREEN_PIXEL_SIZE * k, blur).b;
			float l0 = dot(col, vec3(0.299, 0.587, 0.114));
			col = mix(vec3(l0), col, sat);
			if (clear > 0.5) {
				col *= mix(vec3(1.0), ui_tint_color.rgb, ui_tint * 0.6);
				// a clock has to stand out a little more than a panel: lift the clear body
				col = col * (1.0 + 0.08 * gb) + 0.06 * gb;
			} else {
				col = mix(col, ui_tint_color.rgb, ui_tint * (0.6 + 0.4 * gb));
				col = mix(col, vec3(1.0), veil * (0.7 + 0.5 * gb) + 0.08);
				col = col * (0.95 + 0.1 * gb) + 0.04 * gb;
			}
		}
		vec2 L = normalize(vec2(-1.0, -1.15));
		float facing = dot(-n, L);
		float arc = pow(max(facing, 0.0), 1.7) + pow(max(-facing, 0.0), 1.9) * 0.8;
		float line = (1.0 - smoothstep(0.0, 0.07, depth)) * cover;           // crisp rim
		float inner = (1.0 - smoothstep(0.0, 0.3, depth)) * cover;           // light just inside it
		col += vec3(1.0) * spec * (line * (0.18 + 0.70 * arc) + inner * 0.22 * arc) * (0.85 + 0.25 * gb);
	} else if (full_flat) {
		// Fully flat: soft frosted glass with no bevel and no highlights. The wallpaper shows
		// through blurred and lifted, cool and light at the top, whiter towards the bottom.
		float vy0 = clamp(local_pos.y / max(box_height, 1.0), 0.0, 1.0);
		vec3 bg = textureLod(screen_tex, SCREEN_UV, 3.5).rgb;
		vec3 frost_col = mix(vec3(0.72, 0.86, 1.0), vec3(0.95, 0.98, 1.0), smoothstep(0.1, 0.85, vy0));
		col = mix(bg * 1.25 + 0.08, frost_col, 0.62);
		// a barely-there edge so the shape stays crisp on bright wallpapers
		float e = (1.0 - smoothstep(0.0, 0.06, depth)) * cover;
		col = mix(col, vec3(1.0), e * 0.12);
	} else if (flat_glass) {
		// Flat liquid glass, like FORGE's cards and top bar: the wallpaper seen clearly
		// through the letter, lifted a little, a thin bright rim and a soft inner edge.
		float rimband = 1.0 - smoothstep(0.0, 0.16, depth);           // a few pixels at the edge
		vec2 off = n * rimband * refract_px * 0.35 * SCREEN_PIXEL_SIZE;
		vec3 bg = textureLod(screen_tex, SCREEN_UV - off, 0.6).rgb;
		col = bg * 1.2 + vec3(0.05, 0.055, 0.07);
		col = mix(col, tint.rgb, 0.08);
		// specular rim: bright on the top-left facing edges, faint all round
		float l1 = max(dot(-n, normalize(vec2(-0.5, -0.86))), 0.0);
		col += vec3(1.0) * rimband * (0.32 + 0.65 * l1) * rim;
		// soft inner shadow just inside the rim on the bottom-right, for a hint of thickness
		float inner = smoothstep(0.08, 0.22, depth) * (1.0 - smoothstep(0.22, 0.45, depth));
		float l2 = max(dot(-n, normalize(vec2(0.5, 0.86))), 0.0);
		col *= 1.0 - inner * l2 * 0.18;
	} else {
		// 3D liquid glass: a clear rounded body that bends the wallpaper strongly at its
		// edges, sharp highlights and a darker refracted rim, no milky haze.
		float bevel = pow(1.0 - depth, 1.8);
		vec2 off = n * bevel * refract_px * 1.25 * SCREEN_PIXEL_SIZE;
		vec3 bg = textureLod(screen_tex, SCREEN_UV - off, 0.4 + bevel * 0.8).rgb;
		float ca = bevel * 0.55;
		bg.r = mix(bg.r, textureLod(screen_tex, SCREEN_UV - off * 1.22, 0.5).r, ca);
		bg.b = mix(bg.b, textureLod(screen_tex, SCREEN_UV - off * 0.78, 0.5).b, ca);
		col = bg * mix(1.12, 0.82, bevel) + vec3(0.02, 0.025, 0.035);
		col = mix(col, tint.rgb, 0.05);
		float l1 = max(dot(-n, normalize(vec2(-0.55, -0.85))), 0.0);
		float l2 = max(dot(-n, normalize(vec2(0.6, 0.8))), 0.0);
		col += vec3(1.0) * pow(bevel, 2.2) * pow(l1, 1.5) * rim * 1.1;
		col += vec3(0.8, 0.9, 1.0) * pow(bevel, 3.0) * l2 * rim * 0.35;
		float edge = (1.0 - smoothstep(0.0, 0.1, depth)) * cover;
		col += vec3(1.0) * edge * 0.18;
	}
	// top of the digits a touch brighter than the bottom
	float vy = clamp(local_pos.y / max(box_height, 1.0), 0.0, 1.0);
	col *= mix(1.06, 0.95, vy);
	float fade = 1.0 - smoothstep(fade_from, fade_to, vy);
	COLOR = vec4(col, cover * opacity * fade);
}
