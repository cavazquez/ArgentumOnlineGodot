extends Node
class_name GameProtocol

static var _writer:StreamPeerBuffer = StreamPeerBuffer.new()

# Función para registrar comandos salientes al servidor
static func _log_outgoing_packet(packet_name: String, params: String = "") -> void:
	if Global.log_outgoing_packets:
		var log_message = "[OUTGOING] " + packet_name
		if params != "":
			log_message += " | " + params
		log_message += " | tick=%d" % Time.get_ticks_msec()
		print(log_message)

# El servidor admite 8 solicitudes iniciales y repone 1 cada 250 ms.
# Dejamos margen para paquetes que lleguen juntos. Sólo se difiere el canal 248.
const WORLD_BURST := 6
const WORLD_INTERVAL_MS := 260
const WORLD_LIMIT := 12
static var _world_waiting: Array[PackedByteArray] = []
static var _world_buffered := 0
static var _world_credit_ms := WORLD_BURST * WORLD_INTERVAL_MS
static var _world_last_ms := 0

static func Flush(now_ms: int = Time.get_ticks_msec()) -> PackedByteArray:
	var data := _writer.data_array
	_writer.clear()
	var has_world := _world_buffered > 0
	_world_buffered = 0
	var frames: Array[PackedByteArray] = []
	if not data.is_empty():
		var validator := AOPacketFramer.new("client")
		frames = validator.feed(data)
		if not validator.error.is_empty() or validator.pending_size() != 0:
			ClientInterface.serialization_failed.emit("No se envió un mensaje fuera del contrato.")
			return PackedByteArray()
	if not has_world and _world_waiting.is_empty():
		return data
	_world_credit_ms = mini(WORLD_BURST * WORLD_INTERVAL_MS, _world_credit_ms + maxi(0, now_ms - _world_last_ms))
	_world_last_ms = now_ms
	var outgoing := PackedByteArray()
	while not _world_waiting.is_empty() and _world_credit_ms >= WORLD_INTERVAL_MS:
		outgoing.append_array(_world_waiting.pop_front())
		_world_credit_ms -= WORLD_INTERVAL_MS
	for frame in frames:
		if frame[0] == 248:
			if _world_credit_ms < WORLD_INTERVAL_MS:
				_world_waiting.append(frame)
				continue
			_world_credit_ms -= WORLD_INTERVAL_MS
		outgoing.append_array(frame)
	return outgoing

static func IsEmpty() -> bool:
	if _writer.get_size() > 0: return false
	return _world_waiting.is_empty() or Time.get_ticks_msec() - _world_last_ms + _world_credit_ms < WORLD_INTERVAL_MS

static func Clear() -> void:
	_writer.clear()
	# Ni las operaciones ni su cupo se comparten entre conexiones.
	_world_waiting.clear()
	_world_buffered = 0
	_world_credit_ms = WORLD_BURST * WORLD_INTERVAL_MS
	_world_last_ms = 0

static func WriteLoginExistingCharacter(username:String, password:String) -> void:
	if not _valid_fields(0, {"username": username, "password": password}):
		return
	if not _can_write(Enums.ClientPacketID.LoginExistingChar):
		return
	var credential_error := CredentialPolicy.validate(username, password)
	if not credential_error.is_empty():
		ClientInterface.serialization_failed.emit(credential_error)
		return
	if not _validate_text_fields([username, password]):
		return
	_log_outgoing_packet("LoginExistingCharacter")
	_writer.put_u8(Enums.ClientPacketID.LoginExistingChar)
	Utils.PutUnicodeString(_writer, username)
	Utils.PutUnicodeString(_writer, password)
	_writer.put_u8(0)
	_writer.put_u8(13)
	_writer.put_u8(0)
	
static func WriteLoginNewChar(username:String, password:String, email:String, job:int, race:int, gender:int, home:int, head:int) -> void:
	if not _valid_fields(2, {"username": username, "password": password, "email": email, "job": job, "race": race, "gender": gender, "home": home, "head": head}):
		return
	if not _can_write(Enums.ClientPacketID.LoginNewChar):
		return
	var credential_error := CredentialPolicy.validate(username, password)
	if not credential_error.is_empty():
		ClientInterface.serialization_failed.emit(credential_error)
		return
	if not _validate_text_fields([username, password, email]):
		return
	_log_outgoing_packet("LoginNewChar")
	_writer.put_u8(Enums.ClientPacketID.LoginNewChar)
	Utils.PutUnicodeString(_writer, username)
	Utils.PutUnicodeString(_writer, password)
	_writer.put_u8(0)
	_writer.put_u8(13)
	_writer.put_u8(0)
	
	_writer.put_u8(race)
	_writer.put_u8(gender)
	_writer.put_u8(job)
	_writer.put_16(head)
	Utils.PutUnicodeString(_writer, email)
	_writer.put_u8(home)
	
static func WriteThrowDice() -> void:
	if not _can_write(Enums.ClientPacketID.ThrowDices):
		return
	_log_outgoing_packet("ThrowDices")
	_writer.put_u8(Enums.ClientPacketID.ThrowDices)
	
