extends Node

# Sólo se activa con el parámetro explícito de aceptación. Las credenciales de
# prueba llegan en memoria desde Playwright; nunca se escriben ni se imprimen.
var context: Dictionary

func report(value: Dictionary) -> void:
	JavaScriptBridge.eval("window.PYAO_PROOF = " + JSON.stringify(value), true)

func wait_for(predicate: Callable, label: String, seconds: int = 30) -> bool:
	var until := Time.get_ticks_msec() + seconds * 1000
	while not predicate.call():
		if Time.get_ticks_msec() > until:
			report({"passed": false, "error": label})
			return false
		await get_tree().process_frame
	return true

func wait_command(label: String) -> Dictionary:
	# El primer cliente permanece conectado mientras inicia el segundo.
	if not await wait_for(func(): return JavaScriptBridge.eval("!!window.PYAO_COMMAND", true), label, 300):
		return {}
	var raw: Variant = JavaScriptBridge.eval("JSON.stringify(window.PYAO_COMMAND)", true)
	JavaScriptBridge.eval("delete window.PYAO_COMMAND", true)
	return JSON.parse_string(str(raw))

func check_music(track: int, stage: String) -> bool:
	if not await wait_for(func(): return AudioPlaybackProbe.music_playing(track), "Ogg en bucle: " + stage):
		return false
	var player := AudioManager._music
	var initial := player.get_playback_position()
	if not await wait_for(func(): return is_instance_valid(player) and player.get_playback_position() > initial, "Avance de música: " + stage):
		return false
	var count := 0
	for child in AudioManager.get_children():
		if child is AudioStreamPlayer and child.stream is AudioStreamOggVorbis and child.playing:
			count += 1
	if count != 1 or player != AudioManager._music or not AudioPlaybackProbe.music_playing(track):
		report({"passed": false, "error": "Música duplicada o interrumpida: " + stage, "players": count})
		return false
	return true

func preferences() -> bool:
	Global.dialogFontSize = 14
	Global.effectsVolume = 0.8
	Global.interfaceVolume = 0.4
	if Global.save_preferences() != OK: return false
	var config := ConfigFile.new()
	WebPreferences.load_config(config, "user://options.cfg")
	config.set_value("future", "unknown_option", "preserved")
	WebPreferences.save_config(config, "user://options.cfg")
	if Global.save_preferences() != OK: return false
	var key := InputEventKey.new()
	key.physical_keycode = KEY_F8
	if InputBindings.assign(&"Attack", key) != OK: return false
	if SavedCredentials.save_username(context.username) != OK: return false
	WebPreferences.select_endpoint("wss://other-server.example.invalid:7668")
	var separated := Global.dialogFontSize == 12 and SavedCredentials.load_username().is_empty()
	WebPreferences.select_endpoint(context.endpoint)
	return separated and persisted()

func persisted() -> bool:
	var config := ConfigFile.new()
	var loaded := WebPreferences.load_config(config, "user://options.cfg")
	return (
		loaded == OK and Global.dialogFontSize == 14
		and is_equal_approx(Global.effectsVolume, 0.8) and is_equal_approx(Global.interfaceVolume, 0.4)
		and SavedCredentials.load_username() == context.username
		and InputBindings.encode(InputMap.action_get_events(&"Attack")[0]).get("physical") == KEY_F8
		and config.get_value("future", "unknown_option") == "preserved"
	)

