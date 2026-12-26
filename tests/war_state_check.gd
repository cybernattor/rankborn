extends SceneTree

## Запуск: Godot --headless --path . --script tests/war_state_check.gd
## Сохранение войны: сохранил → загрузил → совпало. Каждый новый раздел WarState
## добавляет сюда своё значение, отличное от начального.
## Сеть (закрепление стороны при переподключении): два процесса с -- host и -- client.

const War := preload("res://scripts/war/war_state.gd")
const SAVE_PATH := "user://war_state_check.json"
const PORT := 17001

var _failed: bool = false


func _init() -> void:
	_run.call_deferred()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if not args.is_empty() and args[0] in ["host", "client"]:
		await _check_rejoin(args[0])
		return
	var war := War.new()
	war.war_number = 3
	war.stocks[1].clips = 7
	_check(war.assign_side("abc", 1) == 1 and war.assign_side("abc", 0) == 1, "Сторона не закрепляется")
	_check(war.assign_side("", 0) == 0 and war.sides.size() == 1, "Безымянный игрок запомнен")
	_check(war.take_clips(1, 5) == 5 and war.stocks[1].clips == 2, "Склад не списывает")
	_check(war.take_clips(1, 5) == 2 and war.take_clips(1, 1) == 0 and war.stocks[1].clips == 0, "Склад уходит в минус")
	war.stocks[1].clips = 7
	# Через настоящий файл: так же будет писать и читать хост.
	var file := FileAccess.open(SAVE_PATH, FileAccess.WRITE)
	file.store_string(war.to_json())
	file.close()
	var loaded := War.from_json(FileAccess.get_file_as_string(SAVE_PATH))
	DirAccess.remove_absolute(SAVE_PATH)
	_check(loaded != null, "Сохранение не читается")
	if loaded:
		_check(loaded.war_number == 3, "Номер войны потерян")
		_check(loaded.stocks[0].clips == War.START_CLIPS and loaded.stocks[1].clips == 7, "Склады потеряны")
		_check(loaded.assign_side("abc", 0) == 1, "Стороны игроков потеряны")
		_check(loaded.to_dict() == war.to_dict(), "Загруженная война не совпадает с сохранённой")

	for broken: String in ["", "{", "[]", "{}", '{"version": 999, "war_number": 1}',
			'{"version": "1", "war_number": 1}', '{"version": 1}', '{"version": 1, "war_number": 0}',
			'{"version": 1, "war_number": 1}', '{"version": 1, "war_number": 1, "stocks": [{"clips": 1}]}',
			'{"version": 1, "war_number": 1, "stocks": [{"clips": 1}, {"clips": -1}]}',
			'{"version": 1, "war_number": 1, "stocks": [{"clips": 1}, {"clips": 1}]}',
			'{"version": 1, "war_number": 1, "stocks": [{"clips": 1}, {"clips": 1}], "sides": {"a": 2}}']:
		_check(War.from_json(broken) == null, "Принято негодное сохранение: %s" % broken)

	# Войну ведёт только хост: появляется вместе с сервером и уходит вместе с ним.
	var network: Node = root.get_node("NetworkManager")
	_check(network.war == null, "Война есть до запуска сервера")
	network.host_game(7099)
	root.get_node("LanDiscovery").stop()
	_check(network.war != null and network.war.war_number == 1, "Хост не начал войну")
	_check(network.team_stock.get("clips") == War.START_CLIPS, "Хост не видит склад своей стороны")
	var granted := [0]
	network.clips_granted.connect(func(count: int) -> void: granted[0] = count)
	network.request_clips(100)
	_check(granted[0] == War.MAX_EXTRA_CLIPS and network.team_stock.clips == War.START_CLIPS - War.MAX_EXTRA_CLIPS,
			"Хосту выдано не по норме")
	network.disconnect_game()
	_check(network.war == null and network.team_stock.is_empty(), "Война пережила отключение")

	if _failed:
		quit(1)
		return
	print("PASS: состояние войны — сохранение, загрузка, отказ от негодных данных, владелец — хост")
	quit(0)


## Клиент выходит и заходит снова, уже в идущий матч. Пока его не было, меньшая сторона
## сменилась, но он должен вернуться на прежнюю.
func _check_rejoin(mode: String) -> void:
	create_timer(20.0).timeout.connect(func() -> void:
		push_error("Переподключение не проверено за 20 секунд: %s" % mode)
		quit(1))
	var network: Node = root.get_node("NetworkManager")
	var settings: Node = root.get_node("GameSettings")
	if mode == "host":
		network.host_game(PORT)
		# Без анонса: иначе тестовое лобби видно в поиске у настоящей игры.
		root.get_node("LanDiscovery").stop()
		while network.players.size() < 2:
			await process_frame
		var first: int = _other_team(network)
		_check(first == 1, "Второй игрок не на меньшей стороне")
		# Без памяти о клиенте меньшей стороной стала бы 0.
		network.players[1].team = 1
		while network.players.size() > 1:
			await process_frame
		network.start_match()
		while network.players.size() < 2:
			await process_frame
		_check(_other_team(network) == first, "После переподключения сменилась сторона")
		while network.players.size() > 1:
			await process_frame
	else:
		# Ключ из настроек у обоих процессов общий — даём клиенту свой, без сохранения.
		settings.player_key = "war-state-check-client"
		var granted := [-1]
		network.clips_granted.connect(func(count: int) -> void: granted[0] = count)
		var started := [false]
		network.match_started.connect(func() -> void: started[0] = true)
		for attempt in 2:
			network.join_game("127.0.0.1", PORT)
			while not network.players.has(root.multiplayer.get_unique_id()) or network.team_stock.is_empty():
				await process_frame
			_check(network.players[root.multiplayer.get_unique_id()].team == 1, "Клиент не на своей стороне, вход %d" % (attempt + 1))
			if attempt == 1:
				while not started[0]:
					await process_frame
			# Склад клиентской стороны: каждый вход забирает две обоймы, остаток виден клиенту.
			granted[0] = -1
			var before: int = network.team_stock.clips
			network.request_clips(100)
			while granted[0] < 0:
				await process_frame
			_check(granted[0] == War.MAX_EXTRA_CLIPS and network.team_stock.clips == before - War.MAX_EXTRA_CLIPS,
					"Клиенту выдано не по норме, вход %d" % (attempt + 1))
			await create_timer(0.3).timeout
			network.disconnect_game()
			await create_timer(0.5).timeout
	if _failed:
		quit(1)
		return
	print("PASS: переподключение %s — сторона сохраняется" % mode)
	quit(0)


func _other_team(network: Node) -> int:
	for id: int in network.players:
		if id != 1:
			return network.players[id].team
	return -1


func _check(condition: bool, message: String) -> void:
	if not condition:
		_failed = true
		push_error(message)
