extends SceneTree

## Adaptive stereo stem playback, BusFx DSP chain idempotency & pause ducking,
## Sfx priority pool & ascending pickup combo pitch, and menu ambience/UI SFX.

const Music = preload("res://scripts/audio/music.gd")
const Sfx = preload("res://scripts/audio/sfx.gd")
const BusFx = preload("res://scripts/audio/bus_fx.gd")

const STEM_PATHS := [
	"res://audio/music/hub_ambient.ogg",
	"res://audio/music/subnet1_base.ogg",
	"res://audio/music/subnet1_high.ogg",
	"res://audio/music/subnet2_base.ogg",
	"res://audio/music/subnet2_high.ogg",
	"res://audio/music/subnet3_base.ogg",
	"res://audio/music/subnet3_high.ogg",
	"res://audio/music/boss_layer.ogg",
]

const CASES := [
	"stems_load_and_loop",
	"bus_fx_chain_is_idempotent",
	"music_adaptive_stems_and_ducking",
	"sfx_priority_pool_and_pickup_combo",
	"menu_ambience_and_ui_sfx",
]

var failures := 0
var finished := {}

func _initialize() -> void:
	SaveGame.use_test_paths()
	SaveGame.use_fresh_state()
	print("ROOTKIT — audio mix & stems\n")
	await process_frame
	stems_load_and_loop()
	bus_fx_chain_is_idempotent()
	await music_adaptive_stems_and_ducking()
	await sfx_priority_pool_and_pickup_combo()
	await menu_ambience_and_ui_sfx()
	print("")
	for c in CASES:
		if not finished.has(c):
			print("  FAIL  case '%s' never finished — it aborted part way" % c)
			failures += 1
	if failures == 0: print("  PASS — all cases")
	else: print("  FAIL — %d assertion(s)" % failures)
	quit(1 if failures > 0 else 0)

func _check(label: String, got, want) -> void:
	if got == want or (got is float and want is float and absf(got - want) < 1e-4):
		print("  ok    %s" % label)
	else:
		print("  FAIL  %s — got %s, want %s" % [label, got, want])
		failures += 1

func _count_effect_type(bus_idx: int, cls: String) -> int:
	var n := 0
	for i in AudioServer.get_bus_effect_count(bus_idx):
		if AudioServer.get_bus_effect(bus_idx, i).is_class(cls):
			n += 1
	return n

func stems_load_and_loop() -> void:
	for path: String in STEM_PATHS:
		var s: AudioStreamOggVorbis = Music.load_stem(path)
		var stem_name: String = path.get_file()
		_check("%s loads as AudioStreamOggVorbis" % stem_name, s != null, true)
		if s != null:
			_check("%s loops" % stem_name, s.loop, true)
			_check("%s length > 15s (%.2fs)" % [stem_name, s.get_length()],
				s.get_length() > 15.0, true)
	finished["stems_load_and_loop"] = true

func bus_fx_chain_is_idempotent() -> void:
	BusFx.ensure_all()
	var master_idx := AudioServer.get_bus_index("Master")
	var sfx_idx := AudioServer.get_bus_index(BusFx.SFX_BUS)
	var music_idx := AudioServer.get_bus_index(BusFx.MUSIC_BUS)
	_check("Master bus exists", master_idx >= 0, true)
	_check("SFX bus exists", sfx_idx >= 0, true)
	_check("Music bus exists", music_idx >= 0, true)

	var master_n := AudioServer.get_bus_effect_count(master_idx)
	var sfx_n := AudioServer.get_bus_effect_count(sfx_idx)
	var music_n := AudioServer.get_bus_effect_count(music_idx)
	BusFx.ensure_all()
	BusFx.ensure_all()
	_check("Master limiter installed once",
		_count_effect_type(master_idx, "AudioEffectLimiter"), 1)
	_check("SFX compressor installed once",
		_count_effect_type(sfx_idx, "AudioEffectCompressor"), 1)
	_check("SFX reverb installed once",
		_count_effect_type(sfx_idx, "AudioEffectReverb"), 1)
	_check("Music reverb installed once",
		_count_effect_type(music_idx, "AudioEffectReverb"), 1)
	_check("Music LPF installed once",
		_count_effect_type(music_idx, "AudioEffectLowPassFilter"), 1)
	_check("repeated ensure_all keeps Master count",
		AudioServer.get_bus_effect_count(master_idx), master_n)
	_check("repeated ensure_all keeps SFX count",
		AudioServer.get_bus_effect_count(sfx_idx), sfx_n)
	_check("repeated ensure_all keeps Music count",
		AudioServer.get_bus_effect_count(music_idx), music_n)

	BusFx.set_music_cutoff(BusFx.MUSIC_CUTOFF_DUCKED)
	_check("set_music_cutoff updates LPF to 950 Hz",
		BusFx.get_music_cutoff(), BusFx.MUSIC_CUTOFF_DUCKED)
	BusFx.set_music_cutoff(BusFx.MUSIC_CUTOFF_OPEN)
	_check("set_music_cutoff restores LPF to 20500 Hz",
		BusFx.get_music_cutoff(), BusFx.MUSIC_CUTOFF_OPEN)
	finished["bus_fx_chain_is_idempotent"] = true