func _ready() -> void:
	await get_tree().process_frame
	var raw: Variant = JavaScriptBridge.eval("JSON.stringify(window.PYAO_TEST_CONTEXT || {})", true)
	var parsed: Variant = JSON.parse_string(str(raw))
	if not parsed is Dictionary or not parsed.get("endpoint", "").begins_with("wss://"):
		report({"passed": false, "error": "Contexto de prueba inválido"})
		return
	context = parsed
	WebPreferences.select_endpoint(context.endpoint)
	if context.get("mode") == "persistence":
		var restored := persisted()
		report({"passed": restored, "phase": "reload", "preferences": restored, "reloaded": true})
		return
	if context.get("mode") == "storage_blocked":
		Global.dialogFontSize = 14
		var saved := Global.save_preferences() == OK
		Global.reload_preferences()
		report({"passed": saved and Global.dialogFontSize == 14 and not WebPreferences.last_error.is_empty(), "session_fallback": saved, "visible_warning": not WebPreferences.last_error.is_empty()})
		return
	JavaScriptBridge.eval("window.PYAO_AUDIO_READY = true", true)
	if not await wait_for(func(): return JavaScriptBridge.eval("navigator.userActivation.hasBeenActive", true), "Gesto real para iniciar audio web"): return
	if not await check_music(AudioManager.INTRO_TRACK, "primera interacción"): return
	var signup := await wait_command("Alta")
	if signup.is_empty(): return
	var login := ScreenController.currentScreen
	login.get_node("%Ip").text = context.endpoint
	login.get_node("%CaPath").text = ""
	login._loginPanel.get_node("%Reg").pressed.emit()
	var login_id: int = login.get_instance_id()
	if not await wait_for(func(): return ScreenController.currentScreen.get_instance_id() != login_id, "Alta por WSS"): return
	await get_tree().process_frame
	var creation := ScreenController.currentScreen
	creation._usernameLineEdit.text = context.username
	creation._passwordLineEdit.text = signup.password
	creation._confirmPasswordLineEdit.text = signup.password
	signup.clear()
	creation._emailLineEdit.text = "browser@example.invalid"
	creation._classOptionButton.select(0)
	creation._raceOptionButton.select(0)
	creation._genderOptionButton.select(0)
	creation._homeOptionButton.select(0)
	# Simular un cuadro lento durante el primer mapa: JS recibe toda la ráfaga
	# de login aunque Godot todavía no pueda drenar WebSocketPeer.
	ClientInterface.set_process(false)
	creation._submitButton.pressed.emit()
	await get_tree().create_timer(2.0).timeout
	ClientInterface.set_process(true)
	if not await wait_for(func(): return ScreenController.currentScreen is GameScreen, "Login por WSS"): return
	var game := ScreenController.currentScreen as GameScreen
	if not await wait_for(func(): return game._gameContext.player_map > 0 and game._gameWorld.GetCharacter(game._mainCharacterInstanceId) != null and game._gameContext.playerInventory.GetSlot(0).quantity > 0, "Mapa e inventario web"):
		var quantities: Array[int] = []
		for index in game._gameContext.playerInventory.GetSize(): quantities.append(game._gameContext.playerInventory.GetSlot(index).quantity)
		report({"passed": false, "error": "Mapa e inventario web", "map": game._gameContext.player_map, "actor_id": game._mainCharacterInstanceId, "actor_present": game._gameWorld.GetCharacter(game._mainCharacterInstanceId) != null, "quantities": quantities})
		return
	var actor = game._gameWorld.GetCharacter(game._mainCharacterInstanceId)
	if not await check_music(int(context.track), "primer mapa"): return
	var before: Vector2i = actor.gridPosition
	for action in ["ui_right", "ui_down", "ui_left", "ui_up"]:
		Input.action_press(action)
		await get_tree().create_timer(0.2).timeout
		Input.action_release(action)
		await get_tree().create_timer(0.15).timeout
		if actor.gridPosition != before: break
	var movement: bool = actor.gridPosition != before
	var saved := preferences()
	var audio := await AudioPlaybackProbe.played(self)
	await RenderingServer.frame_post_draw
	var rendered := get_viewport().get_texture().get_image().get_width() >= 640
	var secure := ClientInterface._websocket != null and ClientInterface.IsConnected()
	var passed := secure and saved and movement and audio and rendered
	report({
		"passed": passed, "phase": "entered", "login": secure, "preferences": saved,
		"input": movement, "audio": audio, "audio_driver": AudioServer.get_driver_name(),
		"user_activation": JavaScriptBridge.eval("navigator.userActivation.hasBeenActive", true),
		"intro": AudioManager.INTRO_TRACK, "music": AudioManager._track, "rendering": rendered,
		"wss": secure, "map": game._gameContext.player_map,
		"slots": game._gameInput._inventoryContainer.get_child_count(),
		"profile": ClientInterface.local_character_key(context.username)
	})
	if not passed or not await exchange(game): return
	if context.reconnect:
		await reconnect()

func exchange(game: GameScreen) -> bool:
	var pair := await wait_command("Segundo jugador")
	if pair.is_empty(): return false
	var entry := game._gameInput._consoleInputLineEdit
	entry.show()
	entry.grab_focus()
	entry.text = "\\%s %s" % [pair.peer, pair.message]
	entry.text_submitted.emit(entry.text)
	var console := game._gameInput._consoleRichTextLabel
	# El servidor devuelve un eco al emisor. Exigimos el mensaje único del otro.
	if not await wait_for(func(): return console.get_parsed_text().contains(pair.expected), "Susurro del otro navegador", 90):
		return false
	report({"passed": ClientInterface.IsConnected(), "phase": "chat", "received": pair.expected})
	return true

func reconnect() -> void:
	if (await wait_command("Desconexión")).is_empty(): return
	ClientInterface.DisconnectFromHost()
	if not await check_music(AudioManager.INTRO_TRACK, "volver al login"): return
	report({"passed": not ClientInterface.IsConnected(), "phase": "offline", "intro": AudioManager._track})
	var route := await wait_command("Reconexión")
	if route.is_empty(): return
	var login := ScreenController.currentScreen
	login.get_node("%Ip").text = context.endpoint
	login.get_node("%CaPath").text = ""
	login._loginPanel.get_node("%Username").text = context.username
	login._loginPanel.get_node("%Password").text = route.password
	route.erase("password")
	login._loginPanel.get_node("%RememberUsername").button_pressed = true
	login._loginPanel.get_node("%Submit").pressed.emit()
	if not await wait_for(func(): return ScreenController.currentScreen is GameScreen, "Reconexión WSS"): return
	var game := ScreenController.currentScreen as GameScreen
	var start := Vector2i(int(route.x), int(route.y))
	if not await wait_for(func():
		var actor := game._gameWorld.GetCharacter(game._mainCharacterInstanceId)
		return game._map_ready and game._gameContext.player_map == route.map and actor != null and actor.gridPosition == start,
		"Llegada al portal"): return
	if not await check_music(int(context.track), "reconexión"): return
	get_viewport().gui_release_focus()
	Input.action_press(route.action)
	await get_tree().create_timer(0.15).timeout
	Input.action_release(route.action)
	if not await wait_for(func(): return game._map_ready and game._gameContext.player_map == route.destination, "Cambio de mapa"): return
	if not await check_music(int(route.track), "nuevo mapa"): return
	report({
		"passed": ClientInterface._websocket != null and ClientInterface.IsConnected(), "phase": "portal",
		"reconnected_music": context.track, "map": game._gameContext.player_map, "music": AudioManager._track
	})
