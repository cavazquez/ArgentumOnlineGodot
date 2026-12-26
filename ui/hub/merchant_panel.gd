extends Window
class_name MerchantPanel

signal finished

var _merchantInventoryContainer: InventoryContainer
var _playerInventoryContainer: InventoryContainer
var _infoLabel: Label
var _quantitySpinBox: SpinBox
var _actionButton: Button
var _merchantInventory: Inventory
var _playerInventory: Inventory
var _source := ""
var _slot := -1
var _selected_item := 0
var _selected_price := 0
var _closing := false
var _pending := false
var _quick: HBoxContainer
var _quick_stock := -1
var _adjusting := false
var _review_quantity := false
var _missions: Button

func _ready() -> void:
	ClientInterface.world_state.changed.connect(func(kind: String, data: Dictionary, _revision: String):
		if kind == "items" and data.scope in ["merchant", "inventory"]: _Refresh())
	theme = Theme.new()
	theme.default_font_size = Global.dialogFontSize
	Global.dialog_font_size_changed.connect(func(value: int): theme.default_font_size = value)
	exclusive = true
	transient = true
	close_requested.connect(RequestClose)
	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for edge in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + edge, 12)
	add_child(margin)
	var layout := VBoxContainer.new()
	margin.add_child(layout)
	var columns := HBoxContainer.new()
	columns.size_flags_vertical = Control.SIZE_EXPAND_FILL
	layout.add_child(columns)
	_merchantInventoryContainer = _AddInventory(columns, "Mercader")
	_playerInventoryContainer = _AddInventory(columns, "Tu inventario")
	_infoLabel = Label.new()
	_infoLabel.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	layout.add_child(_infoLabel)
	_quantitySpinBox = SpinBox.new()
	_quantitySpinBox.min_value = 1
	_quantitySpinBox.max_value = 10000
	_quantitySpinBox.value_changed.connect(func(_value):
		if _adjusting: return
		_review_quantity = false
		_Refresh())
	layout.add_child(_quantitySpinBox)
	_quick = HBoxContainer.new()
	layout.add_child(_quick)
	_actionButton = Button.new()
	_actionButton.pressed.connect(_Submit)
	layout.add_child(_actionButton)
	_missions = Button.new()
	_missions.text = "Consultar misiones"
	_missions.visible = ClientInterface.capabilities.has_feature(ClientCapabilities.EXPANSION)
	_missions.pressed.connect(func():
		RequestClose()
		var game := ScreenController.currentScreen as GameScreen
		if game != null: game._gameInput.OpenWorldTopic.call_deferred("quests"))
	layout.add_child(_missions)
	var close_button := Button.new()
	close_button.text = "Cerrar"
	close_button.pressed.connect(RequestClose)
	layout.add_child(close_button)
	_merchantInventoryContainer.slotPressed.connect(_Select.bind("buy"))
	_playerInventoryContainer.slotPressed.connect(_Select.bind("sell"))
	_Refresh()

func _AddInventory(parent: Container, label_text: String) -> InventoryContainer:
	var column := VBoxContainer.new()
	column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(column)
	var label := Label.new()
	label.text = label_text
	column.add_child(label)
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	column.add_child(scroll)
	var grid: InventoryContainer = load("res://ui/hub/inventory_container.tscn").instantiate()
	grid.columns = 5
	scroll.add_child(grid)
	return grid

func SetMerchantInventory(inventory: Inventory) -> void:
	inventory.scope = "merchant"
	if _merchantInventory != null and _merchantInventory.slotChanged.is_connected(_InventoryChanged):
		_merchantInventory.slotChanged.disconnect(_InventoryChanged)
	_merchantInventory = inventory
	_merchantInventoryContainer.SetInventory(inventory)
	_StyleSlots(_merchantInventoryContainer)
	inventory.slotChanged.connect(_InventoryChanged)
	_ResetSelection()

func SetPlayerInventory(inventory: Inventory) -> void:
	if _playerInventory != null and _playerInventory.slotChanged.is_connected(_InventoryChanged):
		_playerInventory.slotChanged.disconnect(_InventoryChanged)
	_playerInventory = inventory
	_playerInventoryContainer.SetInventory(inventory)
	_StyleSlots(_playerInventoryContainer)
	inventory.slotChanged.connect(_InventoryChanged)
	_ResetSelection()

func _ResetSelection() -> void:
	_source = ""
	_slot = -1
	_selected_item = 0
	_selected_price = 0
	_pending = false
	_review_quantity = false
	_merchantInventoryContainer.ClearSelection()
	_playerInventoryContainer.ClearSelection()
	_Refresh()