static func WriteWalk(heading:int) -> void:
	if not _valid_fields(6, {"heading": heading}):
		return
	if not _can_write(Enums.ClientPacketID.Walk):
		return
	_log_outgoing_packet("Walk", "heading: " + str(heading))
	_writer.put_u8(Enums.ClientPacketID.Walk) 
	_writer.put_u8(heading)
	
static func WriteChangeHeading(heading:int) -> void:
	if not _valid_fields(37, {"heading": heading}):
		return
	if not _can_write(Enums.ClientPacketID.ChangeHeading):
		return
	_log_outgoing_packet("ChangeHeading", "heading: " + str(heading))
	_writer.put_u8(Enums.ClientPacketID.ChangeHeading) 
	_writer.put_u8(heading) 
	
static func WriteEquipItem(slot:int) -> void:
	if not _valid_fields(36, {"slot": slot}):
		return
	if not _can_write(Enums.ClientPacketID.EquipItem):
		return
	_log_outgoing_packet("EquipItem", "slot: " + str(slot))
	_writer.put_u8(Enums.ClientPacketID.EquipItem) 
	_writer.put_u8(slot) 
	
static func WriteUseItem(slot:int) -> void:
	if not _valid_fields(30, {"slot": slot}):
		return
	if not _can_write(Enums.ClientPacketID.UseItem):
		return
	_log_outgoing_packet("UseItem", "slot: " + str(slot))
	_writer.put_u8(Enums.ClientPacketID.UseItem) 
	_writer.put_u8(slot) 
	
static func WriteQuit() -> void:
	if not _can_write(Enums.ClientPacketID.Quit):
		return
	_log_outgoing_packet("Quit")
	_writer.put_u8(Enums.ClientPacketID.Quit)
	
static func WriteSafeToggle() -> void:
	if not _can_write(Enums.ClientPacketID.SafeToggle):
		return
	_log_outgoing_packet("SafeToggle")
	_writer.put_u8(Enums.ClientPacketID.SafeToggle)
	
static func WriteResuscitationToggle() -> void:
	if not _can_write(Enums.ClientPacketID.ResuscitationSafeToggle):
		return
	_log_outgoing_packet("ResuscitationSafeToggle")
	_writer.put_u8(Enums.ClientPacketID.ResuscitationSafeToggle)
	
static func WriteDrop(slot:int, quantity:int) -> void:
	if not _valid_fields(24, {"slot": slot, "quantity": quantity}):
		return
	if not _can_write(Enums.ClientPacketID.Drop):
		return
	_log_outgoing_packet("Drop", "slot: " + str(slot) + ", quantity: " + str(quantity))
	_writer.put_u8(Enums.ClientPacketID.Drop) 
	_writer.put_u8(slot) 
	_writer.put_16(quantity) 
	
static func WriteDoubleClick(x:int, y:int) -> void:
	if not _valid_fields(27, {"x": x, "y": y}):
		return
	if not _can_write(Enums.ClientPacketID.DoubleClick):
		return
	_log_outgoing_packet("DoubleClick", "x: " + str(x) + ", y: " + str(y))
	_writer.put_u8(Enums.ClientPacketID.DoubleClick) 
	_writer.put_u8(x)
	_writer.put_u8(y) 

static func WriteLeftClick(x:int, y:int) -> void:
	if not _valid_fields(26, {"x": x, "y": y}):
		return
	if not _can_write(Enums.ClientPacketID.LeftClick):
		return
	_log_outgoing_packet("LeftClick", "x: " + str(x) + ", y: " + str(y))
	_writer.put_u8(Enums.ClientPacketID.LeftClick) 
	_writer.put_u8(x)
	_writer.put_u8(y) 
	
static func WriteWorkLeftClick(x:int, y:int, skill:int) -> void:
	if not _valid_fields(33, {"x": x, "y": y, "skill": skill}):
		return
	if not _can_write(Enums.ClientPacketID.WorkLeftClick):
		return
	_log_outgoing_packet("WorkLeftClick", "x: " + str(x) + ", y: " + str(y) + ", skill: " + str(skill))
	_writer.put_u8(Enums.ClientPacketID.WorkLeftClick) 
	_writer.put_u8(x)
	_writer.put_u8(y) 
	_writer.put_u8(skill) 
	
static func WriteCommerceEnd() -> void:
	if not _can_write(Enums.ClientPacketID.CommerceEnd):
		return
	_log_outgoing_packet("CommerceEnd")
	_writer.put_u8(Enums.ClientPacketID.CommerceEnd) 
	
static func WriteCommerceSell(slot:int, quantity:int) -> void:
	if not _valid_fields(42, {"slot": slot, "quantity": quantity}):
		return
	if not _can_write(Enums.ClientPacketID.CommerceSell):
		return
	_log_outgoing_packet("CommerceSell", "slot: " + str(slot) + ", quantity: " + str(quantity))
	_writer.put_u8(Enums.ClientPacketID.CommerceSell) 
	_writer.put_u8(slot)
	_writer.put_16(quantity) 

