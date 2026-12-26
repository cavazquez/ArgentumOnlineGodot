extends RefCounted
class_name AudioPlaybackProbe

# Verifica el avance o fin real del sonido. Un único muestreo a los 50 ms
# puede perder un sonido corto cuando el runner tarda en devolver el cuadro.
static func played(owner: Node, wave: int = 17) -> bool:
	if AudioServer.get_driver_name() == "Dummy": return false
	AudioManager.PlayAudio(wave)
	var player := AudioManager._active.get(wave) as AudioStreamPlayer
	if player == null or player.stream == null or player.stream.get_length() <= 0:
		return false
	var completed := [false]
	player.finished.connect(func(): completed[0] = true, CONNECT_ONE_SHOT)
	var deadline := Time.get_ticks_msec() + 3000
	while Time.get_ticks_msec() < deadline:
		if completed[0]: return true
		if is_instance_valid(player) and player.playing and player.get_playback_position() > 0:
			return true
		await owner.get_tree().process_frame
	return false


# La música debe provenir del flujo de login o del paquete PlayMidi del mapa.
static func music_playing(expected_track: int = 0) -> bool:
	var player := AudioManager._music
	var music := AudioServer.get_bus_index(AudioManager.MUSIC_BUS)
	return (
		is_instance_valid(player)
		and music > 0 and player.bus == AudioManager.MUSIC_BUS
		and player.playing
		and player.stream is AudioStreamOggVorbis
		and player.stream.loop
		and player.get_playback_position() > 0.0
		and AudioManager._track > 0
		and (expected_track == 0 or AudioManager._track == expected_track)
		and not AudioServer.is_bus_mute(music) and AudioServer.get_bus_volume_db(music) > -60.0
		and player.volume_db > -60.0
		and not AudioServer.is_bus_mute(AudioServer.get_bus_index("Master"))
	)
