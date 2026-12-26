extends Node
# Prueba de migración del motor. No usa cuentas ni un servidor de red.

var _failed := false

func _ready() -> void:
	get_tree().create_timer(20.0).timeout.connect(func():
		push_error("ENGINE_SMOKE: timeout")
		get_tree().quit(1)
	)
	_run.call_deferred()

func _check(condition: bool, message: String) -> void:
	if not condition:
		_failed = true
		push_error(message)

func _check_window_shortcut(guild: GuildFoundationWindow) -> void:
	var key := InputEventKey.new()
	key.physical_keycode = KEY_ENTER
	key.keycode = KEY_ENTER
	key.alt_pressed = true
	key.pressed = true
	_check(key.is_action_pressed("ui_toggle_fullscreen"), "Falta el atajo de ventana de 4.8")
	_check(key.is_action_pressed("Talk"), "El ensayo debe cubrir la coincidencia con el chat")
	var activations := []
	var slot: InventorySlot = load("res://ui/hub/inventory_slot.tscn").instantiate()
	add_child(slot)
	slot.activated.connect(func(): activations.append(true))
	slot.grab_focus()
	_check(slot.has_focus(), "El inventario no recibió foco")
	await get_tree().process_frame
	get_viewport().push_input(key)
	_check(activations.is_empty(), "Pantalla completa llegó al inventario")
	await get_tree().process_frame
	key.alt_pressed = false
	get_viewport().push_input(key)
	_check(activations.size() == 1, "Enter dejó de activar el inventario")
	slot.release_focus()
	slot.free()
	key.alt_pressed = true
	var submissions := []
	guild.next_pressed.connect(func(_clan: String, _url: String): submissions.append(true))
	guild._clan_name_edit.text = "Prueba"
	guild._on_edit_gui_input(key, guild._url_edit)
	_check(submissions.is_empty(), "Pantalla completa confirmó el formulario de clan")
	key.alt_pressed = false
	guild._on_edit_gui_input(key, guild._url_edit)
	_check(submissions.size() == 1, "Enter dejó de confirmar el formulario de clan")
	_check(ProjectSettings.get_setting("input_devices/joypads/ignore_joypad_on_unfocused_application") == true, "Un mando actúa en la ventana sin foco")

func _run() -> void:
	await get_tree().process_frame
	var version := Engine.get_version_info()
	_check(version.major == 4 and version.minor == 8 and version.patch == 0 and version.status == "stable", "Motor diferente de 4.8 stable")
	var assets := get_tree().root.get_node("GameAssets")
	_check(assets.GrhDataList.size() > 1, "No se cargó el índice gráfico propio")
	var login = load("res://screens/login_screen.tscn").instantiate()
	get_tree().root.add_child(login)
	await get_tree().process_frame
	var panel: LoginPanel = login._loginPanel
	panel.get_node("%Username").text = "MotorTest"
	panel.get_node("%Password").text = "LocalTest"
	var submitted := [false]
	panel.submit.connect(func(): submitted[0] = true)
	panel._OnButtonLoginPressed()
	_check(submitted[0], "El formulario de login dejó de emitir submit")
	_check(panel.GetUsername() == "MotorTest", "El login alteró el nombre")
	login.queue_free()
	await get_tree().process_frame
	var creation = load("res://screens/character_creation_screen.tscn").instantiate()
	get_tree().root.add_child(creation)
	await get_tree().process_frame
	_check(creation._classOptionButton.item_count == 12, "Se perdieron clases propias")
	_check(creation._raceOptionButton.item_count == 5, "Se perdieron razas propias")
	_check(creation._homeOptionButton.item_count == 6, "El selector debe conservar las seis ciudades propias")
	var attributes: Array[int] = [18, 18, 18, 18, 18]
	creation._HandleDiceRoll(attributes)
	_check(creation._attributeContainer.get_child(0).text.contains("18"), "No se muestran los atributos")
	creation.queue_free()
	await get_tree().process_frame
	var guild = load("res://ui/hub/guild_foundation_window.tscn").instantiate()
	get_tree().root.add_child(guild)
	_check(guild.get_node("VBox/FormContainer/ClanNameEdit") is LineEdit, "La escena de clan tiene una jerarquía inválida")
	guild.hide()
	await _check_window_shortcut(guild)
	guild.queue_free()
	await get_tree().process_frame
	var world = load("res://engine/map_container.tscn").instantiate()
	get_tree().root.add_child(world)
	await get_tree().process_frame
	world.LoadMap(1)
	_check(world._tiles.size() == 10000, "El mapa 1 no conserva 100x100 tiles")
	_check(world._view != null, "No se creó la vista del mapa")
	_check_map_cache(world)
	world.LoadMap(34)
	_check(world._view != null, "No se pudo cambiar a Nix")
	world.queue_free()
	var inventory: Inventory = Inventory.new(30)
	var container: InventoryContainer = load("res://ui/hub/inventory_container.tscn").instantiate()
	get_tree().root.add_child(container)
	container.SetInventory(inventory)
	var item := Item.new()
	item.index = 1
	item.name = "Prueba de migración"
	item.icon = assets.GetTexture(1)
	inventory.SetSlot(29, ItemStack.new(7, true, item))
	_check(container.get_child_count() == 30, "Se perdió el inventario durante la migración")
	_check(container.GetInventorySlot(29).get_node("%Quantity").text == "7", "No se actualizó la cantidad del slot")
	_check(container.GetInventorySlot(29).get_node("%Equipped").visible, "No se muestra el estado equipado")
	container.queue_free()
	for file in DirAccess.get_files_at("res://shaders"):
		if file.ends_with(".gdshader"):
			var shader = load("res://shaders/" + file)
			_check(shader is Shader, "Shader incompatible: " + file)
			var material := ShaderMaterial.new()
			material.shader = shader
			var sample := ColorRect.new()
			sample.size = Vector2(32, 32)
			sample.material = material
			add_child(sample)
	await get_tree().process_frame
	print("ENGINE_SMOKE: ", "FAIL" if _failed else "PASS", " (login, creación, mapas, inventario y shaders)")
	get_tree().quit(1 if _failed else 0)