static func WriteCommerceBuy(slot: int, quantity: int, item_id: int, unit_price: int) -> void:
	if not _valid_fields(40, {"slot": slot, "quantity": quantity, "item_id": item_id, "unit_price": unit_price}):
		return
	if not _can_write(Enums.ClientPacketID.CommerceBuy):
		return
	_log_outgoing_packet("CommerceBuy", "slot: " + str(slot) + ", quantity: " + str(quantity))
	_writer.put_u8(Enums.ClientPacketID.CommerceBuy)
	_writer.put_u8(slot)
	_writer.put_16(quantity)
	_writer.put_16(item_id)
	_writer.put_32(unit_price)

static func WriteCommerceStart() -> void:
	if not _can_write(Enums.ClientPacketID.CommerceStart):
		return
	_log_outgoing_packet("CommerceStart")
	_writer.put_u8(Enums.ClientPacketID.CommerceStart)

static func WriteBankStart() -> void:
	if not _can_write(Enums.ClientPacketID.BankStart):
		return
	_log_outgoing_packet("BankStart")
	_writer.put_u8(Enums.ClientPacketID.BankStart)
	
static func WriteBankEnd() -> void:
	if not _can_write(Enums.ClientPacketID.BankEnd):
		return
	_log_outgoing_packet("BankEnd")
	_writer.put_u8(Enums.ClientPacketID.BankEnd)  
	
static func WriteBankExtractItem(slot:int, quantity:int) -> void:
	if not _valid_fields(41, {"slot": slot, "quantity": quantity}):
		return
	if not _can_write(Enums.ClientPacketID.BankExtractItem):
		return
	_log_outgoing_packet("BankExtractItem", "slot: " + str(slot) + ", quantity: " + str(quantity))
	_writer.put_u8(Enums.ClientPacketID.BankExtractItem) 
	_writer.put_u8(slot)
	_writer.put_16(quantity) 

static func WriteBankDepositItem(slot:int, quantity:int) -> void:
	if not _valid_fields(43, {"slot": slot, "quantity": quantity}):
		return
	if not _can_write(Enums.ClientPacketID.BankDeposit):
		return
	_log_outgoing_packet("BankDeposit", "slot: " + str(slot) + ", quantity: " + str(quantity))
	_writer.put_u8(Enums.ClientPacketID.BankDeposit) 
	_writer.put_u8(slot)
	_writer.put_16(quantity) 
	
static func WriteBankDepositGold(quantity:int) -> void:
	if not _valid_fields(112, {"amount": quantity}):
		return
	if not _can_write(Enums.ClientPacketID.BankDepositGold):
		return
	_log_outgoing_packet("BankDepositGold", "quantity: " + str(quantity))
	_writer.put_u8(Enums.ClientPacketID.BankDepositGold) 
	_writer.put_32(quantity)
	
static func WriteBankExtractGold(quantity:int) -> void:
	if not _valid_fields(111, {"amount": quantity}):
		return
	if not _can_write(Enums.ClientPacketID.BankExtractGold):
		return
	_log_outgoing_packet("BankExtractGold", "quantity: " + str(quantity))
	_writer.put_u8(Enums.ClientPacketID.BankExtractGold) 
	_writer.put_32(quantity)

static func WriteRequestAccountState() -> void:
	if not _can_write(Enums.ClientPacketID.RequestAccountState):
		return
	_log_outgoing_packet("RequestAccountState")
	_writer.put_u8(Enums.ClientPacketID.RequestAccountState)

static func WriteOnline() -> void:
	if not _can_write(Enums.ClientPacketID.Online):
		return
	_log_outgoing_packet("Online")
	_writer.put_u8(Enums.ClientPacketID.Online)

static func WriteGamble(amount:int) -> void:
	if not _can_write(Enums.ClientPacketID.Gamble):
		return
	_log_outgoing_packet("Gamble", "amount: " + str(amount))
	_writer.put_u8(Enums.ClientPacketID.Gamble)
	_writer.put_16(amount)

static func WriteResucitate() -> void:
	if not _can_write(Enums.ClientPacketID.Resucitate):
		return
	_log_outgoing_packet("Resucitate")
	_writer.put_u8(Enums.ClientPacketID.Resucitate)

static func WriteGuildLeave() -> void:
	if not _can_write(Enums.ClientPacketID.GuildLeave):
		return
	_log_outgoing_packet("GuildLeave")
	_writer.put_u8(Enums.ClientPacketID.GuildLeave)

static func WriteHeal() -> void:
	if not _can_write(Enums.ClientPacketID.Heal):
		return
	_log_outgoing_packet("Heal")
	_writer.put_u8(Enums.ClientPacketID.Heal)

static func WriteAttack() -> void:
	if not _can_write(Enums.ClientPacketID.Attack):
		return
	_log_outgoing_packet("Attack")
	_writer.put_u8(Enums.ClientPacketID.Attack)

static func WritePickup() -> void:
	if not _can_write(Enums.ClientPacketID.PickUp):
		return
	_log_outgoing_packet("PickUp")
	_writer.put_u8(Enums.ClientPacketID.PickUp)
	
static func WriteRequestPositionUpdate() -> void:
	if not _can_write(Enums.ClientPacketID.RequestPositionUpdate):
		return
	_log_outgoing_packet("RequestPositionUpdate")
	_writer.put_u8(Enums.ClientPacketID.RequestPositionUpdate)

