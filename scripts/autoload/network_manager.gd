extends Node

signal player_connected(peer_id: int)
signal player_disconnected(peer_id: int)
signal server_created()
signal connection_failed()
signal connection_succeeded()
signal match_started()
## Хост закрыл игру или связь с ним потеряна (только у клиента).
signal server_disconnected()
## Пришли новые остатки склада своей стороны.
signal stock_changed()
## Склад выдал нашему игроку обоймы (ответ на request_clips).
signal clips_granted(count: int)

const DEFAULT_PORT := 7000
const MAX_CLIENTS := 6
const MAX_NAME_LENGTH := 16
const MAX_KEY_LENGTH := 32
const War := preload("res://scripts/war/war_state.gd")

var peer: ENetMultiplayerPeer
var is_host := false
var players: Dictionary = {}
## Состояние войны — только у хоста, у клиентов null.
var war: War
## Склад своей стороны — единственное, что игрок знает о складах (чужой не виден).
var team_stock: Dictionary = {}
## Ключи подключённых игроков (peer id → ключ), только у хоста: другим их не рассылают.
var _player_keys: Dictionary = {}
var _match_in_progress := false


func _ready() -> void:
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connected_to_server.connect(_on_connected_to_server)
	multiplayer.connection_failed.connect(_on_connection_failed)
	multiplayer.server_disconnected.connect(_on_server_disconnected)


func host_game(port: int = DEFAULT_PORT) -> void:
	peer = ENetMultiplayerPeer.new()
	var err := peer.create_server(port, MAX_CLIENTS)
	if err != OK:
		push_error("Failed to create server: %s" % error_string(err))
		connection_failed.emit()
		return
	multiplayer.multiplayer_peer = peer
	is_host = true
	war = War.new()
	players.clear()
	_player_keys.clear()
	_add_player(1, GameSettings.player_name, GameSettings.player_key)
	_send_stock(1)
	var discovery_err := LanDiscovery.start_hosting(port, "Rankborn Lobby")
	if discovery_err != OK:
		push_warning("LAN discovery unavailable — lobby won't be visible in browser")
	server_created.emit()
	print("Server created on port %d" % port)


func join_game(address: String, port: int = DEFAULT_PORT) -> void:
	LanDiscovery.stop()
	peer = ENetMultiplayerPeer.new()
	var err := peer.create_client(address, port)
	if err != OK:
		push_error("Failed to connect: %s" % error_string(err))
		connection_failed.emit()
		return
	multiplayer.multiplayer_peer = peer
	is_host = false
	print("Connecting to %s:%d" % [address, port])


func disconnect_game() -> void:
	LanDiscovery.stop()
	if peer:
		peer.close()
		peer = null
	players.clear()
	war = null
	team_stock.clear()
	_player_keys.clear()
	is_host = false
	_match_in_progress = false
	multiplayer.multiplayer_peer = null


func get_player_id() -> int:
	return multiplayer.get_unique_id()


## Ник для показа: обрезанный, без пустых строк; запасной — «Игрок_NNNN».
static func sanitize_name(raw: String, peer_id: int) -> String:
	var clean := raw.strip_edges().left(MAX_NAME_LENGTH)
	if clean.is_empty():
		clean = "Игрок_%d" % (absi(peer_id) % 10000)
	return clean


## Адрес, который хост показывает друзьям. Сначала частные LAN-диапазоны,
## затем любой другой IPv4 (VPN, CGNAT, нестандартная сеть) — loopback только
## если других нет: 127.0.0.1 с другой машины бесполезен.
func get_lan_ip() -> String:
	var fallback := ""
	for addr in IP.get_local_addresses():
		var parts := addr.split(".")
		if parts.size() != 4:
			continue  # IPv6
		if addr.begins_with("192.168.") or addr.begins_with("10."):
			return addr
		if parts[0] == "172" and int(parts[1]) >= 16 and int(parts[1]) <= 31:
			return addr
		if fallback.is_empty() and not addr.begins_with("127.") \
				and not addr.begins_with("169.254.") and addr != "0.0.0.0":
			fallback = addr
	return fallback if not fallback.is_empty() else "127.0.0.1"


func start_match() -> void:
	if not is_host:
		return
	LanDiscovery.stop()
	_match_in_progress = true
	# Только представившимся: у остальных ещё нет стороны и места на базе.
	for id in players:
		_start_match.rpc_id(id)


