extends Node

# Este driver usa pantallas, señales, Input e inventario reales. No simula la red.
var failed := false
var moved := false
var peer_chat_seen := false

func world_ready(game_id: int) -> bool:
	var game := instance_from_id(game_id) as GameScreen
	return is_instance_valid(game) and game._gameContext.player_map > 0 and game._gameWorld.GetCharacter(game._mainCharacterInstanceId) != null and game._gameContext.playerInventory.GetSlot(0).quantity > 0

func inventory_ack(game_id: int, item_id: int) -> bool:
	var game := instance_from_id(game_id) as GameScreen
	return is_instance_valid(game) and game._gameContext.playerInventory.GetSlot(29).item.index == item_id

func wait_for(predicate: Callable, label: String, seconds: float = 30.0) -> bool:
	var deadline := Time.get_ticks_msec() + int(seconds * 1000)
	while not predicate.call():
		if Time.get_ticks_msec() >= deadline:
			failed = true
			push_error("INTEGRATION_WORLD: plazo agotado: " + label)
			get_tree().quit(1)
			return false
		await get_tree().process_frame
	return true

func _ready() -> void:
	print("R10_NATIVE: ", OS.has_feature("r10_acceptance"))
	print("INTEGRATION_AUDIO_DRIVER: ", AudioServer.get_driver_name())
	var expected_audio := OS.get_environment("PYAO_TEST_AUDIO_DRIVER")
	if not expected_audio.is_empty() and AudioServer.get_driver_name() != expected_audio:
		push_error("El driver de audio activo no coincide con el requerido: " + expected_audio)
		get_tree().quit(1)
		return
	ClientInterface.capabilities_changed.connect(func():
		print("R10_CAPABILITIES: tick=", Time.get_ticks_msec(), " enabled=", ClientInterface.capabilities.enabled))
	var password := OS.get_environment("PYAO_TEST_PASSWORD")
	if password.is_empty():
		push_error("El harness requiere una credencial efímera por entorno")
		get_tree().quit(1)
		return
	var login = load("res://screens/login_screen.tscn").instantiate()
	ScreenController.SwitchScreen(login)
	await get_tree().process_frame
	if expected_audio == "PulseAudio":
		if not await wait_for(func(): return AudioPlaybackProbe.music_playing(AudioManager.INTRO_TRACK), "reproducción de la introducción", 5.0):
			return
		print("INTEGRATION_AUDIO_INTRO: track=", AudioManager._track, " position=", AudioManager._music.get_playback_position())
	login.get_node("%Ip").text = "127.0.0.1"
	login.get_node("%Port").value = int(OS.get_environment("PYAO_TEST_PORT"))
	login.get_node("%UseTLS").button_pressed = true
	login.get_node("%CaPath").text = OS.get_environment("PYAO_TEST_CA")
	login._loginPanel.get_node("%Reg").pressed.emit()
	var login_id: int = login.get_instance_id()
	if not await wait_for(func(): return ScreenController.currentScreen.get_instance_id() != login_id, "pantalla de alta"):
		return
	await get_tree().process_frame
	var creation = ScreenController.currentScreen
	creation._usernameLineEdit.text = OS.get_environment("PYAO_TEST_USERNAME")
	creation._passwordLineEdit.text = password
	creation._confirmPasswordLineEdit.text = password
	creation._emailLineEdit.text = "fixture@example.invalid"
	creation._classOptionButton.select(0)
	creation._raceOptionButton.select(0)
	creation._genderOptionButton.select(0)
	creation._homeOptionButton.select(0)
	creation._submitButton.pressed.emit()
	password = ""
	if not await wait_for(func(): return ScreenController.currentScreen is GameScreen, "alta y login"):
		return
	var game = ScreenController.currentScreen as GameScreen
	var game_id: int = game.get_instance_id()
	if not await wait_for(func(): return world_ready(game_id), "mapa, personaje e inventario"):
		return
	var hub: HubController = game._gameInput
	var inventory: InventoryContainer = hub._inventoryContainer
	if inventory.get_child_count() != 30:
		push_error("INTEGRATION_WORLD: inventario incompleto")
		get_tree().quit(1)
		return
	var item_id: int = game._gameContext.playerInventory.GetSlot(0).item.index
	inventory.GetInventorySlot(0).pressed.emit()
	inventory.DropItem(29, inventory.CreateDragData(0))
	if not await wait_for(func(): return inventory_ack(game_id, item_id), "ACK de inventario en slot 30"):
		return
	if expected_audio == "PulseAudio":
		if not await wait_for(AudioPlaybackProbe.music_playing, "reproducción de la música del mapa", 5.0):
			return
		var track := AudioManager._track
		var position := AudioManager._music.get_playback_position()
		if not await AudioPlaybackProbe.played(self):
			push_error("INTEGRATION_WORLD: el sonido WAV no avanzó en el mixer")
			get_tree().quit(1)
			return
		print("INTEGRATION_AUDIO_PLAYBACK: PASS track=", track, " position=", position, " wave=17")
	print("INTEGRATION_WORLD: READY map=", game._gameContext.player_map, " slots=30 tls=true")
	if not OS.get_environment("PYAO_TEST_CONTROL").is_empty():
		var controller_path := "res://tests/mechanics_client.gd" if OS.get_environment("PYAO_TEST_MECHANICS") == "1" else "res://tests/r10_client.gd"
		var scenario = load(controller_path).new()
		if not await scenario.run(self):
			return
		game = ScreenController.currentScreen as GameScreen
		hub = game._gameInput
	if DisplayServer.get_name() != "headless" and not OS.get_environment("PYAO_TEST_SCREENSHOT").is_empty():
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(OS.get_environment("PYAO_TEST_SCREENSHOT"))
	var duration := maxi(10, int(OS.get_environment("PYAO_TEST_DURATION")))
	var hunger_before := [hub.hunger_stat_bar.value, hub.thirst_stat_bar.value]
	var started := Time.get_ticks_msec()
	var until := started + duration * 1000
	var actions := ["ui_right", "ui_down", "ui_left", "ui_up"]
	var directions := [Vector2i.RIGHT, Vector2i.DOWN, Vector2i.LEFT, Vector2i.UP]
	var sequence := 0
	var next_capture := started + 300000
	while Time.get_ticks_msec() < until:
		if Time.get_ticks_msec() >= next_capture and DisplayServer.get_name() != "headless":
			await RenderingServer.frame_post_draw
			var path := OS.get_environment("PYAO_TEST_SCREENSHOT")
			if not path.is_empty(): get_viewport().get_texture().get_image().save_png(path.get_basename() + "-%04ds.png" % int((Time.get_ticks_msec() - started) / 1000))
			next_capture += 300000
		if not ClientInterface.IsConnected() or not is_instance_valid(game) or game._gameContext.player_stats.hp <= 0:
			push_error("INTEGRATION_WORLD: sesión o personaje perdido")
			get_tree().quit(1)
			return
		var character = game._gameWorld.GetCharacter(game._mainCharacterInstanceId)
		var before: Vector2i = character.gridPosition
		# En una observación breve un único frame lento puede consumir el plazo.
		# Elegir primero una dirección habilitada por el mismo cliente, sin moverlo
		# por fuera de Input ni dar por probado un movimiento que no ocurrió.
		for attempt in range(actions.size()):
			var target: Vector2i = before + directions[sequence % actions.size()]
			if target.x >= 1 and target.x <= 100 and target.y >= 1 and target.y <= 100 and game._CanMoveTo(target.x, target.y):
				break
			sequence += 1
		Input.action_press(actions[sequence % actions.size()])
		await get_tree().create_timer(0.35).timeout
		Input.action_release(actions[sequence % actions.size()])
		await get_tree().create_timer(0.35).timeout
		if not is_instance_valid(character) or not is_instance_valid(hub):
			get_tree().quit(1)
			return
		moved = moved or character.gridPosition != before
		hub._consoleInputLineEdit.show()
		hub._consoleInputLineEdit.grab_focus()
		hub._consoleInputLineEdit.text = "pyao-integration-" + OS.get_environment("PYAO_TEST_INDEX")
		hub._consoleInputLineEdit.text_submitted.emit(hub._consoleInputLineEdit.text)
		await get_tree().create_timer(1.0).timeout
		if not is_instance_valid(hub):
			get_tree().quit(1)
			return
		peer_chat_seen = peer_chat_seen or hub._consoleRichTextLabel.get_parsed_text().contains("pyao-integration-" + OS.get_environment("PYAO_TEST_PEER"))
		sequence += 1
		print("INTEGRATION_WORLD: HEARTBEAT seconds=", (Time.get_ticks_msec() - started) / 1000, " movement=", moved, " peer_chat=", peer_chat_seen)
		# Una casilla ocupada puede bloquear la primera dirección. Probar otra
		# antes de consumir toda una observación corta, sin omitir la aserción.
		var interval := 18.0 if moved and peer_chat_seen else 0.1
		await get_tree().create_timer(minf(interval, maxf(0.0, float(until - Time.get_ticks_msec()) / 1000.0))).timeout
		# El mensaje puede llegar durante la espera, especialmente si el renderer
		# del segundo portable tarda más en procesar el comando de inicio.
		if is_instance_valid(hub):
			peer_chat_seen = peer_chat_seen or hub._consoleRichTextLabel.get_parsed_text().contains("pyao-integration-" + OS.get_environment("PYAO_TEST_PEER"))
	if not moved or not peer_chat_seen:
		push_error("INTEGRATION_WORLD: falta movimiento o chat entre pares")
		get_tree().quit(1)
		return
	if not is_instance_valid(game) or not is_instance_valid(hub):
		get_tree().quit(1)
		return
	var expected_slots: Dictionary = {}
	for slot in range(30):
		var stack: ItemStack = game._gameContext.playerInventory.GetSlot(slot)
		if stack.quantity > 0:
			expected_slots[slot] = [stack.item.index, stack.quantity, stack.equipped]
	var expected_spells: Array = Array(hub.spell_list_panel._spell_ids).duplicate()
	var hunger_after := [hub.hunger_stat_bar.value, hub.thirst_stat_bar.value]
	if duration >= 1800 and (hunger_after[0] >= hunger_before[0] or hunger_after[1] >= hunger_before[1]):
		push_error("INTEGRATION_WORLD: hambre/sed configuradas no progresaron en 30 minutos")
		get_tree().quit(1)
		return
	ClientInterface.DisconnectFromHost()
	if not await wait_for(func(): return not ScreenController.currentScreen is GameScreen, "desconexión"):
		return
	await get_tree().process_frame
	login = ScreenController.currentScreen
	login._loginPanel.get_node("%Username").text = OS.get_environment("PYAO_TEST_USERNAME")
	login._loginPanel.get_node("%Password").text = OS.get_environment("PYAO_TEST_PASSWORD")
	# El runner confirma en Redis que terminó la limpieza de esta conexión.
	print("INTEGRATION_WORLD: RECONNECT_WAIT")
	if not await wait_for(func(): return FileAccess.file_exists(OS.get_environment("PYAO_TEST_RELEASED")), "liberación de sesión anterior"):
		return
	login.measure_login = DisplayServer.get_name() != "headless"
	login._loginPanel.get_node("%Submit").pressed.emit()
	if not await wait_for(func(): return ScreenController.currentScreen is GameScreen, "segundo login"):
		return
	game = ScreenController.currentScreen as GameScreen
	var reconnect_game: WeakRef = weakref(game)
	if not await wait_for(func():
		var restored := reconnect_game.get_ref() as GameScreen
		if not is_instance_valid(restored):
			return false
		for slot in range(30):
			var stack: ItemStack = restored._gameContext.playerInventory.GetSlot(slot)
			var actual: Array = [stack.item.index, stack.quantity, stack.equipped] if stack.quantity > 0 else []
			if actual != expected_slots.get(slot, []):
				return false
		if Array(restored._gameInput.spell_list_panel._spell_ids) != expected_spells:
			return false
		if ClientInterface.capabilities.enabled != ClientCapabilities.REQUESTED:
			return false
		if restored._gameInput.get_node("%LblName").text != OS.get_environment("PYAO_TEST_USERNAME"):
			return false
		return not restored._gameInput._consoleRichTextLabel.get_parsed_text().is_empty() and restored._gameInput.minimap.texture != null,
		"objetos, cantidades, equipo, libro ordenado, consola y minimapa tras reconectar"):
		return
	if DisplayServer.get_name() != "headless":
		if not await wait_for(func(): return game.login_metrics.has("first_draw_us"), "primer cuadro tras reconectar"):
			return
	print("INTEGRATION_WORLD: RECONNECT_STATE ", JSON.stringify({"inventory": expected_slots,
		"spells": expected_spells, "hunger_before": hunger_before, "hunger_after": hunger_after,
		"capabilities": ClientInterface.capabilities.enabled,
		"exact_inventory_and_spell_order": true}))
	AudioManager.Shutdown()
	ClientInterface.DisconnectFromHost()
	# Completar queue_free de la pantalla y la retirada del playback en el mixer.
	await get_tree().process_frame
	await get_tree().process_frame
	if not await wait_for(AudioManager.IsDrained, "liberación del mixer de audio al cerrar", 2.0):
		return
	print("INTEGRATION_WORLD: PASS seconds=", (Time.get_ticks_msec() - started) / 1000)
	if OS.get_environment("PYAO_TEST_VERBOSE") == "1":
		Node.print_orphan_nodes()
	get_tree().quit(0)