static func WriteMeditate() -> void:
	if not _can_write(Enums.ClientPacketID.Meditate):
		return
	_log_outgoing_packet("Meditate")
	_writer.put_u8(Enums.ClientPacketID.Meditate)
	
static func WriteWork(skill:int) -> void:
	if not _valid_fields(28, {"skill": skill}):
		return
	if not _can_write(Enums.ClientPacketID.Work):
		return
	_log_outgoing_packet("Work", "skill: " + str(skill))
	_writer.put_u8(Enums.ClientPacketID.Work) 
	_writer.put_u8(skill) 

static func WriteTalk(text:String) -> void:
	if not _valid_fields(3, {"message": text}):
		return
	if not _can_write(Enums.ClientPacketID.Talk):
		return
	if not _validate_text_fields([text]):
		return
	# Los comandos administrativos pueden contener credenciales; nunca registrar argumentos.
	_log_outgoing_packet("Talk", "command" if text.strip_edges().begins_with("/") else "chat")
	_writer.put_u8(Enums.ClientPacketID.Talk) 
	Utils.PutUnicodeString(_writer, text)

static func WriteYell(text:String) -> void:
	if not _valid_fields(4, {"message": text}):
		return
	if not _can_write(Enums.ClientPacketID.Yell):
		return
	if not _validate_text_fields([text]):
		return
	_log_outgoing_packet("Yell", "text: " + text)
	_writer.put_u8(Enums.ClientPacketID.Yell)
	Utils.PutUnicodeString(_writer, text)

static func WriteWhisper(receiver:String, text:String) -> void:
	if not _valid_fields(5, {"receiver": receiver, "message": text}):
		return
	if not _can_write(Enums.ClientPacketID.Whisper):
		return
	if not _validate_text_fields([receiver, text]):
		return
	_log_outgoing_packet("Whisper", "receiver: " + receiver + ", text: " + text)
	_writer.put_u8(Enums.ClientPacketID.Whisper)
	Utils.PutUnicodeString(_writer, receiver)
	Utils.PutUnicodeString(_writer, text)

static func WritePing() -> void:
	if not _can_write(Enums.ClientPacketID.Ping):
		return
	_log_outgoing_packet("Ping")
	_writer.put_u8(Enums.ClientPacketID.Ping)

static func WriteSpellInfo(slot:int) -> void:
	if not _valid_fields(35, {"slot": slot}):
		return
	if not _can_write(Enums.ClientPacketID.SpellInfo):
		return
	_log_outgoing_packet("SpellInfo", "slot: " + str(slot))
	_writer.put_u8(Enums.ClientPacketID.SpellInfo) 
	_writer.put_u8(slot) 

static func WriteCastSpell(slot:int) -> void:
	if not _valid_fields(25, {"slot": slot}):
		return
	if not _can_write(Enums.ClientPacketID.CastSpell):
		return
	_log_outgoing_packet("CastSpell", "slot: " + str(slot))
	_writer.put_u8(Enums.ClientPacketID.CastSpell) 
	_writer.put_u8(slot) 
	
static func WriteCastTarget(slot: int, tile: Vector2i) -> bool:
	if not _valid_fields(253, {"slot": slot, "x": tile.x, "y": tile.y}):
		return false
	if not _can_write(253) or slot < 1 or slot > Consts.MaxUserHechizos or tile.x < 1 or tile.x > 100 or tile.y < 1 or tile.y > 100:
		return false
	_writer.put_u8(253)
	_writer.put_u8(1)
	_writer.put_u8(slot)
	_writer.put_16(tile.x)
	_writer.put_16(tile.y)
	return true

static func WriteMoveSpell(upwards: bool, slot: int) -> bool:
	if not _valid_fields(45, {"upwards": int(upwards), "slot": slot}):
		return false
	if not _can_write(Enums.ClientPacketID.MoveSpell) or slot < 1 or slot > Consts.MaxUserHechizos:
		return false
	if (upwards and slot == 1) or (not upwards and slot == Consts.MaxUserHechizos):
		return false
	_writer.put_u8(Enums.ClientPacketID.MoveSpell)
	_writer.put_u8(1 if upwards else 0)
	_writer.put_u8(slot)
	return true

static func WriteWarpChar(username:String, map_id:int, x:int, y:int) -> void:
	if not _valid_fields(122, {"username": username, "map": map_id, "x": x, "y": y}):
		return
	if not _can_write(Enums.ClientPacketID.GMCommands, Enums.EGMCommands.WARP_CHAR):
		return
	if not _validate_text_fields([username]):
		return
	_log_outgoing_packet("WarpChar", "username: " + username + ", map_id: " + str(map_id) + ", x: " + str(x) + ", y: " + str(y))
	_writer.put_u8(Enums.ClientPacketID.GMCommands) 
	_writer.put_u8(Enums.EGMCommands.WARP_CHAR) 
	Utils.PutUnicodeString(_writer, username)
	_writer.put_16(map_id) 
	_writer.put_u8(x) 
	_writer.put_u8(y) 