func music_adaptive_stems_and_ducking() -> void:
	SaveGame.use_fresh_state()
	var r: Node2D = load("res://scenes/run.tscn").instantiate()
	r.external_drive = true
	root.add_child(r)
	await process_frame

	var music: Node = null
	for child in r.get_children():
		if child.get_script() == Music:
			music = child
			break
	_check("Music node attached to run", music != null, true)
	_check("Music loaded stereo stems", music._has_stems(), true)
	_check("stem_base playing on start", music._stem_base.playing, true)
	_check("stem_high playing on start", music._stem_high.playing, true)
	_check("stem_boss playing on start", music._stem_boss.playing, true)
	_check("initial active subnet is 1", music._active_subnet, 1)
	_check("subnet 1 base stream bound",
		music._stem_base.stream == Music.load_stem("res://audio/music/subnet1_base.ogg"), true)

	r.subnet = 2
	music._process(0.05)
	_check("subnet 2 swap updates active subnet", music._active_subnet, 2)
	_check("subnet 2 base stream bound",
		music._stem_base.stream == Music.load_stem("res://audio/music/subnet2_base.ogg"), true)
	_check("subnet 2 high stream bound",
		music._stem_high.stream == Music.load_stem("res://audio/music/subnet2_high.ogg"), true)
	_check("subnet 2 base keeps playing", music._stem_base.playing, true)

	r.subnet = 3
	music._process(0.05)
	_check("subnet 3 swap updates active subnet", music._active_subnet, 3)
	_check("subnet 3 base stream bound",
		music._stem_base.stream == Music.load_stem("res://audio/music/subnet3_base.ogg"), true)
	_check("subnet 3 high stream bound",
		music._stem_high.stream == Music.load_stem("res://audio/music/subnet3_high.ogg"), true)

	# Drive high threat by dropping local player HP (hurts raise run.threat()).
	r.player_health[r.local_slot] = 1.0
	for _i in 30:
		music._process(0.1)
	_check("high threat raises _stem_high_gain", music._stem_high_gain > 0.7, true)
	_check("high threat brings _stem_high volume up", music._stem_high.volume_db > -10.0, true)

	# CLEARED phase pulls the high-energy layer back down.
	r.phase = r.Phase.CLEARED
	for _i in 30:
		music._process(0.1)
	_check("CLEARED phase drops _stem_high_gain", music._stem_high_gain < 0.05, true)
	r.phase = r.Phase.FIGHTING

	# Boss presence raises _stem_boss_gain.
	var boss_ti: int = r._boss_row
	var bi: int = r.enemies.spawn(Vector2(200, 0), Vector2.ZERO, 100.0, 12.0, boss_ti)
	r._spawn_enemy_state(bi, 100.0)
	r._arriving[bi] = 0.0
	_check("boss_present reports true", r.boss_present(), true)
	for _i in 30:
		music._process(0.1)
	_check("boss presence raises _stem_boss_gain", music._stem_boss_gain > 0.8, true)
	_check("boss presence brings _stem_boss volume up", music._stem_boss.volume_db > -6.0, true)

	# Pause LPF ducking & unpause restoration.
	r.paused = true
	for _i in 12:
		music._process(0.1)
	_check("paused run ducks Music LPF toward 950 Hz",
		BusFx.get_music_cutoff() < 1100.0, true)
	r.paused = false
	for _i in 12:
		music._process(0.1)
	_check("unpaused run restores Music LPF toward 20500 Hz",
		BusFx.get_music_cutoff() > 19000.0, true)

	# End of run stops all stems cleanly.
	r.won = true
	music._process(0.05)
	_check("run win stops stem_base", music._stem_base.playing, false)
	_check("run win stops stem_high", music._stem_high.playing, false)
	_check("run win stops stem_boss", music._stem_boss.playing, false)

	# Leaving the tree while ducked still resets the bus LPF open.
	BusFx.set_music_cutoff(BusFx.MUSIC_CUTOFF_DUCKED)
	r.free()
	await process_frame
	_check("Music _exit_tree restores Music LPF open",
		BusFx.get_music_cutoff(), BusFx.MUSIC_CUTOFF_OPEN)
	finished["music_adaptive_stems_and_ducking"] = true

