class_name SubnetPalette extends RefCounted

## What each subnet's WORLD is made of: the void behind it, floor, walkway, slab,
## standing objects, falling chunks. Entities, hazards and gameplay signals (the
## capture block, the open gate, the zone-kind hues) keep one colour everywhere —
## they are read by colour, so a theme must not move them.
##
## Presentation only. The entries are const, so a lookup allocates nothing.
##
## Scenery stays at or below 1.0 (chunk_edge excepted, as it always was):
## entities are HDR above 1, and that gap is what keeps them readable.
##
## Face convention, in every entry: the near face (y = max) is lighter than the
## side face (x = max). Face colours are opaque here; the renderer that draws
## them supplies its own alpha.
##
## `wall_body` and `wall_hues` are indexed by wall KIND (heat sink, server
## housing, relay module): the body tints the faces, the hue the wireframe.

const PALETTES := [
	{ # 1 — DMZ: classic ROOTKIT emerald and cyan.
		"ground": Color(0.0088, 0.0248, 0.022),
		"env_bg": Color(0.016, 0.031, 0.027),
		"walkway": Color(0.035, 0.085, 0.075),
		"line": Color(0.07, 0.18, 0.17, 0.60),
		"edge": Color(0.35, 1.00, 0.75, 0.9),
		"glow": Color(0.12, 0.45, 0.34, 0.35),
		"face_near": Color(0.035, 0.125, 0.100),
		"face_side": Color(0.018, 0.070, 0.058),
		"rib": Color(0.20, 0.62, 0.48, 0.75),
		"circuit_hue": Color(0.22, 0.62, 0.44),
		"wall_body": [Color(0.40, 0.95, 0.70), Color(0.40, 0.80, 0.94),
			Color(0.65, 0.76, 0.94)],
		"wall_hues": [Color(0.40, 0.95, 0.70), Color(0.40, 0.80, 0.94),
			Color(0.65, 0.76, 0.94)],
		"prop_top": Color(0.08, 0.20, 0.17),
		"prop_near": Color(0.045, 0.13, 0.11),
		"prop_side": Color(0.025, 0.08, 0.07),
		"prop_edge": Color(0.30, 0.72, 0.55),
		"gate_top": Color(0.07, 0.17, 0.15),
		"gate_edge": Color(0.30, 0.50, 0.44),
		"chunk_top": Color(0.20, 0.09, 0.10),
		"chunk_near": Color(0.13, 0.05, 0.06),
		"chunk_side": Color(0.08, 0.03, 0.04),
		"chunk_edge": Color(1.1, 0.30, 0.28),
		"frame_mix": 0.0,
	},
	{ # 2 — Worm Hive: bruised indigo mass. Acid amber on the floor's own lines,
		# which entities draw over. Standing wireframes draw over THEM, so those
		# turn acid yellow: amber there would pass for the block and gold shards.
		"ground": Color(0.028, 0.016, 0.056),
		"env_bg": Color(0.026, 0.017, 0.044),
		"walkway": Color(0.070, 0.045, 0.125),
		"line": Color(0.18, 0.11, 0.32, 0.60),
		"edge": Color(0.98, 0.74, 0.08, 0.9),
		"glow": Color(0.42, 0.28, 0.05, 0.35),
		"face_near": Color(0.092, 0.052, 0.165),
		"face_side": Color(0.052, 0.029, 0.098),
		"rib": Color(0.66, 0.48, 0.08, 0.75),
		"circuit_hue": Color(0.52, 0.38, 0.10),
		"wall_body": [Color(0.42, 0.30, 0.82), Color(0.52, 0.30, 0.76),
			Color(0.34, 0.38, 0.80)],
		"wall_hues": [Color(0.80, 0.90, 0.12), Color(0.74, 0.88, 0.18),
			Color(0.82, 0.90, 0.30)],
		"prop_top": Color(0.13, 0.085, 0.24),
		"prop_near": Color(0.085, 0.055, 0.165),
		"prop_side": Color(0.048, 0.032, 0.098),
		"prop_edge": Color(0.62, 0.72, 0.10),
		"gate_top": Color(0.12, 0.08, 0.22),
		"gate_edge": Color(0.42, 0.50, 0.18),
		"chunk_top": Color(0.19, 0.10, 0.09),
		"chunk_near": Color(0.125, 0.062, 0.062),
		"chunk_side": Color(0.078, 0.038, 0.045),
		"chunk_edge": Color(1.1, 0.55, 0.12),
		"frame_mix": 0.20,
	},
	{ # 3 — Kernel Core: muted burgundy mass, pale white-gold edges. The mass is
		# kept very dark so scarlet-and-white hostile fire stays on top of it.
		"ground": Color(0.040, 0.014, 0.022),
		"env_bg": Color(0.036, 0.015, 0.022),
		"walkway": Color(0.090, 0.032, 0.044),
		"line": Color(0.21, 0.080, 0.100, 0.60),
		"edge": Color(0.94, 0.85, 0.62, 0.9),
		"glow": Color(0.40, 0.31, 0.18, 0.35),
		"face_near": Color(0.115, 0.036, 0.052),
		"face_side": Color(0.066, 0.021, 0.032),
		"rib": Color(0.68, 0.58, 0.38, 0.75),
		"circuit_hue": Color(0.48, 0.24, 0.25),
		"wall_body": [Color(0.64, 0.20, 0.28), Color(0.58, 0.21, 0.35),
			Color(0.66, 0.25, 0.23)],
		"wall_hues": [Color(0.92, 0.82, 0.56), Color(0.90, 0.86, 0.74),
			Color(0.94, 0.78, 0.56)],
		"prop_top": Color(0.20, 0.062, 0.088),
		"prop_near": Color(0.135, 0.042, 0.060),
		"prop_side": Color(0.080, 0.025, 0.037),
		"prop_edge": Color(0.80, 0.70, 0.48),
		"gate_top": Color(0.17, 0.052, 0.072),
		"gate_edge": Color(0.52, 0.45, 0.32),
		"chunk_top": Color(0.22, 0.065, 0.085),
		"chunk_near": Color(0.145, 0.040, 0.056),
		"chunk_side": Color(0.088, 0.024, 0.036),
		"chunk_edge": Color(1.15, 0.92, 0.58),
		"frame_mix": 0.25,
	},
]

## Subnets are numbered from 1. Anything outside the campaign — including the 0
## of a standalone Terrain fixture — takes the nearest end.
static func for_subnet(number: int) -> Dictionary:
	return PALETTES[clampi(number, 1, PALETTES.size()) - 1]

## A zone panel's border, leaning toward the subnet's edge colour. The zone's
## own hue stays dominant: it is what says which kind of zone this is.
static func frame_tint(palette: Dictionary, zone_hue: Color) -> Color:
	var edge: Color = palette["edge"]
	return zone_hue.lerp(edge, palette["frame_mix"])