static func WriteRequestStats() -> void:
	if not _can_write(Enums.ClientPacketID.RequestStats):
		return
	_log_outgoing_packet("RequestStats")
	_writer.put_u8(Enums.ClientPacketID.RequestStats)

static func WriteRequestSkills() -> void:
	if not _can_write(Enums.ClientPacketID.RequestSkills):
		return
	_log_outgoing_packet("RequestSkills")
	_writer.put_u8(Enums.ClientPacketID.RequestSkills)


static func WriteRequestAtributes() -> void:
	if not _can_write(Enums.ClientPacketID.RequestAtributes):
		return
	_log_outgoing_packet("RequestAtributes")
	_writer.put_u8(Enums.ClientPacketID.RequestAtributes)


static func WriteRequestMiniStats() -> void:
	if not _can_write(Enums.ClientPacketID.RequestMiniStats):
		return
	_log_outgoing_packet("RequestMiniStats")
	_writer.put_u8(Enums.ClientPacketID.RequestMiniStats)


static func WriteRequestFame() -> void:
	if not _can_write(Enums.ClientPacketID.RequestFame):
		return
	_log_outgoing_packet("RequestFame")
	_writer.put_u8(Enums.ClientPacketID.RequestFame)


static func WriteModifySkills(deltas: Array, operation_id: String = "") -> bool:
	if not _valid_fields(38, {"operation_id": operation_id}):
		return false
	if not _can_write(Enums.ClientPacketID.ModifySkills) or not SkillAllocationState.valid_identity(operation_id) or deltas.size() != 22:
		return false
	for index in deltas.size():
		if typeof(deltas[index]) != TYPE_INT or deltas[index] < 0 or deltas[index] > 100:
			return false
		if deltas[index] > 0 and not SkillCatalog.definitions()[index].implemented:
			return false
	_writer.put_u8(Enums.ClientPacketID.ModifySkills)
	_writer.put_u8(1)
	Utils.PutUnicodeString(_writer, operation_id)
	for index in deltas.size():
		_writer.put_u8(index + 1)
		_writer.put_16(deltas[index])
	return true

static func write_invisible() -> void:
	if not _can_write(Enums.ClientPacketID.GMCommands, Enums.EGMCommands.INVISIBLE):
		return
	_log_outgoing_packet("Invisible")
	_writer.put_u8(Enums.ClientPacketID.GMCommands)
	_writer.put_u8(Enums.EGMCommands.INVISIBLE)

static func change_description(description:String) -> void:
	WriteTalk("/DESC " + description)

# Envía la alineación seleccionada para el nuevo gremio al servidor
# @param alignment_type: Tipo de alineación del gremio (ver Enums.AlignmentType)
static func WriteGuildFundation(alignment_type: int = -1) -> void:
	if not _can_write(Enums.ClientPacketID.GuildFundation):
		return
	_log_outgoing_packet("GuildFundation", "alignment_type: " + str(alignment_type))
	_writer.put_u8(Enums.ClientPacketID.GuildFundation)
	_writer.put_u8(alignment_type)

# ===== COMANDOS DE MASCOTAS =====
static func WritePetStand() -> void:
	if not _can_write(Enums.ClientPacketID.PetStand):
		return
	_log_outgoing_packet("PetStand")
	_writer.put_u8(Enums.ClientPacketID.PetStand)


static func WritePetFollow() -> void:
	if not _can_write(Enums.ClientPacketID.PetFollow):
		return
	_log_outgoing_packet("PetFollow")
	_writer.put_u8(Enums.ClientPacketID.PetFollow)


static func WriteReleasePet() -> void:
	if not _can_write(Enums.ClientPacketID.ReleasePet):
		return
	_log_outgoing_packet("ReleasePet")
	_writer.put_u8(Enums.ClientPacketID.ReleasePet)


# ===== COMANDOS DE ENTRENAMIENTO Y DESCANSO =====
static func WriteTrainList() -> void:
	if not _can_write(Enums.ClientPacketID.TrainList):
		return
	_log_outgoing_packet("TrainList")
	_writer.put_u8(Enums.ClientPacketID.TrainList)


static func WriteRest() -> void:
	if not _can_write(Enums.ClientPacketID.Rest):
		return
	_log_outgoing_packet("Rest")
	_writer.put_u8(Enums.ClientPacketID.Rest)


# ===== COMANDOS DE INFORMACIÓN =====
static func WriteConsultation() -> void:
	if not _can_write(Enums.ClientPacketID.Consultation):
		return
	_log_outgoing_packet("Consultation")
	_writer.put_u8(Enums.ClientPacketID.Consultation)


static func WriteHelp() -> void:
	if not _can_write(Enums.ClientPacketID.Help):
		return
	_log_outgoing_packet("Help")
	_writer.put_u8(Enums.ClientPacketID.Help)


static func WriteEnlist() -> void:
	if not _can_write(Enums.ClientPacketID.Enlist):
		return
	_log_outgoing_packet("Enlist")
	_writer.put_u8(Enums.ClientPacketID.Enlist)


static func WriteInformation() -> void:
	if not _can_write(Enums.ClientPacketID.Information):
		return
	_log_outgoing_packet("Information")
	_writer.put_u8(Enums.ClientPacketID.Information)