func sfx_priority_pool_and_pickup_combo() -> void:
	var sfx: Node = Sfx.new()
	root.add_child(sfx)
	await process_frame

	_check("Sfx general pool has 14 voices", sfx._players.size(), Sfx.GENERAL_VOICES)
	_check("Sfx priority pool has 6 voices", sfx._priority_players.size(), Sfx.PRIORITY_VOICES)

	# Play a priority hero sound, then flood 20 general combat hits.
	sfx.play("fusion_complete")
	var hero_player: AudioStreamPlayer = sfx._priority_players[0]
	var hero_stream := hero_player.stream
	_check("fusion_complete routed to priority pool",
		hero_stream != null and sfx._bank["fusion_complete"].has(hero_stream), true)
	_check("fusion_complete priority voice playing", hero_player.playing, true)

	for _i in 20:
		sfx._last_played.erase("hit_light")
		sfx.play("hit_light")
	_check("20 hit_light floods never overwrite priority voice stream",
		hero_player.stream == hero_stream, true)
	_check("20 hit_light floods leave priority voice playing",
		hero_player.playing, true)

	# Ascending pickup combo pitch progression.
	sfx._pickup_streak = 0
	sfx._last_pickup_ms = -999999
	var pitches: Array[float] = []
	for step in 5:
		sfx._last_played.erase("pickup")
		var slot: int = sfx._next
		sfx.play("pickup")
		pitches.append(sfx._players[slot].pitch_scale)
		_check("pickup combo step %d matches scale pitch" % step,
			sfx._players[slot].pitch_scale, sfx.pickup_streak_pitch(step))
	var strictly_ascending := true
	for i in range(1, pitches.size()):
		if pitches[i] <= pitches[i - 1]:
			strictly_ascending = false
	_check("pickup combo pitches ascend strictly", strictly_ascending, true)

	# Streak resets after PICKUP_STREAK_MS idle.
	sfx._last_played.erase("pickup")
	sfx._last_pickup_ms = Time.get_ticks_msec() - Sfx.PICKUP_STREAK_MS - 50
	var reset_slot: int = sfx._next
	sfx.play("pickup")
	_check("pickup streak resets after idle gap", sfx._pickup_streak, 0)
	_check("pickup pitch resets to 1.0 after idle gap",
		sfx._players[reset_slot].pitch_scale, 1.0)

	sfx.free()
	await process_frame
	finished["sfx_priority_pool_and_pickup_combo"] = true

func menu_ambience_and_ui_sfx() -> void:
	SaveGame.use_fresh_state()
	var main: Node = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await process_frame

	_check("meta_screen creates _menu_music", main._menu_music != null, true)
	_check("_menu_music routes to Music bus", main._menu_music.bus, Music.BUS)
	_check("_menu_music loads hub_ambient stem",
		main._menu_music.stream == Music.load_stem("res://audio/music/hub_ambient.ogg"), true)
	_check("_menu_music is playing", main._menu_music.playing, true)
	_check("meta_screen creates _ui_sfx", main._ui_sfx != null, true)

	# ui_click plays at unity pitch on priority pool.
	var click_idx: int = main._ui_sfx._priority_next
	main._play_ui("ui_click")
	var click_voice: AudioStreamPlayer = main._ui_sfx._priority_players[click_idx]
	_check("ui_click plays from ui_click bank",
		main._ui_sfx._bank["ui_click"].has(click_voice.stream), true)
	_check("ui_click plays at unity pitch", click_voice.pitch_scale, 1.0)

	# Unaffordable shop buy plays ui_error.
	var err_idx: int = main._ui_sfx._priority_next
	main._buy(&"cpu_cycles")
	var err_voice: AudioStreamPlayer = main._ui_sfx._priority_players[err_idx]
	_check("unaffordable _buy plays ui_error",
		main._ui_sfx._bank["ui_error"].has(err_voice.stream), true)

	# Affordable shop buy plays ui_buy and increments rank.
	SaveGame.load_state()["salvage"] = 500
	var buy_idx: int = main._ui_sfx._priority_next
	main._buy(&"cpu_cycles")
	var buy_voice: AudioStreamPlayer = main._ui_sfx._priority_players[buy_idx]
	_check("affordable _buy plays ui_buy",
		main._ui_sfx._bank["ui_buy"].has(buy_voice.stream), true)
	_check("affordable _buy increments rank",
		SaveGame.load_state()["buffs"]["cpu_cycles"], 1)

	main.queue_free()
	await process_frame
	finished["menu_ambience_and_ui_sfx"] = true