@rpc("authority", "call_local", "reliable")
func _start_match() -> void:
	match_started.emit()


@rpc("authority", "reliable")
func _sync_player_list(list: Dictionary) -> void:
	players = list
	for id in players:
		player_connected.emit(id)
	print("Synced player list: %s" % str(players.keys()))


func _on_peer_connected(id: int) -> void:
	# Игрок появится в списке, когда представится (_register_name): без его ключа
	# неизвестно, за какую сторону он воюет.
	print("Player connected: %d" % id)


## Хост заводит игрока: сторона (закреплённая за ключом или меньшая) и место на базе.
func _add_player(id: int, raw_name: String, key: String) -> void:
	key = key.left(MAX_KEY_LENGTH)
	# Два экземпляра на одной машине делят настройки и ключ — второго не опознаём.
	if key in _player_keys.values():
		key = ""
	var team := war.assign_side(key, _smallest_team())
	var used_slots: Array[int] = []
	for info in players.values():
		if int(info.team) == team:
			used_slots.append(int(info.spawn_index))
	var spawn_index: int = 0
	while spawn_index in used_slots:
		spawn_index += 1
	players[id] = {"name": sanitize_name(raw_name, id), "team": team, "spawn_index": spawn_index}
	_player_keys[id] = key


## Сторона, где меньше игроков; при равенстве — первая.
func _smallest_team() -> int:
	var counts: Array[int] = [0, 0]
	for info in players.values():
		counts[int(info.team)] += 1
	return 1 if counts[1] < counts[0] else 0


## Наш игрок просит обоймы со склада своей стороны; ответ — сигнал clips_granted.
func request_clips(count: int) -> void:
	if is_host:
		_grant_clips(1, count)
	elif peer != null:
		_request_clips.rpc_id(1, count)


@rpc("any_peer", "reliable")
func _request_clips(count: int) -> void:
	if is_host:
		_grant_clips(multiplayer.get_remote_sender_id(), count)


## Только хост: списывает со склада и сообщает новый остаток всей стороне.
func _grant_clips(id: int, count: int) -> void:
	if not players.has(id):
		return
	var team := int(players[id].team)
	# Число приходит от клиента: больше подсумка за раз не выдаём.
	var granted := war.take_clips(team, mini(count, War.MAX_EXTRA_CLIPS))
	if granted > 0:
		for other in players:
			if int(players[other].team) == team:
				_send_stock(other)
	if id == 1:
		_receive_clips(granted)
	else:
		_receive_clips.rpc_id(id, granted)


@rpc("authority", "reliable")
func _receive_clips(count: int) -> void:
	clips_granted.emit(count)


## Хост сообщает игроку склад его стороны.
func _send_stock(id: int) -> void:
	var stock: Dictionary = war.stocks[int(players[id].team)]
	if id == 1:
		_receive_stock(stock.duplicate())
	else:
		_receive_stock.rpc_id(id, stock)


@rpc("authority", "reliable")
func _receive_stock(stock: Dictionary) -> void:
	team_stock = stock
	stock_changed.emit()


func _on_peer_disconnected(id: int) -> void:
	players.erase(id)
	_player_keys.erase(id)
	player_disconnected.emit(id)
	print("Player disconnected: %d" % id)


func _on_connected_to_server() -> void:
	var my_id := multiplayer.get_unique_id()
	_register_name.rpc_id(1, GameSettings.player_name, GameSettings.player_key)
	connection_succeeded.emit()
	print("Connected to server as %d" % my_id)


## Клиент представляется хосту: ник и постоянный ключ. Хост заводит игрока и рассылает
## список всем; идущий матч начинается для новичка только после этого.
@rpc("any_peer", "reliable")
func _register_name(raw_name: String, key: String) -> void:
	if not is_host:
		return
	var id := multiplayer.get_remote_sender_id()
	if players.has(id):
		return
	_add_player(id, raw_name, key)
	# Склад раньше списка: получив себя в списке, клиент уже знает и склад.
	_send_stock(id)
	_sync_player_list.rpc(players)
	player_connected.emit(id)
	if _match_in_progress:
		_start_match.rpc_id(id)


func _on_server_disconnected() -> void:
	print("Server disconnected")
	disconnect_game()
	server_disconnected.emit()


func _on_connection_failed() -> void:
	connection_failed.emit()
	print("Connection failed")
	peer = null
	multiplayer.multiplayer_peer = null