static func WriteReward() -> void:
	if not _can_write(Enums.ClientPacketID.Reward):
		return
	_log_outgoing_packet("Reward")
	_writer.put_u8(Enums.ClientPacketID.Reward)


static func WriteRequestMOTD() -> void:
	if not _can_write(Enums.ClientPacketID.RequestMOTD):
		return
	_log_outgoing_packet("RequestMOTD")
	_writer.put_u8(Enums.ClientPacketID.RequestMOTD)


static func WriteUpTime() -> void:
	if not _can_write(Enums.ClientPacketID.Uptime):
		return
	_log_outgoing_packet("UpTime")
	_writer.put_u8(Enums.ClientPacketID.Uptime)


# ===== COMANDOS DE PARTY =====
static func WritePartyLeave() -> void:
	if not _can_write(Enums.ClientPacketID.PartyLeave):
		return
	_log_outgoing_packet("PartyLeave")
	_writer.put_u8(Enums.ClientPacketID.PartyLeave)


static func WritePartyCreate() -> void:
	if not _can_write(Enums.ClientPacketID.PartyCreate):
		return
	_log_outgoing_packet("PartyCreate")
	_writer.put_u8(Enums.ClientPacketID.PartyCreate)


static func WritePartyJoin(nickname: String) -> void:
	if not _valid_fields(93, {"nickname": nickname}):
		return
	if not _can_write(Enums.ClientPacketID.PartyJoin):
		return
	if not _validate_text_fields([nickname]):
		return
	var message := CredentialPolicy.username_error(nickname)
	if not message.is_empty():
		ClientInterface.serialization_failed.emit(message)
		return
	_log_outgoing_packet("PartyJoin")
	_writer.put_u8(Enums.ClientPacketID.PartyJoin)
	Utils.PutUnicodeString(_writer, nickname)


static func WriteShareNpc() -> void:
	if not _can_write(Enums.ClientPacketID.ShareNpc):
		return
	_log_outgoing_packet("ShareNpc")
	_writer.put_u8(Enums.ClientPacketID.ShareNpc)


static func WriteStopSharingNpc() -> void:
	if not _can_write(Enums.ClientPacketID.StopSharingNpc):
		return
	_log_outgoing_packet("StopSharingNpc")
	_writer.put_u8(Enums.ClientPacketID.StopSharingNpc)


static func WritePartyKick(nickname:String) -> void:
	if not _valid_fields(116, {"nickname": nickname}):
		return
	if not _can_write(Enums.ClientPacketID.PartyKick):
		return
	if not _validate_text_fields([nickname]):
		return
	_log_outgoing_packet("PartyKick", "nickname: " + nickname)
	_writer.put_u8(Enums.ClientPacketID.PartyKick)
	Utils.PutUnicodeString(_writer, nickname)


static func WritePartySetLeader(nickname:String) -> void:
	if not _valid_fields(117, {"nickname": nickname}):
		return
	if not _can_write(Enums.ClientPacketID.PartySetLeader):
		return
	if not _validate_text_fields([nickname]):
		return
	_log_outgoing_packet("PartySetLeader", "nickname: " + nickname)
	_writer.put_u8(Enums.ClientPacketID.PartySetLeader)
	Utils.PutUnicodeString(_writer, nickname)


static func WritePartyAcceptMember(nickname:String) -> void:
	if not _valid_fields(118, {"nickname": nickname}):
		return
	if not _can_write(Enums.ClientPacketID.PartyAcceptMember):
		return
	if not _validate_text_fields([nickname]):
		return
	_log_outgoing_packet("PartyAcceptMember", "nickname: " + nickname)
	_writer.put_u8(Enums.ClientPacketID.PartyAcceptMember)
	Utils.PutUnicodeString(_writer, nickname)


# ===== COMANDOS DE ENCUESTAS Y MENSAJES =====
static func WriteInquiry() -> void:
	if not _can_write(Enums.ClientPacketID.Inquiry):
		return
	_log_outgoing_packet("Inquiry")
	_writer.put_u8(Enums.ClientPacketID.Inquiry)


static func WriteInquiryVote(vote:int) -> void:
	if not _can_write(Enums.ClientPacketID.InquiryVote):
		return
	_log_outgoing_packet("InquiryVote", "vote: " + str(vote))
	_writer.put_u8(Enums.ClientPacketID.InquiryVote)
	_writer.put_u8(vote)


static func WriteGuildMessage(message:String) -> void:
	if not _can_write(Enums.ClientPacketID.GuildMessage):
		return
	if not _validate_text_fields([message]):
		return
	_log_outgoing_packet("GuildMessage", "message: " + message)
	_writer.put_u8(Enums.ClientPacketID.GuildMessage)
	Utils.PutUnicodeString(_writer, message)


static func WritePartyMessage(message:String) -> void:
	if not _valid_fields(96, {"message": message}):
		return
	if not _can_write(Enums.ClientPacketID.PartyMessage):
		return
	if not _validate_text_fields([message]):
		return
	_log_outgoing_packet("PartyMessage", "message: " + message)
	_writer.put_u8(Enums.ClientPacketID.PartyMessage)
	Utils.PutUnicodeString(_writer, message)


