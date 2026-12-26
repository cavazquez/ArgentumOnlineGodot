extends Node

var _failed := false

class GamepadHub extends HubController:
	var attacks := 0
	var exits := 0
	func _ready() -> void:
		set_process(false)
		_gameContext = GameContext.new()
	func _attack() -> void:
		attacks += 1
	func _exit_game() -> void:
		exits += 1

func _test_controller() -> void:
	var game: GameScreen = load("res://screens/game_screen.tscn").instantiate()
	var root := game._gameInput
	var line := root._consoleInputLineEdit
	root.owner = null
	game.remove_child(root)
	root.set_script(GamepadHub)
	var hub := root as GamepadHub
	hub._consoleInputLineEdit = line
	add_child(hub)
	game.free()
	line.hide()
	var button := InputEventJoypadButton.new()
	button.button_index = JOY_BUTTON_X
	button.device = 0
	_check(InputBindings.assign(&"Attack", button) == OK, "No se pudo asignar el botón")
	InputBindings.reload_profile()
	get_viewport().gui_release_focus()
	button.pressed = true
	get_viewport().push_input(button)
	get_viewport().push_input(button)
	_check(hub.attacks == 1, "Ataque de botón ausente o repetido")
	hub.notification(NOTIFICATION_APPLICATION_FOCUS_OUT)
	button.pressed = false
	get_viewport().push_input(button)
	button.pressed = true
	get_viewport().push_input(button)
	hub.notification(NOTIFICATION_APPLICATION_FOCUS_IN)
	get_viewport().push_input(button)
	_check(hub.attacks == 1, "Ataque sin foco o al recuperar el foco con el botón sostenido")
	for block in ["chat", "capture", "trade", "modal"]:
		button.pressed = false
		get_viewport().push_input(button)
		var dialog := Window.new()
		dialog.visible = block == "modal"
		hub.add_child(dialog)
		line.visible = block == "chat"
		InputBindings.capturing = block == "capture"
		hub._gameContext.trading = block == "trade"
		button.pressed = true
		get_viewport().push_input(button)
		_check(hub.attacks == 1, "Ataque recibido durante " + block)
		dialog.free()
	line.hide()
	InputBindings.capturing = false
	hub._gameContext.trading = false
	button.pressed = false
	get_viewport().push_input(button)
	button.pressed = true
	get_viewport().push_input(button)
	_check(hub.attacks == 2, "El control no se rearmó")
	var axis := InputEventJoypadMotion.new()
	axis.device = 0
	axis.axis = JOY_AXIS_RIGHT_X
	var controls := ControlsWindow.new()
	add_child(controls)
	controls._action = &"Attack"
	InputBindings.capturing = true
	axis.axis_value = -0.1
	controls._input(axis)
	_check(InputBindings.capturing, "La zona muerta interrumpe la captura")
	axis.axis_value = -0.72
	controls._input(axis)
	var assigned := InputMap.action_get_events(&"Attack")
	_check(not InputBindings.capturing and assigned[0] is InputEventJoypadMotion and assigned[0].axis_value == -1.0 and is_equal_approx(axis.axis_value, -0.72), "Captura de eje negativo no normalizada")
	controls.free()
	axis.axis_value = 1.0
	_check(InputBindings.assign(&"Attack", axis) == OK, "No se pudo asignar el eje")
	InputBindings.reload_profile()
	for value in [0.18, 0.4, -1.0, 0.0]:
		axis.axis_value = value
		get_viewport().push_input(axis)
	_check(hub.attacks == 2, "El eje opuesto o la zona muerta activaron ataque")
	for value in [0.9, 0.85, 0.4, 0.55, 0.15, 1.0]:
		axis.axis_value = value
		get_viewport().push_input(axis)
	_check(hub.attacks == 4, "El eje repite por fluctuaciones o no se rearma")
	var keyboard: InputEventKey = InputMap.action_get_events("Attack").back().duplicate()
	keyboard.pressed = true
	get_viewport().push_input(keyboard)
	_check(hub.attacks == 5, "Se perdió el ataque con teclado")
	InputBindings.restore(&"Attack")
	button.pressed = false
	get_viewport().push_input(button)
	InputBindings.assign(&"ExitGame", button)
	button.pressed = true
	get_viewport().push_input(button)
	_check(hub.exits == 0, "Salió antes de soltar el botón")
	button.pressed = false
	get_viewport().push_input(button)
	get_viewport().push_input(button)
	_check(hub.exits == 1, "No se admitió exactamente una salida")
	InputBindings.restore(&"ExitGame")
	hub.free()

