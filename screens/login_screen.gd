extends Node

enum State {
	None,
	Login,
	NewPj
}

@export var _loginPanel:LoginPanel

var _state:State
var measure_login := false
var _started_us := 0
var _connected_us := 0

func _ready() -> void:
	%SecurityOptions.reparent(_loginPanel.get_node("%SecuritySlot"), false)
	_StartIntroduction.call_deferred()
	DisplayServer.window_set_title("PyAO Client " + str(ProjectSettings.get_setting("application/config/version", "unknown")))
	ClientInterface.connected.connect(_OnConnected)
	ClientInterface.disconnected.connect(_OnDisconnected)
	ClientInterface.dataReceived.connect(_OnDataReceived)
	ClientInterface.connection_failed.connect(_OnConnectionFailed)
	var preferences := ConnectionPreferences.load_preferences()
	%Ip.text = preferences.host
	%Port.value = preferences.port
	%UseTLS.button_pressed = preferences.tls
	%CaPath.text = preferences.ca_path
	if OS.has_feature("web"):
		%UseTLS.button_pressed = true
		%UseTLS.disabled = true
		%CaPath.visible = false
	%CancelConnection.pressed.connect(ClientInterface.DisconnectFromHost)
	
	_loginPanel.error.connect(func(message): 
		Utils.ShowAlertDialog("Login", message, self)) 
	
func _OnConnected() -> void:
	if _state == State.NewPj:
		_DetachNetwork()
		var screen = load("uid://bp35uafwebjdb").instantiate()
		ScreenController.SwitchScreen(screen)
	elif _state == State.Login:
		if measure_login: _connected_us = Time.get_ticks_usec()
		GameProtocol.WriteLoginExistingCharacter(_loginPanel.GetUsername(), _loginPanel.GetPassword())
		_Flush()
	
func _OnDisconnected() -> void:
	_SetEndpointControls(true)
	_state = State.None
	_loginPanel.EnableAuthControls()
	_StartIntroduction.call_deferred()
	
func _OnConnectionFailed(message: String) -> void:
	_OnDisconnected()
	Utils.ShowAlertDialog("Conexión", message, self)

func _SetEndpointControls(enabled: bool) -> void:
	%Ip.editable = enabled
	%Port.editable = enabled
	%UseTLS.disabled = OS.has_feature("web") or not enabled
	%CaPath.editable = enabled
	%CancelConnection.visible = not enabled

func _GetEnpoint() -> Dictionary:
	return {
		"host": %Ip.text,
		"port": int(%Port.value),
		"tls": %UseTLS.button_pressed,
		"ca_path": %CaPath.text.strip_edges()
	}

func _OnDataReceived(data:PackedByteArray) -> void:
	var stream = StreamPeerBuffer.new()
	stream.data_array = data
	
	while stream.get_position() < stream.get_size():
		var packetId = stream.get_u8()
		match packetId:
			Enums.ServerPacketID.ErrorMsg:
				_HandleErrorMsg(Utils.GetUnicodeString(stream))
			Enums.ServerPacketID.Logged:
				_HandleLogged(data)
				return

func _HandleErrorMsg(message:String) -> void:
	Utils.ShowAlertDialog("Server", message, self)
	ClientInterface.DisconnectFromHost()

func _HandleLogged(data:PackedByteArray) -> void:
	var logged_us := Time.get_ticks_usec() if measure_login else 0
	_DetachNetwork()
	var screen = load("uid://b2dyxo3826bub").instantiate() as GameScreen
	if measure_login: screen.measure_login(_started_us, _connected_us, logged_us)
	screen._OnDataReceived(data)
	
	ScreenController.SwitchScreen(screen)
		
func _OnLoginPanelSubmit() -> void:
	if measure_login: _started_us = Time.get_ticks_usec()
	_ConnectToHost(State.Login)
		
func _OnLoginPanelRegister() -> void:
	_ConnectToHost(State.NewPj)
		
func _ConnectToHost(state: State) -> void:
	var endpoint = _GetEnpoint()
	var ca: X509Certificate
	if endpoint.tls and not endpoint.ca_path.is_empty():
		ca = X509Certificate.new()
		if ca.load(endpoint.ca_path) != OK:
			_OnConnectionFailed("No se pudo cargar el certificado de la CA elegida")
			return
	if ConnectionPreferences.save_preferences(endpoint) != OK:
		_OnConnectionFailed("No se pudo guardar la configuración de conexión")
		return
	if OS.has_feature("web"):
		WebPreferences.select_endpoint(endpoint.host if endpoint.host.begins_with("wss://") else "wss://%s:%d" % [endpoint.host, endpoint.port])
	_state = state
	_loginPanel.DisableAuthControls()
	_SetEndpointControls(false)
	ClientInterface.ConnectToHost(endpoint.host, endpoint.port, endpoint.tls, ca)

func _Flush() -> void:
	ClientInterface.Send(GameProtocol.Flush());

func _DetachNetwork() -> void:
	for pair in [[ClientInterface.connected, _OnConnected], [ClientInterface.disconnected, _OnDisconnected], [ClientInterface.dataReceived, _OnDataReceived], [ClientInterface.connection_failed, _OnConnectionFailed]]:
		if pair[0].is_connected(pair[1]):
			pair[0].disconnect(pair[1])

func _StartIntroduction() -> void:
	if is_inside_tree() and not is_queued_for_deletion(): AudioManager.PlayIntroduction()

func _exit_tree() -> void:
	if not is_instance_valid(ScreenController.currentScreen) or ScreenController.currentScreen == self:
		AudioManager.PlayMusic(0)
