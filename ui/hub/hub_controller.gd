extends CanvasLayer
class_name HubController

var _target_spell_slot := 0
var _responsive := ResponsiveHUD.new()
var _status_label: Label
var _fps_label: Label
var _previous_dead := false
var _console_meta := false
var _chat_helper: ChatInputHelper


# Función para restaurar el cursor al predeterminado
func _restore_default_cursor() -> void:
	_target_spell_slot = 0
	Input.set_custom_mouse_cursor(null)
	Input.set_default_cursor_shape(Input.CURSOR_ARROW)
	if _gameContext != null:
		_gameContext.usingSkill = 0

func BeginSpellTarget(slot: int) -> void:
	if slot < 1 or slot > Consts.MaxUserHechizos or _gameContext.player_stats.hp <= 0:
		return
	if not ClientInterface.capabilities.has_feature(ClientCapabilities.TARGETED_CAST):
		ShowConsoleMessage("El servidor no admite selección de objetivos de magia.")
		return
	_restore_default_cursor()
	_target_spell_slot = slot
	_gameContext.usingSkill = Enums.Skill.Magia
	get_viewport().gui_release_focus()
	Input.set_default_cursor_shape(Input.CURSOR_CROSS)
	ShowConsoleMessage("Elegí un objetivo. Escape o clic derecho para cancelar.")

func TargetTile(viewport_position: Vector2) -> Vector2i:
	var container := $MainViewportContainer as SubViewportContainer
	if not Rect2(Vector2.ZERO, container.size).has_point(viewport_position):
		return Vector2i.ZERO
	var viewport := $MainViewportContainer/Viewport as SubViewport
	var local := viewport_position * Vector2(viewport.size) / container.size
	var point := _CameraTransformVector(local)
	var tile := Vector2i((point / 32.0).floor()) + Vector2i.ONE
	return tile if tile.x >= 1 and tile.x <= 100 and tile.y >= 1 and tile.y <= 100 else Vector2i.ZERO


const MerchantPanelScene = preload("uid://b5q8b0u4jmm2b")
const BankPanelScene = preload("uid://c4skiho4j6vjn") 
const OptionsWindowScene = preload("res://ui/hub/options_window.tscn")
const SkillsWindowScene = preload("res://ui/hub/skills_window.tscn")
const PasswordChangeWindowScene = preload("res://ui/hub/password_change_window.tscn")
const GuildFoundationWindowScene = preload("res://ui/hub/guild_foundation_window.tscn")
const StatsWindowScene = preload("res://ui/hub/stats_window.tscn")

@export var _inventoryContainer:InventoryContainer 
@export var _consoleRichTextLabel:RichTextLabel
@export var _consoleInputLineEdit:LineEdit
@export var _camera:Camera2D
@export_range(20, 1000, 10) var _console_max_lines:int = 200
@export var _console_blocked:bool = false

@onready var minimap: Minimap = $Minimap
@onready var spell_list_panel: SpellListPanel = $"Inventory-Spell/SpellListPanel" 
@onready var equipment_panel: EquipmentPanel = $"Inventory-Spell/EquipmentPanel"

@onready var experience_stat_bar: StatBar = $StatBars/ExperienceStatBar
@onready var stamina_stat_bar: StatBar = $StatBars/StaminaStatBar
@onready var health_stat_bar: StatBar = $StatBars/HealthStatBar
@onready var mana_stat_bar: StatBar = $StatBars/ManaStatBar 
@onready var thirst_stat_bar: StatBar = $StatBars/ThirstStatBar
@onready var hunger_stat_bar: StatBar = $StatBars/HungerStatBar 

@onready var _btnStadistics = get_node("Buttons-Misc/btnStadistics")
@onready var _btnOptions = get_node("Buttons-Misc/btnOptions")
@onready var _btnSkills = get_node("Buttons-Misc/btnSkills")
# Botón de cambio de contraseña - puede no existir en todas las escenas
var _btnPasswordChange

var _gameContext:GameContext
var _currentPanel:Node
var _options_window 
var _skills_window
var _crafting_window: CraftingWindow

func InvalidateCrafting() -> void:
	if _crafting_window != null: _crafting_window.invalidate_context()

var _password_change_window
var _guild_foundation_window
var _clan_details_window: ClanDetailsWindow
var _saved_screenshots := {}
var _trade_sequences := {}
var _stats_window
var _world_windows: Dictionary = {}
var _world_buttons: Array[Button] = []

var _user_weapon_slot:int = -1
var _user_shield_slot:int = -1
var _user_helmet_slot:int = -1
var _user_armor_slot:int = -1

func _ready() -> void:
	minimap.tooltip_text = "Clic derecho: mapa mundial"
	minimap.gui_input.connect(func(event):
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_RIGHT:
			OpenWorldMap()
			minimap.accept_event())
	_chat_helper = ChatInputHelper.new()
	_chat_helper.install(_consoleInputLineEdit)
	_style_equipment_tabs()
	$"Inventory-Spell/ShowEquipment".tooltip_text = "Equipo por pieza. Arrastrá una pieza sobre esta pestaña para abrir las ranuras."
	$"Inventory-Spell/ShowEquipment".mouse_entered.connect(func():
		if get_viewport().gui_is_dragging(): ShowInventoryView("equipment"))
	_install_world_buttons()
	_responsive.install(self)
	get_window().min_size = Vector2i(800, 600)
	_status_label = Label.new()
	_status_label.position = Vector2(14, 137)
	_status_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_status_label.add_theme_color_override("font_shadow_color", Color.BLACK)
	_status_label.add_theme_constant_override("shadow_offset_x", 1)
	_status_label.add_theme_constant_override("shadow_offset_y", 1)
	add_child(_status_label)
	_fps_label = Label.new()
	_fps_label.position = Vector2(14, 153)
	_fps_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_fps_label)
	_consoleRichTextLabel.meta_hover_started.connect(func(_meta): _console_meta = true)
	_consoleRichTextLabel.meta_hover_ended.connect(func(_meta): _console_meta = false)
	Global.preferences_changed.connect(_apply_preferences)
	_apply_preferences()

	for button in [_btnOptions, _btnSkills, _btnStadistics]:
		button.pressed.connect(AudioManager.PlayClick)
	_btnOptions.pressed.connect(Callable(self, "_on_btn_options_pressed"))
	_btnSkills.pressed.connect(Callable(self, "_on_btn_skills_pressed"))
	_btnStadistics.pressed.connect(Callable(self, "_on_btn_stadistics_pressed"))
	
	# Intentar obtener el botón de cambio de contraseña si existe
	_btnPasswordChange = get_node_or_null("Buttons-Misc/btnPasswordChange")
	if _btnPasswordChange:
		_btnPasswordChange.pressed.connect(Callable(self, "_on_btn_password_change_pressed"))
		_btnPasswordChange.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	
	_btnOptions.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_btnSkills.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_btnStadistics.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND

func Init(gameContext:GameContext) -> void:
	_gameContext = gameContext
	spell_list_panel.target_requested.connect(BeginSpellTarget)
	ClientInterface.disconnected.connect(_restore_default_cursor)
	_inventoryContainer.allow_reorder = true
	_inventoryContainer.hide_equipped = true
	_inventoryContainer.SetInventory(_gameContext.playerInventory)
	equipment_panel.setup(_gameContext.playerInventory)
	equipment_panel.equip_requested.connect(_RequestEquipment)
	equipment_panel.use_requested.connect(_RequestEquipmentUse)
	_inventoryContainer.slotActivated.connect(func(_v):
		_use_object(true))

func ShowInventoryView(view_name: String) -> void:
	if view_name != "equipment": equipment_panel.close_choices()
	$"Inventory-Spell/InventoryPanel".visible = view_name == "inventory"
	spell_list_panel.visible = view_name == "spells"
	equipment_panel.visible = view_name == "equipment"
	for entry in [["ShowInventory", "inventory"], ["ShowEquipment", "equipment"], ["ShowSpells", "spells"]]:
		get_node("Inventory-Spell/" + entry[0]).set_pressed_no_signal(view_name == entry[1])

func _style_equipment_tabs() -> void:
	var normal := StyleBoxFlat.new()
	normal.bg_color = Color("17110b")
	normal.set_content_margin_all(2)
	normal.set_border_width_all(1)
	normal.border_color = Color("4c3522")
	var selected := normal.duplicate() as StyleBoxFlat
	selected.bg_color = Color("3d2915")
	selected.border_color = Color("a07939")
	var hover := normal.duplicate() as StyleBoxFlat
	hover.bg_color = Color("2b2015")
	for button_name in ["ShowEquipment", "ShowInventory", "ShowSpells"]:
		var button := get_node("Inventory-Spell/" + button_name) as Button
		button.pressed.connect(AudioManager.PlayClick)
		button.add_theme_stylebox_override("normal", normal)
		button.add_theme_stylebox_override("pressed", selected)
		button.add_theme_stylebox_override("hover_pressed", selected)
		button.add_theme_stylebox_override("hover", hover)
		button.add_theme_color_override("font_color", Color("e7bc72"))
		button.add_theme_color_override("font_pressed_color", Color("ffe1a0"))

func _RequestEquipment(index: int) -> void:
	if _gameContext == null or _gameContext.trading or _gameContext.pause: return
	var stack := _gameContext.playerInventory.GetSlot(index)
	if stack == null or stack.item == null: return
	if not stack.equipped and not _gameContext.player_stats.is_alive(): return
	GameProtocol.WriteEquipItem(index + 1)

func _RequestEquipmentUse(index: int) -> void:
	var stack := _gameContext.playerInventory.GetSlot(index)
	if stack != null and stack.quantity > 0 and stack.equipped: _use_object(false, index)

func ShowConsoleMessage(message:String, fontData:FontData = FontData.new(Color.WHITE)) -> void:
	for part in message.split("\n"):
		_consoleRichTextLabel.push_color(fontData.color)
		if fontData.bold:
			_consoleRichTextLabel.push_bold()
		if fontData.italic:
			_consoleRichTextLabel.push_italics()
		_consoleRichTextLabel.add_text(part + "\n")
		if fontData.italic:
			_consoleRichTextLabel.pop()
		if fontData.bold:
			_consoleRichTextLabel.pop()
		_consoleRichTextLabel.pop()
	_TrimConsole()

func _TrimConsole() -> void:
	while _consoleRichTextLabel.get_paragraph_count() > _console_max_lines:
		_consoleRichTextLabel.remove_paragraph(0)
	if not _console_blocked and _consoleRichTextLabel.get_line_count() > 0:
		_consoleRichTextLabel.scroll_to_line(_consoleRichTextLabel.get_line_count() - 1)

func OpenMerchant() -> void:
	if is_instance_valid(_currentPanel):
		return
	# COMMERCE_INIT sólo trae después los puestos ocupados del nuevo mercader.
	_gameContext.merchantInventory = Inventory.new(Consts.MaxNpcInventorySlots)
	var panel := MerchantPanelScene.instantiate() as MerchantPanel
	_currentPanel = panel
	add_child(panel)
	panel.SetMerchantInventory(_gameContext.merchantInventory)
	panel.SetPlayerInventory(_gameContext.playerInventory)
	panel.finished.connect(CloseMerchant)
	_RegisterModal(panel)
	_gameContext.trading = true
	panel.popup_centered()

func CloseMerchant() -> void:
	_CloseCurrentPanel()

