class_name Liquid
extends RefCounted
## Shared rules for Liquid Glass motion (morphing and the water-drop lens).
## Everything follows the UI glass style: full on liquid/mist, softer on frosted,
## and a plain slide on matte (matte = maximum performance, no extra passes).

static func style() -> String:
	return Config.get_s("appearance.glass_style")

## 0..1 strength of the morph (stretch / neck / droplet). 0 = plain slide.
static func morph() -> float:
	if not Config.get_b("appearance.morph") or Config.get_b("motion.reduce"):
		return 0.0
	match style():
		"matte":
			return 0.0
		"frosted":
			return 0.55
	return 1.0

## 0..1 strength of the water-drop magnifier while a highlight is moving.
static func drop() -> float:
	if not Config.get_b("appearance.drop") or Config.get_b("motion.reduce"):
		return 0.0
	match style():
		"matte":
			return 0.0
		"frosted":
			return 0.6
	return 1.0

## A smaller "tail" rect that lags behind the head: centred on tail_c, shrinking as it
## gets further away (like the back of a drop being pulled along).
static func tail_rect(head: Rect2, tail_c: Vector2, vertical: bool) -> Rect2:
	var dist := (tail_c - head.get_center()).length()
	var main := head.size.y if vertical else head.size.x
	var shrink := clampf(1.0 - dist / maxf(main * 2.6, 1.0), 0.42, 1.0)
	var s := head.size
	if vertical:
		s = Vector2(s.x * lerpf(0.86, 1.0, shrink), s.y * shrink)
	else:
		s = Vector2(s.x * shrink, s.y * lerpf(0.78, 1.0, shrink))
	return Rect2(tail_c - s * 0.5, s)