static func WriteCentinelReport(code:int) -> void:
	if not _can_write(Enums.ClientPacketID.CentinelReport):
		return
	_log_outgoing_packet("CentinelReport", "code: " + str(code))
	_writer.put_u8(Enums.ClientPacketID.CentinelReport)
	_writer.put_16(code)


static func WriteGuildOnline() -> void:
	if not _can_write(Enums.ClientPacketID.GuildOnline):
		return
	_log_outgoing_packet("GuildOnline")
	_writer.put_u8(Enums.ClientPacketID.GuildOnline)


static func WritePartyOnline() -> void:
	if not _can_write(Enums.ClientPacketID.PartyOnline):
		return
	_log_outgoing_packet("PartyOnline")
	_writer.put_u8(Enums.ClientPacketID.PartyOnline)


static func WriteCouncilMessage(message:String) -> void:
	if not _can_write(Enums.ClientPacketID.CouncilMessage):
		return
	if not _validate_text_fields([message]):
		return
	_log_outgoing_packet("CouncilMessage", "message: " + message)
	_writer.put_u8(Enums.ClientPacketID.CouncilMessage)
	Utils.PutUnicodeString(_writer, message)

static func WriteGuildFundate() -> void:
	if not _can_write(Enums.ClientPacketID.GuildFundate):
		return
	_log_outgoing_packet("GuildFundate")
	_writer.put_u8(Enums.ClientPacketID.GuildFundate)

static func WriteRoleMasterRequest(question:String) -> void:
	if not _can_write(Enums.ClientPacketID.RoleMasterRequest):
		return
	if not _validate_text_fields([question]):
		return
	_log_outgoing_packet("RoleMasterRequest", "question: " + question)
	_writer.put_u8(Enums.ClientPacketID.RoleMasterRequest)
	Utils.PutUnicodeString(_writer, question)


static func WriteGMRequest() -> void:
	if not _can_write(Enums.ClientPacketID.GMRequest):
		return
	_log_outgoing_packet("GMRequest")
	_writer.put_u8(Enums.ClientPacketID.GMRequest)


static func WriteBugReport(description:String) -> void:
	if not _can_write(Enums.ClientPacketID.BugReport):
		return
	if not _validate_text_fields([description]):
		return
	_log_outgoing_packet("BugReport", "description: " + description)
	_writer.put_u8(Enums.ClientPacketID.BugReport)
	Utils.PutUnicodeString(_writer, description)



# ===== COMANDOS DE CLAN =====
static func WriteGuildVote(nickname:String) -> void:
	if not _can_write(Enums.ClientPacketID.GuildVote):
		return
	if not _validate_text_fields([nickname]):
		return
	_log_outgoing_packet("GuildVote", "nickname: " + nickname)
	_writer.put_u8(Enums.ClientPacketID.GuildVote)
	Utils.PutUnicodeString(_writer, nickname)


static func WritePunishments(nickname:String) -> void:
	if not _can_write(Enums.ClientPacketID.Punishments):
		return
	if not _validate_text_fields([nickname]):
		return
	_log_outgoing_packet("Punishments", "nickname: " + nickname)
	_writer.put_u8(Enums.ClientPacketID.Punishments)
	Utils.PutUnicodeString(_writer, nickname)


# ===== COMANDOS VARIOS =====
static func WriteLeaveFaction() -> void:
	if not _can_write(Enums.ClientPacketID.LeaveFaction):
		return
	_log_outgoing_packet("LeaveFaction")
	_writer.put_u8(Enums.ClientPacketID.LeaveFaction)


static func WriteDenounce(denounce_text:String) -> void:
	if not _can_write(Enums.ClientPacketID.Denounce):
		return
	if not _validate_text_fields([denounce_text]):
		return
	_log_outgoing_packet("Denounce", "denounce_text: " + denounce_text)
	_writer.put_u8(Enums.ClientPacketID.Denounce)
	Utils.PutUnicodeString(_writer, denounce_text)


static func WritePasswordRequest(operation_id: String, current_password: String, new_password: String) -> bool:
	if not _valid_fields(107, {"operation_id": operation_id, "current_password": current_password, "new_password": new_password}):
		return false
	if not _can_write(Enums.ClientPacketID.ChangePassword):
		return false
	if not operation_id.is_empty() and not SkillAllocationState.valid_identity(operation_id):
		return false
	if not current_password.is_empty() or not new_password.is_empty():
		if operation_id.is_empty() or not CredentialPolicy.validate("usr", current_password).is_empty() or not CredentialPolicy.validate("usr", new_password).is_empty():
			return false
	_writer.put_u8(Enums.ClientPacketID.ChangePassword)
	_writer.put_u8(1)
	Utils.PutUnicodeString(_writer, operation_id)
	Utils.PutUnicodeString(_writer, current_password)
	Utils.PutUnicodeString(_writer, new_password)
	return true

static func WriteChangePassword(current_password: String, new_password: String, operation_id: String = "") -> void:
	WritePasswordRequest(operation_id, current_password, new_password)


# ===== COMANDOS GM =====
static func WriteTeleportChar(username:String, map:int, x:int, y:int) -> void:
	WriteWarpChar(username, map, x, y)