func OpenBank() -> void:
	if is_instance_valid(_currentPanel):
		return
	var panel := BankPanelScene.instantiate() as BankPanel
	_currentPanel = panel
	add_child(panel)
	panel.SetBankInventory(_gameContext.bankInventory)
	panel.SetPlayerInventory(_gameContext.playerInventory)
	panel.finished.connect(CloseBank)
	_gameContext.trading = true

func CloseBank() -> void:
	_CloseCurrentPanel()

func _CloseCurrentPanel() -> void:
	if is_instance_valid(_currentPanel):
		_currentPanel.queue_free()
	_currentPanel = null
	_gameContext.trading = false
	get_viewport().gui_release_focus()
	get_window().grab_focus()

func SetBankGold(gold:int) -> void:
	if _currentPanel && _currentPanel is BankPanel:
		_currentPanel.SetBankGold(gold)
		 
func update_agility_label(value:int) -> void:
	%LblAgility.text = str(value)
	if is_instance_valid(_stats_window):
		_stats_window.set_attribute("Agilidad", value)
	
	
func update_strength_label(value:int) -> void:
	%LblStrength.text = str(value)
	if is_instance_valid(_stats_window):
		_stats_window.set_attribute("Fuerza", value)
		

func update_gold_label(value:int) -> void:
	%LblGold.text = str(value)
	

func update_level_label(value:int) -> void:
	%LblLevel.text = str(value)
		

func update_name_label(value:String) -> void:
	%LblName.text = str(value)
	
	
func update_equipment_label(slot:int, item_stack:ItemStack) -> void:
	if item_stack.equipped:
		match item_stack.item.type:
			Enums.eOBJType.eOBJType_otWeapon:
				%LblWeapon.text = "%d/%d" % [int(item_stack.instance_state.get("effective", {}).get("MinHit", item_stack.item.minHit)), int(item_stack.instance_state.get("effective", {}).get("MaxHit", item_stack.item.maxHit))]
				_user_weapon_slot = slot
			
			Enums.eOBJType.eOBJType_otESCUDO:
				%LblShield.text = "%d/%d" % [int(item_stack.instance_state.get("effective", {}).get("MinDef", item_stack.item.minDef)), int(item_stack.instance_state.get("effective", {}).get("MaxDef", item_stack.item.maxDef))]
				_user_shield_slot = slot
			
			Enums.eOBJType.eOBJType_otArmadura:
				%LblArmor.text = "%d/%d" % [int(item_stack.instance_state.get("effective", {}).get("MinDef", item_stack.item.minDef)), int(item_stack.instance_state.get("effective", {}).get("MaxDef", item_stack.item.maxDef))]
				_user_armor_slot = slot
			
			Enums.eOBJType.eOBJType_otCASCO:
				%LblHelmet.text = "%d/%d" % [int(item_stack.instance_state.get("effective", {}).get("MinDef", item_stack.item.minDef)), int(item_stack.instance_state.get("effective", {}).get("MaxDef", item_stack.item.maxDef))]
				_user_helmet_slot = slot 
	else:
		match slot:
			_user_weapon_slot:
				%LblWeapon.text = "0/0"
				_user_weapon_slot = -1
			
			_user_shield_slot:
				%LblShield.text = "0/0"
				_user_shield_slot = -1
			
			_user_armor_slot:
				%LblArmor.text = "0/0"
				_user_armor_slot = -1
			
			_user_helmet_slot:
				%LblHelmet.text = "0/0"
				_user_helmet_slot = -1
	
func _CameraTransformVector(vec:Vector2) -> Vector2:
	return _camera.get_canvas_transform().affine_inverse() * vec

func _HandleMouseInput(event:InputEventMouseButton) -> void:
	if IsWorldInputBlocked():
		return
	if _target_spell_slot != 0:
		if event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			var tile := TargetTile(event.position)
			if tile == Vector2i.ZERO: return
			if not _gameContext.tick_intervals.request_cast_spell():
				ShowConsoleMessage("No puedes lanzar hechizos tan rápido.")
				return
			if GameProtocol.WriteCastTarget(_target_spell_slot, tile):
				_restore_default_cursor()
		return
	var mouse_tile_position = Vector2i((_CameraTransformVector(event.position) / 32.0).ceil()) 
	
	if _gameContext.trading:
		return
	  
	if event.pressed && event.button_index == MOUSE_BUTTON_LEFT:
		if event.double_click:
			GameProtocol.WriteDoubleClick(mouse_tile_position.x, mouse_tile_position.y)
			return
		
		if _gameContext.usingSkill == 0:
			GameProtocol.WriteLeftClick(mouse_tile_position.x, mouse_tile_position.y)
		else:
			if _gameContext.usingSkill == Enums.Skill.Proyectiles:
				if !_gameContext.tick_intervals.request_attack_with_bow():
					_restore_default_cursor()
					ShowConsoleMessage("No puedes lanzar proyectiles tan rápido.", \
					GameAssets.FontDataList[Enums.FontTypeNames.FontType_Talk])
					return
			
			if _gameContext.usingSkill == Enums.Skill.Magia:
				if !_gameContext.tick_intervals.request_cast_spell():
					_restore_default_cursor()
					ShowConsoleMessage("No puedes lanzar hechizos tan rápido.", \
					GameAssets.FontDataList[Enums.FontTypeNames.FontType_Talk])
					return
			
			if _gameContext.usingSkill in [Enums.Skill.Mineria, Enums.Skill.Robar, Enums.Skill.Pesca, Enums.Skill.Talar, Enums.Skill.FundirMetal]:
				if !_gameContext.tick_intervals.request_work():
					_restore_default_cursor()
					return
		
			GameProtocol.WriteWorkLeftClick(mouse_tile_position.x, mouse_tile_position.y, _gameContext.usingSkill)
			# Restaurar el cursor al predeterminado después de hacer click
			_restore_default_cursor()
			print("Cursor restaurado después de hacer click en objetivo")
	
				  