func _check(ok: bool, message: String) -> void:
	if not ok:
		_failed = true
		push_error("PHASE_SMOKE: " + message)

func _ready() -> void:
	Engine.max_fps = 120
	_run.call_deferred()

func _run() -> void:
	await get_tree().process_frame
	# Alta rechazada y desconexión pueden ocurrir en el mismo cuadro. Sólo
	# permanece un diálogo exclusivo visible, incluso al cambiar de pantalla.
	var first_alert := Utils.ShowAlertDialog("Alta rechazada", "Cuenta de prueba", self)
	var disconnect_alert := Utils.ShowAlertDialog("Desconectado", "Conexión de prueba", self)
	_check(not first_alert.visible and disconnect_alert.visible, "Los diálogos de autenticación se superponen")
	Utils.DismissAlerts(self)
	_check(not disconnect_alert.visible, "El diálogo sobrevivió al cierre de su pantalla")
	await get_tree().process_frame
	# El dispatcher puede probarse sin instanciar GameScreen ni una sesión.
	var decoder := AOMessageDispatcher.new()
	var received := []
	decoder.message_decoded.connect(func(handler, payload, has_payload): received.append([handler, payload, has_payload]))
	var fixtures: Array = JSON.parse_string(FileAccess.get_file_as_string("res://protocol/fixtures.json"))
	for fixture in fixtures:
		if fixture.name not in ["logged", "visual_damage", "projectile_explicit_endpoints"]: continue
		decoder.dispatch(String(fixture.hex).hex_decode())
	_check(received.size() == 3, "No se decodificaron los tres mensajes independientes")
	if received.size() != 3:
		get_tree().quit(1)
		return
	_check(received[0][0] == &"_HandleLogged", "Logged=0 dejó de despacharse")
	_check(received[1][1].valid and received[1][1].amount == 20, "Daño visual no coincide con la fixture")
	_check(received[2][1].valid and received[2][1].source == 7 and received[2][1].target == 8, "Se mezclaron extremos del proyectil")
	var ping_game := GameScreen.new()
	ping_game._gameContext.pingTime = 1000
	ping_game._HandlePong(1042)
	_check(Global.pingStatus == "42 ms", "RTT no mide el reloj monotónico")
	ping_game._gameContext.pingTime = 2000
	ping_game._UpdatePingStatus(8000)
	_check(Global.pingStatus == "Sin respuesta" and ping_game._gameContext.pingTime == 2000, "El timeout abrió una medición ambigua")
	ping_game._HandlePong(8050)
	_check(Global.pingStatus == "Sin respuesta" and ping_game._gameContext.pingTime == 0, "Pong tardío produjo un RTT engañoso")
	ping_game._HandlePong(8051)
	_check(Global.pingStatus == "Sin respuesta", "Pong sin petición actualizó la UI")
	ping_game.free()
	_test_controller()
	# Reasignar un dispositivo conserva los demás, y restaurar recupera el preset.
	var original := InputMap.action_get_events(&"Attack").duplicate(true)
	var joy := InputEventJoypadButton.new()
	joy.button_index = JOY_BUTTON_A
	_check(InputBindings.assign(&"Attack", joy) == OK, "No se guardó gamepad")
	_check(InputMap.action_get_events(&"Attack").size() == original.size() + 1, "Reasignar gamepad perdió las teclas")
	var key := InputEventKey.new()
	key.physical_keycode = KEY_E
	_check(not InputBindings.conflicts(&"Attack", key).is_empty(), "No se detectó conflicto con equipar")
	_check(InputBindings.decode({"type":"joy_button", "button":-1}) == null, "Se aceptó un botón inválido")
	_check(InputBindings.restore(&"Attack") == OK, "No se restauró el preset")
	_check(InputMap.action_get_events(&"Attack").size() == original.size(), "Restauración incompleta")
	var controls := ControlsWindow.new()
	add_child(controls)
	controls.popup_centered()
	await get_tree().process_frame
	var previous_file := FileAccess.get_file_as_string(InputBindings.PATH)
	controls._action = &"Attack"
	InputBindings.capturing = true
	key.pressed = true
	controls._input(key)
	_check(controls._confirmation.visible and controls._confirmation.dialog_text.contains("Equipar objeto"), "La colisión no se mostró antes de aplicar")
	controls._confirmation.get_cancel_button().pressed.emit()
	await get_tree().process_frame
	_check(FileAccess.get_file_as_string(InputBindings.PATH) == previous_file, "Cancelar una colisión modificó los controles")
	controls._action = &"Attack"
	InputBindings.capturing = true
	var replacement := InputEventKey.new()
	replacement.physical_keycode = KEY_Z
	replacement.ctrl_pressed = true
	replacement.alt_pressed = true
	replacement.pressed = true
	controls._input(replacement)
	_check(InputMap.action_get_events(&"Attack")[0].physical_keycode == KEY_Z, "No se aplicó la reasignación desde la ventana")
	InputBindings._install(&"Attack", original)
	var reload = load("res://engine/autoload/input_bindings.gd").new()
	add_child(reload)
	_check(InputMap.action_get_events(&"Attack")[0].physical_keycode == KEY_Z and InputMap.action_get_events(&"Attack")[0].ctrl_pressed, "El reinicio perdió el binding guardado")
	reload.restore(&"Attack")
	reload.queue_free()
	controls.close_requested.emit()
	await get_tree().process_frame
	# El mismo slot deja de mostrar información vieja al vaciarse.
	var slot: InventorySlot = load("res://ui/hub/inventory_slot.tscn").instantiate()
	add_child(slot)
	var item := Item.new()
	item.index = 139
	item.name = "Pescado"
	var stack := ItemStack.new(2, false, item)
	slot.SetDescription(stack)
	_check(slot.tooltip_text.contains("Pescado") and slot.tooltip_text.contains("2"), "Tooltip incompleto")
	stack.quantity = 0
	slot.SetDescription(stack)
	_check(slot.tooltip_text.is_empty(), "Tooltip de un slot vacío")
	slot.queue_free()
	# Las cantidades rápidas se reconstruyen al cambiar el stock y nunca lo exceden.
	var merchant := MerchantPanel.new()
	add_child(merchant)
	var inventory := Inventory.new(30)
	merchant.SetMerchantInventory(inventory)
	merchant.SetPlayerInventory(Inventory.new(30))
	item.salePrice = 8
	for count in [0, 1, 99, 100, 101, 32767]:
		inventory.SetSlot(0, ItemStack.new(count, false, item))
		merchant._Select(0, "buy")
		_check(merchant._quantitySpinBox.max_value == clampi(count, 1, 10000), "Stock y máximo divergen")
		var labels := {}
		for button in merchant._quick.get_children():
			_check(not labels.has(button.text), "Presets duplicados")
			labels[button.text] = true
		_check((count == 0) == labels.is_empty(), "Presets inválidos para stock cero")
	merchant.queue_free()
	# Cambios repetidos de apariencia no acumulan offset de cabeza/casco.
	var character: Character = load("res://engine/character/character.tscn").instantiate()
	add_child(character)
	var cfg := ConfigFile.new()
	cfg.set_value("foreign", "keep", 99)
	cfg.set_value("audio", "volume_db", -7.5)
	cfg.set_value("audio", "music_volume", 0.45)
	cfg.set_value("ui", "use_custom_cursor", true)
	cfg.set_value("ui", "console_font_size", 99)
	cfg.save("user://options.cfg")
	Global._ready()
	_check(Global.consoleFontSize == 24 and Global.useCustomCursor, "No se normalizó la preferencia anterior")
	_check(Global.effectsVolume == 1.0 and Global.interfaceVolume == 1.0 and is_equal_approx(Global.musicVolume, 0.45), "Preferencias de audio incompatibles con el perfil anterior")
	Global.effectsVolume = 0.25
	Global.interfaceVolume = 0.75
	Global.nameFontSize = 18
	Global.showNames = false
	Global.showFPS = true
	_check(not character._nameLabel.visible and character._nameLabel.get_theme_font_size("font_size") == 18, "Las preferencias no llegaron al personaje existente")
	_check(Global.save_preferences() == OK, "No se guardaron preferencias")
	Global.effectsVolume = 0.0
	Global.interfaceVolume = 0.0
	Global.nameFontSize = 12
	Global.showNames = true
	Global._ready()
	cfg.load("user://options.cfg")
	_check(Global.nameFontSize == 18 and not Global.showNames and Global.showFPS, "Reiniciar perdió las preferencias visuales")
	_check(Global.effectsVolume == 0.25 and Global.interfaceVolume == 0.75 and is_equal_approx(Global.musicVolume, 0.45), "No se restauraron los tres canales de audio")
	_check(cfg.get_value("foreign", "keep") == 99 and cfg.get_value("audio", "volume_db") == -7.5, "La migración perdió claves o volumen anteriores")
	var newcomer: Character = load("res://engine/character/character.tscn").instantiate()
	add_child(newcomer)
	_check(not newcomer._nameLabel.visible and newcomer._nameLabel.get_theme_font_size("font_size") == 18, "Los personajes nuevos ignoran las preferencias")
	newcomer.queue_free()
	Global.consoleFontSize = 12
	Global.nameFontSize = 12
	Global.showNames = true
	Global.showFPS = false
	Global.useCustomCursor = false
	character.renderer.body = 1
	character.renderer.head = 1
	character.renderer.helmet = 1
	var head := character.renderer._headAnimatedSprite.position
	var helmet := character.renderer._helmetAnimatedSprite.position
	for i in range(5):
		character.renderer.body = Consts.CuerpoFragataFantasmal
		character.renderer.head = Consts.CabezaCasper
		character.renderer.body = 1
		character.renderer.head = 1
	_check(character.renderer._headAnimatedSprite.position == head and character.renderer._helmetAnimatedSprite.position == helmet, "La cabeza o el casco acumulan desplazamiento")
	# Cuerpos raciales que publica pyao, cabezas propias y cuatro orientaciones.
	var weapon_position := character.renderer._weaponAnimatedSprite.position
	var shield_position := character.renderer._shieldAnimatedSprite.position
	for racial in [[1, 1, Vector2(0, 3)], [5, 301, Vector2.ZERO], [4, 401, Vector2.ZERO], [1, 1, Vector2(0, 3)]]:
		character.renderer.body = racial[0]
		character.renderer.head = racial[1]
		var data = GameAssets.BodyAnimationList[racial[0]]
		var expected_head: Vector2 = character.renderer._head_base + Vector2(data.offsetX, data.offsetY) + racial[2]
		var expected_helmet: Vector2 = character.renderer._helmet_base + Vector2(data.offsetX, data.offsetY) + racial[2]
		for heading in [Enums.Heading.North, Enums.Heading.East, Enums.Heading.South, Enums.Heading.West]:
			character.renderer.heading = heading
			character.renderer.Stop()
			_check(character.renderer._headAnimatedSprite.position == expected_head and character.renderer._helmetAnimatedSprite.position == expected_helmet, "Alineación racial incorrecta en una orientación")
			_check(character.renderer._weaponAnimatedSprite.position == weapon_position and character.renderer._shieldAnimatedSprite.position == shield_position, "Cambiar raza/orientación desplazó arma o escudo")
	# El cuello debe tocar el cuerpo también al caminar, sin alterar otras razas.
	character.renderer.body = 1
	character.renderer.head = 3
	for direction in ["north", "east", "south", "west"]:
		var face := character.renderer._headAnimatedSprite
		var face_texture := face.sprite_frames.get_frame_texture("idle_" + direction, 0)
		var neck_bottom := face.position.y - face_texture.get_height() / 2.0 + face_texture.get_image().get_used_rect().end.y
		for animation in ["idle_" + direction, "walk_" + direction]:
			var torso := character.renderer._bodyAnimatedSprite
			for frame in range(torso.sprite_frames.get_frame_count(animation)):
				var texture := torso.sprite_frames.get_frame_texture(animation, frame)
				var collar_top := torso.position.y - texture.get_height() / 2.0 + texture.get_image().get_used_rect().position.y
				_check(neck_bottom >= collar_top, "Hueco entre cabeza y cuerpo en %s, cuadro %d" % [animation, frame])
	# El yelmo de placas debe dejar libres los ojos y conservar el anclaje racial.
	for racial in [[1, 3], [5, 301], [4, 401]]:
		character.renderer.body = racial[0]
		character.renderer.head = racial[1]
		character.renderer.helmet = 3
		for heading in [Enums.Heading.North, Enums.Heading.East, Enums.Heading.South, Enums.Heading.West]:
			character.renderer.heading = heading
			character.renderer.Stop()
			var cap := character.renderer._helmetAnimatedSprite
			var face := character.renderer._headAnimatedSprite
			var cap_texture := cap.sprite_frames.get_frame_texture(cap.animation, 0)
			var face_texture := face.sprite_frames.get_frame_texture(face.animation, 0)
			var brim := cap.position.y - cap_texture.get_height() / 2.0 + cap_texture.get_image().get_used_rect().end.y
			var eyes := face.position.y - face_texture.get_height() / 2.0 + 7.0
			_check(brim <= eyes, "El yelmo de placas tapa los ojos")
			character.renderer.body = racial[0]
			character.renderer.head = racial[1]
			_check(cap.position.y - face.position.y == -23, "El ajuste del yelmo se pierde o acumula al cambiar la apariencia")
		character.renderer.helmet = 1
		_check(character.renderer._helmetAnimatedSprite.position.y - character.renderer._headAnimatedSprite.position.y == -15, "El ajuste del yelmo se aplica a otro casco")
	character.renderer.body = GameAssets.BodyAnimationList.size() + 1
	character.renderer.head = -1
	character.renderer.helmet = -1
	_check(character.renderer._headAnimatedSprite.sprite_frames != null and character.renderer._bodyAnimatedSprite.sprite_frames != null and character.renderer._helmetAnimatedSprite.sprite_frames != null, "Falta fallback de apariencia ausente")
	character.queue_free()
	# Regenerar los atlas conserva ambos ajustes y no los copia a otros cuerpos.
	var exporter = load("res://Tools/Exportador.gd").new()
	for sample in [
		["res://Resources/Character/Bodies/body_1.tres", &"head_offset", Vector2(0, 3)],
		["res://Resources/Character/Bodies/body_4.tres", &"head_offset", Vector2.ZERO],
		["res://Resources/Character/Helmets/helmet_3.tres", &"avatar_offset", Vector2(0, -8)],
	]:
		var regenerated := SpriteFrames.new()
		exporter._PreserveAlignment(regenerated, sample[0])
		_check(regenerated.get_meta(sample[1], Vector2.ZERO) == sample[2], "Regenerar un atlas pierde su ajuste de alineación")
	exporter.free()
	# El timeout pertenece al efecto: fin natural, watchdog y cambio de mapa
	# deben liberar ambos sin callbacks posteriores sobre nodos desaparecidos.
	var world: MapContainer = load("res://engine/map_container.tscn").instantiate()
	add_child(world)
	world.LoadMap(2)
	for cleanup in ["finished", "timeout", "map"]:
		world.PlayWorldEffect(Vector2(32, 32), 1, 1)
		var anchors := world._GetLayer("Layer3").get_children().filter(func(node): return node.get_meta("pyao_dynamic_fx", false))
		_check(anchors.size() == 1, "FX del mundo ausente")
		if anchors.size() != 1: continue
		var anchor: Node2D = anchors[0]
		var watchdog := anchor.get_node_or_null("EffectTimeout") as Timer
		_check(watchdog != null and is_equal_approx(watchdog.wait_time, 10.0), "Watchdog no pertenece al efecto o cambió su plazo")
		if watchdog == null: continue
		var released_anchor: WeakRef = weakref(anchor)
		var released_watchdog: WeakRef = weakref(watchdog)
		watchdog.start(0.02)
		match cleanup:
			"finished": (anchor.get_child(0) as CharacterEffect).stop_effect()
			"map": world.LoadMap(1)
		await get_tree().create_timer(0.06).timeout
		await get_tree().process_frame
		_check(released_anchor.get_ref() == null and released_watchdog.get_ref() == null, "FX o watchdog sobrevive a " + cleanup)
	world.queue_free()
	# Bounded damage nodes, de-duplicación por recibo, limpieza al cambiar de mapa.
	var visual := CombatVisuals.new()
	add_child(visual)
	visual.reset(2)
	var event = received[1][1]
	for i in range(100):
		event.event_id = str(i)
		visual.display(event, null)
	_check(visual.get_child_count() <= CombatVisuals.MAX_NODES, "Demasiados nodos de daño")
	var count := visual.get_child_count()
	visual.display(event, null)
	_check(visual.get_child_count() == count, "Evento visual duplicado")
	visual.remove_actor(event.actor)
	await get_tree().process_frame
	_check(visual.get_child_count() == 0, "Textos de un actor retirado permanecen activos")
	for id in [1, 7, 15]:
		var projectile = received[2][1]
		projectile.asset = id
		projectile.kind = 1
		var sprite := visual._projectile_sprite(projectile)
		_check(sprite is AnimatedSprite2D, "Proyectil mágico sin su FX propio")
		if sprite: sprite.free()
	var arrow_event = received[2][1]
	arrow_event.asset = 752
	arrow_event.kind = 2
	var arrow := visual._projectile_sprite(arrow_event)
	_check(arrow is Sprite2D, "Munición sin su gráfico propio")
	if arrow: arrow.free()
	visual.reset(3)
	await get_tree().process_frame
	_check(visual.get_child_count() == 0, "Efectos de otro mapa permanecen activos")
	visual.queue_free()
	# Una voz no superpuesta, música reemplazable y limpieza completa de audio.
	AudioManager.StopAll()
	AudioManager.PlayAudio(25, true)
	AudioManager.PlayAudio(25, true)
	_check(AudioManager.get_child_count() == 1, "El sonido protegido se superpone")
	AudioManager.PlayAudio(25, false)
	_check(AudioManager.get_child_count() == 2, "Se perdió la superposición solicitada")
	AudioManager.PlayMusic(1)
	var first = AudioManager._music
	AudioManager.PlayMusic(1)
	_check(AudioManager._music == first, "La misma pista creó otro reproductor")
	AudioManager.PlayMusic(2)
	await get_tree().process_frame
	_check(AudioManager._track == 2 and AudioManager._music.stream.loop, "La música no cambió o perdió loop")
	AudioManager.StopAll()
	var deadline := Time.get_ticks_msec() + 3000
	while not AudioManager.IsDrained() and Time.get_ticks_msec() < deadline:
		await get_tree().create_timer(0.02).timeout
	_check(AudioManager.IsDrained(), "Audio retenido después de desconectar")
	if not _failed: print("PHASE_SMOKE: PASS")
	get_tree().quit(1 if _failed else 0)