func _check_map_cache(world: MapContainer) -> void:
	var cache := world._cache
	var topology: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://protocol/world-topology.json"))
	var pairs := 0
	var crowded := 0
	for id in range(1, 291):
		var expected: Array[int] = []
		for edge in topology.edges:
			if int(edge.from) == id and edge.kind != "teleport" and not expected.has(int(edge.to)):
				expected.append(int(edge.to))
		var ids := cache.neighbours(id)
		_check(ids == expected, "Vecinos incorrectos del mapa %d" % id)
		pairs += ids.size()
		if ids.size() > cache.MAX_VIEWS: crowded += 1
		ids.clear()
		_check(cache.neighbours(id) == expected, "Se mutó el índice compartido")
	_check(pairs == 748 and crowded == 98, "Cambió la cobertura de la topología")
	var actor: Character = GameWorld.CharacterScene.instantiate()
	actor.instanceId = 1
	world.AddCharacter(actor)
	actor.gridPosition = Vector2i(91, 50)
	_check(cache._queue == [2, 5, 8], "Un personaje remoto cambió la precarga")
	actor.SetAsPlayer()
	world.PrioritizePlayer(actor)
	_check(cache._queue[0] == 11, "La salida este debe precargar primero el mapa 11")
	for count in range(1, 4):
		cache._process(0)
		var status := cache.snapshot()
		_check(status.views == count and status.preloads == count, "Se debe cargar una sola vista por cuadro")
		_check(status.views <= 3 and status.estimated_bytes <= 67108864, "Se excedió el presupuesto de la caché")
	actor.gridPosition = Vector2i(10, 50)
	_check(cache._queue == [8] and not cache._views.has(11), "La salida oeste debe reemplazar la este")
	actor.gridPosition = Vector2i(91, 50)
	_check(cache._queue == [11], "Quedó una precarga obsoleta al cambiar de dirección")
	cache._process(0)
	var original := world.GetTile(47, 64)
	world.SetTile(47, 64, original ^ Enums.TileState.Blocked)
	_check(world._view.get_meta("data")[6447] == original, "Se modificó el terreno compartido")
	_check(world.LoadMap(11) and world.LoadMap(1), "No se pudo regresar por el borde este")
	_check(cache.snapshot().hits == 2, "Se perdieron vistas vecinas al cambiar de mapa")
	_check(world.GetTile(47, 64) == original, "Se reutilizó un estado dinámico de una visita anterior")
