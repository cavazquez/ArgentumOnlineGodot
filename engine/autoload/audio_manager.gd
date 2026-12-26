extends Node

var _playbacks: Array[WeakRef] = []
var _active := {}
var _music: AudioStreamPlayer
var _track := 0
var _shutdown := false
var _pending_track := 0
var _web_unlocked := false
const INTRO_TRACK := 1
const MUSIC_BUS := &"music"
const SFX_BUS := &"sfx"
const UI_BUS := &"ui"
const CLICK := preload("res://Assets/Sfx/click.wav")

func Shutdown() -> void:
	_shutdown = true
	StopAll()

func PlayIntroduction() -> void:
	PlayMusic(INTRO_TRACK)

func BeginGame() -> void:
	PlayMusic(0)

func _input(event: InputEvent) -> void:
	if OS.has_feature("web") and not _web_unlocked and ((event is InputEventMouseButton and event.pressed) or (event is InputEventKey and event.pressed)):
		_web_unlocked = true
		PlayMusic(_pending_track)

func TrackPlayback(playback: AudioStreamPlayback) -> void:
	if playback != null: _playbacks.append(weakref(playback))


func _ready() -> void:
	Global.preferences_changed.connect(_apply_volumes)
	_apply_volumes()
	# ClientInterface se registra después de AudioManager entre los autoloads.
	_connect_session_cleanup.call_deferred()

func _connect_session_cleanup() -> void:
	ClientInterface.disconnected.connect(StopAll)

func _exit_tree() -> void:
	Shutdown()
	# El mezclador libera el playback en su siguiente ciclo, también al cerrar
	# desde --quit-after. Esperar sólo aquí evita retener los paquetes Ogg.
	var deadline := Time.get_ticks_msec() + 250
	while not IsDrained() and Time.get_ticks_msec() < deadline:
		OS.delay_msec(5)

func StopAll() -> void:
	_active.clear()
	_music = null
	_track = 0
	_pending_track = 0
	for child in get_children():
		if child is AudioStreamPlayer:
			child.stop()
			child.stream = null
			child.free()

func IsDrained() -> bool:
	_forget_finished_playbacks()
	return get_child_count() == 0 and _playbacks.is_empty()

func _forget_finished_playbacks() -> void:
	for index in range(_playbacks.size() - 1, -1, -1):
		if _playbacks[index].get_ref() == null:
			_playbacks.remove_at(index)

func PlayAudio(waveId:int, prevent_overlap: bool = false) -> void:
	if !ResourceLoader.exists("res://Assets/Sfx/%d.wav" % waveId):
		push_warning("AudioManager: Audio resource not found: %d" % waveId)
		return
	_play_sound(waveId, load("res://Assets/Sfx/%d.wav" % waveId), SFX_BUS, prevent_overlap)

func PlayClick() -> void:
	_play_sound(&"click", CLICK, UI_BUS, true)

func _play_sound(id: Variant, stream: AudioStream, bus: StringName, prevent_overlap: bool) -> void:
	if _shutdown or get_child_count() >= 32: return
	if prevent_overlap and is_instance_valid(_active.get(id)) and _active[id].playing: return
	_forget_finished_playbacks()
	var audioStreamPlayer = AudioStreamPlayer.new()
	audioStreamPlayer.stream = stream
	audioStreamPlayer.bus = bus
	add_child(audioStreamPlayer)
	_active[id] = audioStreamPlayer
	audioStreamPlayer.finished.connect(func():
		if _active.get(id) == audioStreamPlayer: _active.erase(id)
		audioStreamPlayer.queue_free())
	audioStreamPlayer.play()
	var playback: AudioStreamPlayback = audioStreamPlayer.get_stream_playback()
	if playback != null:
		_playbacks.append(weakref(playback))

func PlayMusic(track: int) -> void:
	if _shutdown: return
	_pending_track = track
	if OS.has_feature("web") and not _web_unlocked: return
	if track == _track and is_instance_valid(_music) and _music.playing: return
	if is_instance_valid(_music):
		_music.stop()
		_music.queue_free()
	_music = null
	_track = 0
	if track <= 0: return
	var path := "res://Assets/Music/%d.ogg" % track
	if not ResourceLoader.exists(path):
		push_warning("Pista musical no disponible: %d" % track)
		return
	var stream := load(path) as AudioStreamOggVorbis
	if stream == null: return
	stream = stream.duplicate()
	stream.loop = true
	_music = AudioStreamPlayer.new()
	_music.stream = stream
	_music.bus = MUSIC_BUS
	add_child(_music)
	_track = track
	_music.play()
	var playback := _music.get_stream_playback()
	if playback != null: _playbacks.append(weakref(playback))

func _apply_volumes() -> void:
	_set_volume(MUSIC_BUS, Global.musicVolume)
	_set_volume(SFX_BUS, Global.effectsVolume)
	_set_volume(UI_BUS, Global.interfaceVolume)

func _set_volume(bus: StringName, volume: float) -> void:
	var index := AudioServer.get_bus_index(bus)
	AudioServer.set_bus_mute(index, volume <= 0.0)
	AudioServer.set_bus_volume_db(index, linear_to_db(volume) if volume > 0.0 else -80.0)