func _handle_game_event(event: InputEvent) -> void:
	if IsWorldInputBlocked() or event.is_echo():
		return
	if event.is_action_pressed("EquipObject"):
		_equip_object()
	if event.is_action_pressed("UseObject"):
		_use_object()
	if event.is_action_pressed("Pickup"):
		_pickup_object()
	if event.is_action_pressed("Attack"):
		_attack()
	if event.is_action_pressed("Hide"):
		_hide()
	if event.is_action_pressed("Meditate"):
		_meditate()
	if event.is_action_pressed("DropObject"):
		_drop_object()
	if event.is_action_pressed("Talk"):
		_talk()
	if event.is_action_pressed("TakeScreenShot"):
		_take_screenshot()
	if event.is_action_pressed("TamAnimal"):
		_tam_animal()
	if event.is_action_pressed("Steal"):
		_steal()
	if event.is_action_pressed("RequestRefresh"):
		_request_position_update()
	if event is InputEventKey and event.is_action_released("ExitGame"):
		_exit_game()
	if event.is_action_pressed("ToggleSafeMode"):
		GameProtocol.WriteSafeToggle()
	if event.is_action_pressed("ToggleResuscitationSafe"):
		GameProtocol.WriteResuscitationToggle()
	
func _unhandled_key_input(event: InputEvent) -> void:
	if InputBindings.capturing: return
	if event is InputEventKey:
		_handle_game_event(event)

# Los ejes envían muestras continuas. Disparar una vez al cruzar el umbral
# y exigir volver a la zona neutra antes de admitir otra acción del eje.
const AXIS_PRESS := 0.5
const AXIS_RELEASE := 0.25
var _held_controls: Dictionary[Vector2i, bool] = {}
var _application_focused := true

func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		_application_focused = false
		# Cancelar salidas pendientes. Para rearmar un botón sostenido hay que soltarlo.
		for control in _held_controls: _held_controls[control] = false
	elif what == NOTIFICATION_APPLICATION_FOCUS_IN:
		_application_focused = true

func _unhandled_input(event: InputEvent) -> void:
	var control: Vector2i
	var pressed: bool
	if event is InputEventJoypadButton:
		control = Vector2i(event.device, event.button_index)
		pressed = event.pressed
	elif event is InputEventJoypadMotion:
		control = Vector2i(event.device, -1 - event.axis)
		var magnitude := absf(event.axis_value)
		if magnitude > AXIS_RELEASE and magnitude < AXIS_PRESS: return
		pressed = magnitude >= AXIS_PRESS
	else:
		return
	if not pressed:
		var exit_armed := _held_controls.get(control, false) as bool
		_held_controls.erase(control)
		if exit_armed and _application_focused and not IsWorldInputBlocked(): _exit_game()
		return
	if _held_controls.has(control): return
	_held_controls[control] = false
	if not _application_focused or IsWorldInputBlocked(): return
	_held_controls[control] = event.is_action_pressed("ExitGame", false, true)
	_handle_game_event(event)
	
	
func _OnConsoleInputTextSubmitted(newText: String) -> void:
	if not _VisibleModals().is_empty() or _gameContext.trading:
		return
	if newText.is_empty():
		_consoleInputLineEdit.text = ""
		_consoleInputLineEdit.visible = false
		_consoleInputLineEdit.release_focus()
		return
	
	if _chat_helper != null: _chat_helper.record(newText)
	if newText.begins_with("\\"):
		var msg = newText.substr(1).strip_edges()
		var space_idx = msg.find(" ")
		if space_idx > 0:
			var receiver = msg.substr(0, space_idx)
			var body = msg.substr(space_idx + 1).strip_edges()
			if !body.is_empty():
				GameProtocol.WriteWhisper(receiver, body)
			else:
				ShowConsoleMessage("Escribe un mensaje para susurrar. Ej. \\nombre mensaje", GameAssets.FontDataList[Enums.FontTypeNames.FontType_Info])
				return
	elif newText.begins_with("-"):
		var yell_text = newText.substr(1).strip_edges()
		if !yell_text.is_empty():
			GameProtocol.WriteYell(yell_text)
		else:
			ShowConsoleMessage("Formato de susurro inválido. Usa: \\nombre mensaje", GameAssets.FontDataList[Enums.FontTypeNames.FontType_Info])
			return
	else:
		# Procesar comandos de consola o mensaje de chat normal
		if !ConsoleCommandProcessor.process(newText, self, _gameContext):
			GameProtocol.WriteTalk(newText)
	
	# Limpiar y ocultar la consola después de enviar el mensaje
	_consoleInputLineEdit.text = ""
	_consoleInputLineEdit.visible = false
	_consoleInputLineEdit.release_focus()

func _equip_object() -> void:
	if !_gameContext.player_stats.is_alive():
		ShowConsoleMessage("¡¡Estás muerto!!", GameAssets.FontDataList[Enums.FontTypeNames.FontType_Info])
		return  
	
	var slot = _inventoryContainer.GetSelectedSlot()
	if slot == -1 || _gameContext.trading: return

	GameProtocol.WriteEquipItem(slot + 1)

func _use_object(double_click = false, equipment_slot: int = -1) -> void:
	if double_click:
		if !_gameContext.tick_intervals.request_use_item_with_double_click():
			return
	else:
		if !_gameContext.tick_intervals.request_use_item_with_u():
			return
	 
	var slot = equipment_slot if equipment_slot >= 0 else _inventoryContainer.GetSelectedSlot()
	if slot == -1 and not double_click: slot = equipment_panel.slots.get("weapon", -1)
	if slot == -1 || _gameContext.trading || _gameContext.pause: return
	
	GameProtocol.WriteUseItem(slot + 1)
	
	