static func WriteWarpMeToTarget() -> void:
	if not _can_write(Enums.ClientPacketID.GMCommands):
		return
	_log_outgoing_packet("WarpMeToTarget")
	_writer.put_u8(Enums.ClientPacketID.GMCommands)
	_writer.put_u8(Enums.EGMCommands.WARP_ME_TO_TARGET)

static func _validate_text_fields(values: Array[String]) -> bool:
	for value in values:
		if not Utils.CanEncodeLatin1(value):
			ClientInterface.serialization_failed.emit("El texto contiene caracteres fuera de Latin-1; no se envió el comando")
			return false
		if value.length() > 1024:
			ClientInterface.serialization_failed.emit("El texto supera el límite del protocolo; no se envió el comando")
			return false
	return true

static func _can_write(packet_id: int, subcommand: int = -1) -> bool:
	if ClientInterface.capabilities.can_send(packet_id, subcommand):
		return true
	ClientInterface.serialization_failed.emit("Esta función no está disponible en el servidor conectado")
	return false

static func _valid_fields(packet_id: int, values: Dictionary) -> bool:
	var entry: Dictionary = ClientInterface.capabilities._contract.directions.client.get(str(packet_id), {})
	var fields: Array = entry.get("fields", []).duplicate()
	if entry.has("variants"): fields.append_array(entry.variants.get(str(values.get("subcommand", -1)), []))
	var limits := {"u8": [0, 255], "i16": [-32768, 32767], "i32": [-2147483648, 2147483647]}
	for field in fields:
		if not values.has(field.name): continue
		var value: Variant = values[field.name]
		var valid := true
		if field.type == "str16":
			valid = value is String and Utils.CanEncodeLatin1(value) and value.length() >= int(field.get("min_bytes", 0)) and value.length() <= int(field.max_bytes)
		elif limits.has(field.type):
			var bounds: Array = limits[field.type]
			valid = TradeSnapshot.integer(value, int(field.get("min", bounds[0])), int(field.get("max", bounds[1])))
		if not valid:
			ClientInterface.serialization_failed.emit("El valor ingresado está fuera del rango permitido.")
			return false
	return true

static func WriteMoveItem(source: int, destination: int) -> void:
	if not _valid_fields(129, {"source": source, "destination": destination}):
		return
	if source < 1 or source > Consts.MaxInventorySlots or destination < 1 or destination > Consts.MaxInventorySlots or source == destination:
		return
	if not _can_write(Enums.ClientPacketID.MoveItem):
		return
	_writer.put_u8(Enums.ClientPacketID.MoveItem)
	_writer.put_u8(source)
	_writer.put_u8(destination)

static func WriteTradeAction(session_id: String, revision: int, action: int, slot: int = 0, quantity: int = 0) -> bool:
	if not _valid_fields(252, {"session_id": session_id, "revision": revision, "action": action, "slot": slot, "quantity": quantity}):
		return false
	if not _can_write(252) or not TradeSnapshot.is_session_id(session_id) or revision < 0 or revision > 2147483647:
		return false
	if action < 0 or action > 5 or slot < 0 or slot > 30 or quantity < 0 or quantity > 999999999:
		return false
	_writer.put_u8(252)
	_writer.put_u8(1)
	Utils.PutUnicodeString(_writer, session_id)
	_writer.put_32(revision)
	_writer.put_u8(action)
	_writer.put_u8(slot)
	_writer.put_32(quantity)
	return true

static func WriteGuildRequestDetails() -> bool:
	if not _can_write(69):
		return false
	_writer.put_u8(69)
	return true


static func NewSkillActionId() -> String:
	return "%d.%s" % [int(Time.get_unix_time_from_system()), Crypto.new().generate_random_bytes(16).hex_encode()]

static func WriteSkillAction(action: String, params: Dictionary, identity: String = "") -> bool:
	if not _can_write(251):
		return false
	if identity.is_empty():
		identity = NewSkillActionId()
	if not SkillAllocationState.valid_identity(identity):
		return false
	var request := JSON.stringify({"id": identity, "action": action, "params": params})
	if request.length() > 1020 or not Utils.CanEncodeLatin1(request):
		return false
	_writer.put_u8(251)
	_writer.put_u8(1)
	Utils.PutUnicodeString(_writer, request)
	return true


static func WriteWorldAction(action: String, params: Dictionary, revision: String = "", identity: String = "") -> bool:
	if not _can_write(248):
		return false
	if identity.is_empty():
		identity = NewSkillActionId()
	if not SkillAllocationState.valid_identity(identity):
		return false
	var request := JSON.stringify({"id": identity, "epoch": ClientInterface.world_state.epoch, "revision": revision, "action": action, "params": params})
	if request.length() > 1020 or not Utils.CanEncodeLatin1(request):
		return false
	if _world_waiting.size() + _world_buffered >= WORLD_LIMIT:
		ClientInterface.serialization_failed.emit("Hay demasiadas consultas pendientes. Esperá un momento y volvé a intentar.")
		return false
	_world_buffered += 1
	_writer.put_u8(248)
	_writer.put_u8(1)
	Utils.PutUnicodeString(_writer, request)
	return true
