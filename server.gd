extends Node2D

const COUNTRIES = "res://countries.json"
const PORT := 7583

var countries_json: Dictionary
var tcp_server: TCPServer
var peers := {}
var matches := {}
# format = "match_1700000000500": [p1_id, p2_id, p1_ready, p2_ready, answers, p1_num, p2_num]
var matchmaking_queue: Array[int] = []
var next_id := 1

func start_server() -> void:
	tcp_server = TCPServer.new()
	var err = tcp_server.listen(PORT)
	if err != OK:
		push_error("listen failed: %d" % err)
	else:
		print("Server started on port %d" % PORT)

func send_to_client(peer_id: int, type: String, args: Array = []) -> void:
	var target = peers.get(peer_id)
	if target and target.get_ready_state() == WebSocketPeer.STATE_OPEN:
		target.send_text(JSON.stringify({"type": type, "args":args}))

func load_json() -> Dictionary:
	var file = FileAccess.open(COUNTRIES, FileAccess.READ)
	var json_string = file.get_as_text()
	file.close()
	var json = JSON.new()
	json.parse(json_string)
	return json.data

func check_matchmaking() -> void:
	while not matchmaking_queue.is_empty():
		if peer_is_open(matchmaking_queue[0]):
			break
		matchmaking_queue.pop_front()
	if matchmaking_queue.size() >= 2:
		await get_tree().create_timer(2.0).timeout
		var p1 = matchmaking_queue.pop_front()
		var p2 = matchmaking_queue.pop_front()
		if not peer_is_open(p2):
			matchmaking_queue.push_front(p1)
			call_deferred("check_matchmaking")
			return
		var match_id = "match_" + str(Time.get_ticks_msec())
		print("Match found! Starting match %s between player %d and player %d" % [match_id, p1, p2])
		send_to_client(p1, "match_found", [match_id])
		send_to_client(p2, "match_found", [match_id])
		matches[match_id] = [p1, p2]

func make_code_list() -> Array:
	var codes := []
	var level := 1
	for i in range(15):
		match i:
			3, 6, 9, 12:
				level = level + randi_range(0, 1)
			4:
				level = 2
			7:
				level = 3
			10:
				level = 4
			13:
				level = 5
		var random_index := randi_range(0, countries_json["levels"][str(level)].size() - 1)
		codes.append(countries_json["levels"][str(level)][random_index])
	return codes

func setup_match(mid, p1, p2) -> void:	
	var codes := make_code_list()
	send_to_client(p1, "codes_list", [codes])
	send_to_client(p2, "codes_list", [codes])
	var answers := []
	for i in range(codes.size()):
		var code: String = codes[i]
		var entry := [countries_json["countries"][code].to_lower()]
		for alias in countries_json["aliases"].get(code, []):
			entry.append(String(alias).to_lower())
		answers.append(entry)
	matches[mid].append(answers)
	matches[mid].append(0)
	matches[mid].append(0)

func peer_is_open(id: int) -> bool:
	var ws = peers.get(id)
	return ws != null and ws.get_ready_state() == WebSocketPeer.STATE_OPEN

func is_in_match(peer_id: int) -> bool:
	for players in matches.values():
		if peer_id in players:
			return true
	return false

func _ready() -> void:
	start_server()
	countries_json = load_json()

func _process(_delta: float) -> void:
	if tcp_server == null:
		return
	while tcp_server.is_connection_available():
		var conn := tcp_server.take_connection()
		var ws := WebSocketPeer.new()
		var err := ws.accept_stream(conn)
		if err != OK:
			push_error("Error accepting stream: %d" % err)
			continue
		peers[next_id] = ws
		print(peers)
		next_id += 1
	for id in peers.keys():
		var ws: WebSocketPeer = peers[id]
		ws.poll()
		var state := ws.get_ready_state()
		if state == WebSocketPeer.STATE_OPEN:
			while ws.get_available_packet_count() > 0:
				var text := ws.get_packet().get_string_from_utf8()
				print(text)
				_handle_message(id, text)
		elif state == WebSocketPeer.STATE_CLOSED:
			print("peer %d disconnected" % id)
			peers.erase(id)
			matchmaking_queue.erase(id)
			for match_id in matches.keys():
				var players: Array = matches[match_id]
				if id in players:
					for other in players:
						if other is int and other != id:
							send_to_client(other, "opponent_left", [match_id] )
					matches.erase(match_id)

func _handle_message(peer_id: int, text: String) -> void:
	var json = JSON.parse_string(text)
	if typeof(json) != TYPE_DICTIONARY:
		return
	var type = json.get("type", "")
	var args = json.get("args", [])
	match type:
		"start_matchmaking":
			if is_in_match(peer_id):
				send_to_client(peer_id, "matchmaking_status", ["already in a match"])
				return
			if peer_id in matchmaking_queue:
				send_to_client(peer_id, "matchmaking_status", ["already searching"])
				return
			matchmaking_queue.append(peer_id)
			print("Player %d joined the matchmaking queue" % peer_id)
			send_to_client(peer_id, "matchmaking_status", ["started searching"])
			check_matchmaking()
		"cancel_matchmaking":
			if peer_id not in matchmaking_queue:
				return
			matchmaking_queue.erase(peer_id)
			print("Player %d left the matchmaking queue" % peer_id)
			send_to_client(peer_id, "matchmaking_status", ["cancelled searching"])
		"match_ready":
			var p1 := 0
			var p2 := 0
			var mid := ""
			for match_id in matches:
				var players: Array = matches[match_id]
				if players[0] == peer_id or players[1] == peer_id:
					mid = match_id
					p1 = players[0]
					p2 = players[1]
					if peer_id == players[0]:
						while matches[mid].size() < 3:
							matches[mid].append("false")
						matches[mid][2] = "true"
					else:
						while matches[mid].size() < 4:
							matches[mid].append("false")
						matches[mid][3] = "true"
			if mid != "" and matches[mid].size() >= 4 and matches[mid][2] == "true" and matches[mid][3] == "true":
				setup_match(mid, p1, p2)
		"check_answer":
			var p := 0
			var p_num := 0
			var mid := ""
			for match_id in matches:
				var players: Array = matches[match_id]
				if players[0] == peer_id:
					mid = match_id
					p = players[0]
					p_num = 1
					break
				if players[1] == peer_id:
					mid = match_id
					p = players[1]
					p_num = 2
					break
			if mid == "":
				return
			var idx: int = args[1]
			var given: String = args[0]
			var accepted: Array = matches[mid][4][idx]
			if given in accepted:
				send_to_client(p, "answer_review", ["correct"])
				matches[mid][4 + p_num] += 1
				if matches[mid][4 + p_num] >= 15:
					send_to_client(p, "answer_review", ["complete"])
				return
			send_to_client(p, "answer_review", ["wrong"])
			################### TELL OTHER PLAYER THEY LOST
		_:
			send_to_client(peer_id, "error", ["unknown type: %s" % type])

func _exit_tree() -> void:
	if tcp_server:
		tcp_server.stop()