func _pickup_object() -> void:
	if !_gameContext.player_stats.is_alive():
		ShowConsoleMessage("¡¡Estás muerto!!", GameAssets.FontDataList[Enums.FontTypeNames.FontType_Info])
		return  
	GameProtocol.WritePickup()


func _drop_object() -> void:
	if _gameContext.trading:
		return
	
	if !_gameContext.player_stats.is_alive():
		ShowConsoleMessage("¡¡Estás muerto!!", GameAssets.FontDataList[Enums.FontTypeNames.FontType_Info])
		return
	
	if _inventoryContainer.GetSelectedSlot() == -1:
		return
		
	_show_drop_panel(_inventoryContainer.GetSelectedSlot() + 1)

func _attack() -> void:
	if _gameContext.userMeditar || _gameContext.userDescansar:
		return
	
	if _gameContext.tick_intervals.request_attack():
		GameProtocol.WriteAttack()


func _request_position_update() -> void:
	if _gameContext.tick_intervals.request_pos_update():
		GameProtocol.WriteRequestPositionUpdate()


func _exit_game() -> void:
	GameProtocol.WriteQuit()

func _tam_animal() -> void:
	if !_gameContext.player_stats.is_alive():
		ShowConsoleMessage("¡¡Estás muerto!!", GameAssets.FontDataList[Enums.FontTypeNames.FontType_Info])
		return 
	GameProtocol.WriteWork(Enums.Skill.Domar)
	
	
func _steal() -> void:
	if !_gameContext.player_stats.is_alive():
		ShowConsoleMessage("¡¡Estás muerto!!", GameAssets.FontDataList[Enums.FontTypeNames.FontType_Info])
		return 
	GameProtocol.WriteWork(Enums.Skill.Robar)

func _talk() -> void:
	if _consoleInputLineEdit.visible:
		return
	if _gameContext.trading:
		return
	
	_consoleInputLineEdit.show()
	_consoleInputLineEdit.grab_focus()
	

func _take_screenshot() -> void: 
	await RenderingServer.frame_post_draw
	
	var viewport = get_viewport()
	var image = viewport.get_texture().get_image()
	
	var now = Time.get_datetime_dict_from_system()
	var date_time = "%04d_%02d_%02d %02d_%02d_%02d" % [now.year, now.month, now.day, now.hour, now.minute, now.second]
	
	var path = "user://screenshots/%s.png" % date_time
	var absolute_path = ProjectSettings.globalize_path("user://screenshots/%s.png" % date_time) 
	
	if image.save_png(path) == OK:
		_ShowSavedScreenshot(absolute_path)

func _ScreenshotFileExists(path: String) -> bool:
	var directory := ProjectSettings.globalize_path("user://screenshots/")
	return path == path.simplify_path() and path.get_base_dir() == directory.trim_suffix("/") and path.get_extension().to_lower() == "png" and FileAccess.file_exists(path)

func _ShowSavedScreenshot(path: String) -> String:
	if not _ScreenshotFileExists(path):
		return ""
	var token := "pyao-screenshot:" + Crypto.new().generate_random_bytes(16).hex_encode()
	_saved_screenshots[token] = path
	if _saved_screenshots.size() > 32:
		_saved_screenshots.erase(_saved_screenshots.keys()[0])
	_consoleRichTextLabel.push_color(Color.WHITE)
	_consoleRichTextLabel.push_meta(token)
	_consoleRichTextLabel.add_text("¡Captura guardada!")
	_consoleRichTextLabel.pop()
	_consoleRichTextLabel.pop()
	_consoleRichTextLabel.add_text("\n")
	_TrimConsole()
	return token

func _ResolveScreenshot(meta: Variant) -> String:
	if not meta is String or not _saved_screenshots.has(meta):
		return ""
	var path: String = _saved_screenshots[meta]
	return path if _ScreenshotFileExists(path) else ""

func _hide() -> void:
	if !_gameContext.player_stats.is_alive():
		ShowConsoleMessage("¡¡Estás muerto!!", GameAssets.FontDataList[Enums.FontTypeNames.FontType_Info])
		return 
		
	GameProtocol.WriteWork(Enums.Skill.Ocultarse)

func _meditate() -> void:
	var stats = _gameContext.player_stats 
	
	if stats.mana == stats.max_mana:
		return
	
	if !stats.is_alive():
		ShowConsoleMessage("¡¡Estás muerto!!", GameAssets.FontDataList[Enums.FontTypeNames.FontType_Info])
		return
		
	GameProtocol.WriteMeditate()

func _on_main_viewport_container_gui_input(event: InputEvent) -> void:
	if IsWorldInputBlocked():
		return
	if event is InputEventMouseButton:
		_HandleMouseInput(event)
		if event.button_index == MOUSE_BUTTON_LEFT and event.pressed and Input.is_key_pressed(KEY_SHIFT):
			GameProtocol.WriteWarpMeToTarget()
			get_viewport().set_input_as_handled()
			


func _on_btn_quit_pressed() -> void:
	DesktopTray.Close()
 

func _on_btn_minimize_pressed() -> void:
	DesktopTray.Minimize()


func _on_btn_drop_gold_pressed() -> void:
	_show_drop_panel(Consts.Flagoro)
	

func _show_drop_panel(slot:int) -> void:
	var drop_panel = load("uid://c107vd41m3j3s").instantiate() 
	get_parent().add_child(drop_panel)
	
	drop_panel.slot = slot
	_RegisterModal(drop_panel)
	drop_panel.popup_centered()


func _on_console_meta_clicked(meta: Variant) -> void:
	var path := _ResolveScreenshot(meta)
	if not path.is_empty():
		OS.shell_open(path)


