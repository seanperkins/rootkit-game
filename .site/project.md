---
schemaVersion: 1
slug: rootkit-game
title: "ROOTKIT"
tagline: "Compile exploits. Hijack the swarm. Outrun the collapse."
why: "I wanted to build a bullet heaven from scratch in Godot 4 without leaning on image or sound assets — every enemy, projectile, arena, shader, and darksynth stem is generated in code. Centering the weapon system on compiling typed exploit modules (vector + trigger + payload) into 20 fusion recipes, backing it with 4-player deterministic lockstep co-op, and generating the field manual straight from the game's own data tables kept the whole project feeling like one cohesive machine."
kind: game
tags: ["godot", "bullet-heaven", "roguelike", "co-op", "procedural"]
launched: 2026-08-31
links:
  repo: https://github.com/seanperkins/rootkit-game
  other:
    - label: "Download (macOS, Windows, Linux)"
      url: https://github.com/seanperkins/rootkit-game/releases/latest
      primary: true
    - label: "Field manual"
      url: https://seanperkins.github.io/rootkit-game/
cover: ./cover.png
coverAlt: "ROOTKIT Subnet 1 combat: neon wireframe isometric walls, enemy swarm with a red charger telegraph, purple corruption zone, golden cache, wireframe radar, and five compiled exploit rows along the bottom HUD."
screenshots:
  - src: ./shots/subnet-1-combat.png
    alt: "Subnet 1 combat in ROOTKIT: cyan/green isometric vector arena with five compiled exploits firing across an approaching swarm, tactical wireframe radar, and directional screen-edge pips."
    device: desktop
  - src: ./shots/draft-and-fusion.png
    alt: "Level-up module draft screen showing three rarity-bordered cards, live before-and-after stat comparison deltas, fusion recipe completion badges, and a first-run contextual micro-tip."
    device: desktop
  - src: ./shots/pause-inspector.png
    alt: "Three-column Pause and Build Inspector showing live compiled stats, per-exploit DPS and kill/flip breakdown, and the in-run Fusion Radar tracking recipe progress."
    device: desktop
  - src: ./shots/test-bench.png
    alt: "Interactive Test Bench sandbox with target dummies, active multi-exploit weapon fire, live 5-second rolling DPS meter, and a side drawer for editing builds on the fly."
    device: desktop
  - src: ./shots/subnet-2-boss.png
    alt: "Subnet 2 indigo and violet arena palette featuring the multi-segment Worm.exe boss slithering through combat fire and floor zones."
    device: desktop
  - src: ./shots/subnet-3-combat.png
    alt: "Subnet 3 obsidian and crimson arena palette during the Root Cause boss encounter with danger telegraphs, late-game swarm pressure, and full five-row exploit output."
    device: desktop
  - src: ./shots/manual-desktop.png
    alt: "The ROOTKIT Field Manual on desktop: a green-on-black isometric terminal page generated directly from the game's data tables showing headline stats and section navigation."
    device: desktop
  - src: ./shots/manual-phone.png
    alt: "The ROOTKIT Field Manual on mobile: responsive green monospace layout with stacked subnet, enemy, module, and exploit statistics."
    device: phone
videos:
  - src: ./media/trailer.mp4
    title: "ROOTKIT trailer: 48 seconds of gameplay set to the game's generated darksynth soundtrack."
    poster: ./media/trailer-poster.png
  - src: ./media/clips/combat.mp4
    title: "Subnet 1 swarm combat."
    loop: true
  - src: ./media/clips/compile.mp4
    title: "Drafting modules with the live Quick-Peek DPS inspector."
    loop: true
  - src: ./media/clips/bosses.mp4
    title: "Subnet 2 Worm.exe and Subnet 3 Root Cause boss encounters."
    loop: true
  - src: ./media/clips/collapse.mp4
    title: "Escaping the collapsing arena toward the teleporter."
    loop: true
palette:
  source: "tools/manual_template.html (CSS variables); rule is its --rule-hi. Dark only: ROOTKIT and its field manual share one phosphor-on-obsidian terminal look."
  dark:
    ground: "#050908"
    surface: "#0b1310"
    ink: "#8cffb8"
    muted: "#599e7a"
    rule: "#2b5443"
    accent: "#ffbf40"
facts:
  platform: ["macOS", "Windows", "Linux"]
  tech: ["Godot 4.7", "GDScript"]
  builtWith: "Godot 4.7 and GDScript, written with Claude Code"
---

- You are a rogue process in a corporate network: you move, everything else fires itself.
- Compile up to five exploits out of typed **VECTOR + TRIGGER + PAYLOAD** modules, then hold fusion blocks under fire to forge 20 named fusion recipes.
- Fight across a three-subnet campaign with distinct threat palettes, procedural connected arenas, three unique bosses (**Sentinel Array**, **Worm.exe**, **Root Cause**), and post-boss arena collapse escapes.
- Supports 1–4 player **deterministic lockstep co-op** over LAN or room-code relay with UDP hole punching, live Quick-Peek build/DPS/Fusion inspection, full gamepad prompts, and an interactive **Test Bench** sandbox.
- Zero image assets and zero external sound files: all visuals, packed-array combat, beat-quantized ensemble audio, and 120 BPM darksynth stems are synthesized in code.
- Ships with a Field Manual generated straight from the game's data tables so its numbers can never drift from the build.