func _Select(index: int, source: String) -> void:
	_source = source
	_review_quantity = false
	_slot = index
	_pending = false
	var other := _playerInventoryContainer if source == "buy" else _merchantInventoryContainer
	other.ClearSelection()
	var stack := _GetStack()
	_selected_item = stack.item.index if stack != null and stack.item != null else 0
	_selected_price = stack.item.salePrice if stack != null and stack.item != null else 0
	_Refresh()

func _GetStack() -> ItemStack:
	var inventory := _merchantInventory if _source == "buy" else _playerInventory
	return inventory.GetSlot(_slot) if inventory != null else null

func _InventoryChanged(index: int, stack: ItemStack) -> void:
	if _source == "buy":
		# Sólo el refresco de esta casilla del mercader responde a la compra.
		if index != _slot or stack != _GetStack():
			return
		if not _MatchesOffer(stack) or stack.quantity < int(_quantitySpinBox.value):
			_ResetSelection()
			return
	_pending = false
	_Refresh()

func _MatchesOffer(stack: ItemStack) -> bool:
	return stack != null and stack.item != null and stack.item.index > 0 and stack.item.index == _selected_item and stack.item.salePrice == _selected_price

func _Quote() -> int:
	var stack := _GetStack()
	if stack == null or stack.item == null:
		return 0
	var unit := stack.item.salePrice if _source == "buy" else floori(stack.item.salePrice / 2.0)
	return unit * int(_quantitySpinBox.value)

func _ValidSelection() -> bool:
	var stack := _GetStack()
	var quantity := int(_quantitySpinBox.value)
	return not _closing and not _pending and not _review_quantity and _source in ["buy", "sell"] and _MatchesOffer(stack) and quantity > 0 and quantity <= stack.quantity and _Quote() > 0 and not (_source == "sell" and stack.equipped)

func _Refresh() -> void:
	if _actionButton == null:
		return
	if _missions != null: _missions.disabled = _closing or _pending
	_actionButton.text = "Comprar" if _source == "buy" else ("Vender" if _source == "sell" else "Seleccioná un objeto")
	var stack := _GetStack()
	var stock := mini(10000, stack.quantity) if stack != null and stack.item != null and stack.item.index == _selected_item else 0
	if int(_quantitySpinBox.value) > stock and stock != _quick_stock and stock > 0:
		_review_quantity = true
	_adjusting = true
	_quantitySpinBox.max_value = maxi(1, stock)
	_adjusting = false
	_quantitySpinBox.editable = stock > 0
	if _quick_stock != stock:
		_quick_stock = stock
		for child in _quick.get_children(): child.free()
		var seen := {}
		for count in [1, 10, 100, stock]:
			if count < 1 or count > stock or seen.has(count): continue
			seen[count] = true
			var button := Button.new()
			button.text = "Máx. %d" % count if count == stock else str(count)
			button.pressed.connect(func():
				_review_quantity = false
				_quantitySpinBox.value = count
				_Refresh())
			_quick.add_child(button)
	_actionButton.disabled = not _ValidSelection()
	_actionButton.tooltip_text = "Desequipá el objeto antes de venderlo." if _source == "sell" and stack != null and stack.equipped else ""
	_infoLabel.tooltip_text = ItemCondition.describe(stack.instance_state) if stack != null else ""
	_infoLabel.text = "%s · Total: %d oro" % [stack.item.name, _Quote()] if stack != null and stack.item != null and stack.item.index > 0 else "Seleccioná un objeto del mercader o de tu inventario."

func _Submit() -> void:
	if not _ValidSelection():
		return
	if _source == "buy":
		GameProtocol.WriteCommerceBuy(_slot + 1, int(_quantitySpinBox.value), _selected_item, _selected_price)
	else:
		GameProtocol.WriteCommerceSell(_slot + 1, int(_quantitySpinBox.value))
	_pending = true
	_Refresh()

func RequestClose() -> void:
	if _closing:
		return
	_closing = true
	GameProtocol.WriteCommerceEnd()
	hide()
	finished.emit()

func _StyleSlots(grid: InventoryContainer) -> void:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.08, 0.08, 0.08)
	style.border_color = Color(0.3, 0.3, 0.3)
	style.set_border_width_all(1)
	for cell in grid.get_children():
		if cell is InventorySlot:
			cell.add_theme_stylebox_override("panel", style)