func _on_minimap_click(mouse_position: Vector2) -> void:
	if _gameContext.player_map > 0 and mouse_position.x >= 1 and mouse_position.x <= 100 and mouse_position.y >= 1 and mouse_position.y <= 100:
		ShowConsoleMessage("Mapa %d · coordenadas %d, %d" % [_gameContext.player_map, int(mouse_position.x), int(mouse_position.y)])

func _on_btn_options_pressed() -> void:
	if _options_window == null:
		_options_window = OptionsWindowScene.instantiate()
		add_child(_options_window)
		_RegisterModal(_options_window)
	_options_window.popup_centered()

func _on_btn_skills_pressed() -> void:
	if _skills_window == null:
		_skills_window = SkillsWindowScene.instantiate()
		_skills_window.action_requested.connect(UseSkill)
		_skills_window.dismissed.connect(_cancel_skills_popup)
		add_child(_skills_window)
		_RegisterModal(_skills_window)
	# Establecer el flag para indicar que estamos esperando las habilidades
	_waiting_for_skills_popup = true
	# Solicitar las habilidades al servidor
	GameProtocol.WriteRequestSkills()

func _cancel_skills_popup() -> void:
	# Cerrar expresa una decisión incluso si el snapshot todavía está en vuelo.
	_waiting_for_skills_popup = false

func _on_btn_stadistics_pressed() -> void:
	# Enviar solicitudes para poblar la ventana de estadísticas
	GameProtocol.WriteRequestAtributes()
	GameProtocol.WriteRequestSkills()
	if ClientInterface.capabilities.can_send(Enums.ClientPacketID.RequestMiniStats): GameProtocol.WriteRequestMiniStats()
	if ClientInterface.capabilities.can_send(Enums.ClientPacketID.RequestFame): GameProtocol.WriteRequestFame()
	# Mostrar/crear la ventana
	if _stats_window == null:
		_stats_window = StatsWindowScene.instantiate()
		add_child(_stats_window)
		_RegisterModal(_stats_window)
	_stats_window.popup_centered()

func _on_btn_password_change_pressed() -> void:
	if _password_change_window == null:
		_password_change_window = PasswordChangeWindowScene.instantiate()
		add_child(_password_change_window)
		_RegisterModal(_password_change_window)
	_password_change_window.show_window(self)

var _waiting_for_skills_popup := false

func _show_skills_window(skills:Array) -> void:
	if !_waiting_for_skills_popup:
		return
	_waiting_for_skills_popup = false
	if _skills_window == null:
		_skills_window = SkillsWindowScene.instantiate()
		_skills_window.action_requested.connect(UseSkill)
		_skills_window.dismissed.connect(_cancel_skills_popup)
		add_child(_skills_window)
		_RegisterModal(_skills_window)
	_skills_window.set_skills(skills)
	_skills_window.popup_centered()

func update_stats_attributes(attrs:Array) -> void:
	if _stats_window == null:
		_stats_window = StatsWindowScene.instantiate()
		add_child(_stats_window)
		_RegisterModal(_stats_window)
	_stats_window.set_attributes(attrs)

func update_stats_skills(skills:Array) -> void:
	if _stats_window != null:
		_stats_window.set_skills(skills)

func update_stats_ministats(mini_stats:Dictionary) -> void:
	if _stats_window != null:
		_stats_window.set_ministats(mini_stats)

func update_stats_fame(fame:Dictionary) -> void:
	if _stats_window != null:
		_stats_window.set_fame(fame)

func show_password_change_window() -> void:
	if _password_change_window == null:
		_password_change_window = PasswordChangeWindowScene.instantiate()
		add_child(_password_change_window)
		_RegisterModal(_password_change_window)
	_password_change_window.show_window(self)

# Muestra la ventana de fundación de clan
func show_guild_foundation_window() -> void:
	if ClientInterface.capabilities.has_feature(ClientCapabilities.WORLD_STATE):
		OpenWorldTopic("clan")
		return
	if _guild_foundation_window == null:
		_guild_foundation_window = GuildFoundationWindowScene.instantiate()
		_guild_foundation_window.form_submitted.connect(_on_guild_foundation_submitted)
		add_child(_guild_foundation_window)
		_RegisterModal(_guild_foundation_window)
	_guild_foundation_window.show_window()

# Maneja el envío del formulario de fundación de clan
func _on_guild_foundation_submitted(clan_name: String, clan_abbreviation: String, url: String, description: String) -> void:
	# Validar que el nombre del clan no esté vacío
	if clan_name.strip_edges().is_empty():
		ShowConsoleMessage("¡El nombre del clan no puede estar vacío!", GameAssets.FontDataList[Enums.FontTypeNames.FontType_Info])
		return
		
	# Validar la abreviatura (3-5 letras mayúsculas)
	if clan_abbreviation.length() < 3 or clan_abbreviation.length() > 5:
		ShowConsoleMessage("La abreviatura debe tener entre 3 y 5 letras mayúsculas.", GameAssets.FontDataList[Enums.FontTypeNames.FontType_Info])
		return
		
	if not clan_abbreviation.is_valid_identifier():
		ShowConsoleMessage("La abreviatura solo puede contener letras mayúsculas.", GameAssets.FontDataList[Enums.FontTypeNames.FontType_Info])
		return
	
	
	GameProtocol.WriteTalk("/CREARCLAN " + clan_name.strip_edges() + " " + description.strip_edges())
	ShowConsoleMessage("Solicitud enviada; esperando la respuesta del servidor.")

func _VisibleModals() -> Array[Window]:
	var result: Array[Window] = []
	for node in get_parent().find_children("*", "Window", true, false):
		if node.visible and not node.is_queued_for_deletion():
			result.append(node)
	return result

func _RegisterModal(window: Window) -> void:
	Utils.ApplyDialogTheme(window)
	var router := ModalInputRouter.new()
	router.route = RouteEscape
	window.add_child(router)

func IsWorldInputBlocked() -> bool:
	if _gameContext == null:
		return true
	var focus := get_viewport().gui_get_focus_owner()
	return InputBindings.capturing or _gameContext.trading or _consoleInputLineEdit.visible or focus != null or equipment_panel.choices.visible or (is_instance_valid(_currentPanel) and _currentPanel.visible) or not _VisibleModals().is_empty()

func RouteEscape() -> void:
	if equipment_panel.choices.visible:
		equipment_panel.close_choices()
		return
	if _chat_helper != null and _chat_helper.dismiss_completion(): return
	if InputBindings.capturing: return
	if _gameContext.usingSkill != 0:
		_restore_default_cursor()
		return
	var modals := _VisibleModals()
	if not modals.is_empty():
		var top := modals.back() as Window
		for modal in modals:
			if modal.has_focus():
				top = modal
		if top.has_method("RequestClose"):
			top.RequestClose()
		else:
			top.close_requested.emit()
		return
	if is_instance_valid(_currentPanel) and _currentPanel.has_method("RequestClose"):
		_currentPanel.RequestClose()
		return
	if _consoleInputLineEdit.visible:
		_consoleInputLineEdit.text = ""
		_consoleInputLineEdit.hide()
		get_viewport().gui_release_focus()
		return
	if get_viewport().gui_get_focus_owner() != null:
		get_viewport().gui_release_focus()
		return
	_on_btn_options_pressed()

func _input(event: InputEvent) -> void:
	if _target_spell_slot != 0 and event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_RIGHT:
		_restore_default_cursor()
		get_viewport().set_input_as_handled()
		return
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_ESCAPE:
		RouteEscape()
		get_viewport().set_input_as_handled()

func _on_console_gui_input(event: InputEvent) -> void:
	if not event is InputEventMouseButton or not event.pressed: return
	_console_blocked = true
	if event.button_index != MOUSE_BUTTON_LEFT or event.double_click or _console_meta or not _consoleRichTextLabel.get_selected_text().is_empty() or IsWorldInputBlocked(): return
	# Sólo el fondo vacío; texto, selección, enlaces y scrollbar conservan su evento.
	var scrollbar := _consoleRichTextLabel.get_v_scroll_bar()
	if event.position.y < _consoleRichTextLabel.get_content_height() or event.position.x >= _consoleRichTextLabel.size.x - scrollbar.size.x: return
	var container := $MainViewportContainer as SubViewportContainer
	var global_point: Vector2 = _consoleRichTextLabel.get_global_transform_with_canvas() * event.position
	var local: Vector2 = container.get_global_transform_with_canvas().affine_inverse() * global_point
	if not Rect2(Vector2.ZERO, container.size).has_point(local): return
	var forwarded := event.duplicate() as InputEventMouseButton
	forwarded.position = local
	_HandleMouseInput(forwarded)
	_consoleRichTextLabel.accept_event()

func _on_console_mouse_exited() -> void:
	_console_blocked = false

func ApplyTradeSnapshot(value: Dictionary) -> void:
	if _trade_sequences.has(value.id):
		var previous: Dictionary = _trade_sequences[value.id]
		if previous.terminal or value.sequence <= previous.sequence:
			return
	_trade_sequences[value.id] = {"sequence": value.sequence, "terminal": value.state in ["completed", "cancelled"]}
	if _trade_sequences.size() > 32:
		_trade_sequences.erase(_trade_sequences.keys()[0])
	if value.state in ["completed", "cancelled"]:
		if _currentPanel is PlayerTradePanel and _currentPanel.snapshot.id == value.id:
			_currentPanel.ApplySnapshot(value)
		ShowConsoleMessage(value.reason)
		return
	if is_instance_valid(_currentPanel) and not _currentPanel is PlayerTradePanel:
		GameProtocol.WriteTradeAction(value.id, int(value.revision), 5)
		return
	if not is_instance_valid(_currentPanel):
		var panel := PlayerTradePanel.new()
		_currentPanel = panel
		panel.inventory = _gameContext.playerInventory
		add_child(panel)
		panel.finished.connect(_CloseCurrentPanel)
		_RegisterModal(panel)
		_gameContext.trading = true
		panel.popup_centered()
	_currentPanel.ApplySnapshot(value)

func OpenClanDetails() -> void:
	if ClientInterface.capabilities.has_feature(ClientCapabilities.WORLD_STATE):
		OpenWorldTopic("clan")
		return
	if not is_instance_valid(_clan_details_window):
		_clan_details_window = ClanDetailsWindow.new()
		add_child(_clan_details_window)
		_RegisterModal(_clan_details_window)
	_clan_details_window.popup_centered()
	_clan_details_window.RequestDetails()

func ApplyClanDetails(values: Dictionary) -> void:
	if is_instance_valid(_clan_details_window):
		_clan_details_window.ApplyDetails(values)

func ApplySkillAllocation(state: SkillAllocationState) -> void:
	Global.skillPoints = state.free_points
	_show_skills_window(state.skills)
	if is_instance_valid(_skills_window):
		_skills_window.ApplyAllocationState(state)
	update_stats_skills(state.skills)

func ApplyPasswordReply(reply: PasswordChangeReply) -> void:
	if is_instance_valid(_password_change_window):
		_password_change_window.ApplyReply(reply)

func UseSkill(skill_id: int) -> void:
	if not ClientInterface.capabilities.has_feature(ClientCapabilities.SKILL_ACTIONS):
		ShowConsoleMessage("Este servidor no admite acciones extendidas de habilidades.")
		return
	if skill_id in [14, 15, 88]:
		if _crafting_window == null:
			_crafting_window = CraftingWindow.new()
			add_child(_crafting_window)
			_RegisterModal(_crafting_window)
		_crafting_window.open_skill({14: "carpinteria", 15: "herreria", 88: "mineria"}[skill_id])
		return
	if skill_id == 5:
		GameProtocol.WriteMeditate()
	elif skill_id == 7:
		GameProtocol.WriteSkillAction("hide", {})
	elif skill_id == 20:
		if _inventoryContainer.GetSelectedSlot() == -1:
			ShowConsoleMessage("Seleccioná una embarcación del inventario y usala para navegar.")
		else:
			_use_object()
	else:
		_restore_default_cursor()
		_gameContext.usingSkill = skill_id
		get_viewport().gui_release_focus()
		Input.set_default_cursor_shape(Input.CURSOR_CROSS)
		ShowConsoleMessage("Elegí un objetivo para %s. Escape o clic derecho para cancelar." % SkillCatalog.names()[skill_id - 1])

func ApplySkillAction(value: Dictionary) -> void:
	if _crafting_window != null:
		_crafting_window.apply_result(value)
	if value.has("message"):
		ShowConsoleMessage(String(value.message))

func _apply_preferences() -> void:
	_consoleRichTextLabel.add_theme_font_size_override("normal_font_size", Global.consoleFontSize)
	if _fps_label != null: _fps_label.visible = Global.showFPS

func _process(_delta: float) -> void:
	_responsive.layout()
	_update_status()

func _update_status() -> void:
	if _gameContext == null or _status_label == null: return
	var states := PackedStringArray()
	var dead := _gameContext.player_stats.hp <= 0
	if dead: states.append("Muerto")
	if _gameContext.userParalizado: states.append("Paralizado")
	if _gameContext.userCiego: states.append("Ciego")
	if _gameContext.userEstupido: states.append("Confundido")
	if _gameContext.userDescansar: states.append("Descansando")
	_status_label.text = " · ".join(states)
	if _previous_dead != dead:
		_restore_default_cursor()
		_previous_dead = dead
	if Global.showFPS: _fps_label.text = "%d FPS · %s" % [Engine.get_frames_per_second(), Global.pingStatus]

func OpenWorldMap() -> void:
	if _gameContext == null: return
	var window := WorldMapWindow.new()
	window.current_map = _gameContext.player_map
	add_child(window)
	_RegisterModal(window)
	window.popup_centered()


func _install_world_buttons() -> void:
	for info in [["Buttons-Misc/btnGroups", "party"], ["Buttons-Misc/btnGuilds", "clan"]]:
		var control := get_node_or_null(info[0]) as BaseButton
		if control != null: control.pressed.connect(OpenWorldTopic.bind(info[1]))
	var row := HBoxContainer.new()
	row.name = "WorldActions"
	row.position = Vector2(565, 110)
	row.size = Vector2(220, 24)
	add_child(row)
	var more := MenuButton.new()
	more.text = "Mundo"
	more.tooltip_text = "Devaluación, mascotas, grupos, clanes, facciones y misiones."
	more.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	more.add_theme_font_size_override("font_size", 12)
	var topics := ["tax", "pets", "lottery", "finder", "diplomacy", "depot", "faction", "quests"]
	for topic in topics: more.get_popup().add_item({"tax": "Devaluación", "pets": "Mascotas", "lottery": "Lotería"}.get(topic, ExpansionWindow.TITLES.get(topic, "Mundo")))
	more.get_popup().id_pressed.connect(func(index: int): OpenWorldTopic(topics[index]))
	row.add_child(more)
	_world_buttons.append(more)
	ClientInterface.capabilities_changed.connect(_update_world_buttons)
	_update_world_buttons()

func _update_world_buttons() -> void:
	for control in _world_buttons:
		control.disabled = not ClientInterface.capabilities.has_feature(int(control.get_meta("capability", ClientCapabilities.WORLD_STATE)))
		if control is MenuButton:
			for index in range(3, control.get_popup().item_count):
				control.get_popup().set_item_disabled(index, not ClientInterface.capabilities.has_feature(ClientCapabilities.EXPANSION))

func OpenWorldTopic(topic: String) -> void:
	if not ClientInterface.capabilities.has_feature(ClientCapabilities.WORLD_STATE):
		ShowConsoleMessage("Esta ventana requiere el servidor actualizado.")
		return
	if topic in ExpansionWindow.TITLES and not ClientInterface.capabilities.has_feature(ClientCapabilities.EXPANSION):
		ShowConsoleMessage("Esta función requiere el servidor actualizado.")
		return
	for modal in _VisibleModals():
		if modal == _world_windows.get(topic): continue
		modal.close_requested.emit()
		if is_instance_valid(modal) and modal.visible:
			ShowConsoleMessage("Esperá la confirmación de la acción pendiente antes de abrir otra ventana.")
			return
	if not _world_windows.has(topic) or not is_instance_valid(_world_windows[topic]):
		var window: WorldStateWindow
		match topic:
			"tax": window = TaxWindow.new()
			"pets": window = PetsWindow.new()
			"lottery": window = LotteryWindow.new()
			"finder", "diplomacy", "depot", "faction", "quests": window = ExpansionWindow.new(topic)
			_: window = SocialWindow.new(topic)
		_world_windows[topic] = window
		add_child(window)
		_RegisterModal(window)
	_world_windows[topic].Open()

func ApplyWorldState(value: Dictionary) -> void:
	if value.kind == "lottery_open": OpenWorldTopic("lottery")
	if value.kind == "lottery":
		var winner: Dictionary = value.data.get("last_winner", {})
		if not winner.is_empty() and get_meta("lottery_announced", "") != winner.round:
			set_meta("lottery_announced", winner.round)
			ShowConsoleMessage("Lotería: %s ganó %d oro. Consultá al Lotero de Ullathorpe para participar." % [winner.name, int(winner.prize)])
	if value.kind == "trade" and is_instance_valid(_currentPanel) and _currentPanel is PlayerTradePanel:
		_currentPanel.ApplyMetadata(value.data)
