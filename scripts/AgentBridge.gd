extends SceneTree
## One authenticated JSON request and one JSON response per loopback connection.

const MAX_LINE_BYTES := 4096
const MAX_CLIENTS := 16
const REQUEST_TIMEOUT_MS := 2000
const ACTION_DELAY_MS := 450
const DECISION_CLOCK_MARGIN_MS := 150

var listener := TCPServer.new()
var clients: Array[Dictionary] = []
var game: Node
var rules: Node
var token := ""
var revision := 0
var acted_revision := -1
var pending_action := {}


func _initialize() -> void:
	call_deferred("_start")


func _start() -> void:
	token = OS.get_environment("MAHJONG_AGENT_TOKEN")
	var args := OS.get_cmdline_user_args()
	if token.length() < 16 or args.size() != 1 or not args[0].is_valid_int():
		printerr("Set MAHJONG_AGENT_TOKEN (16+ characters) and pass a loopback port after --.")
		quit(2)
		return
	var port := args[0].to_int()
	if port < 1 or port > 65535 or listener.listen(port, "127.0.0.1") != OK:
		printerr("Cannot listen on the requested loopback port.")
		quit(2)
		return
	game = root.get_node("NetworkGame")
	rules = root.get_node("MahjongRules")
	game.local_stats_enabled = false
	game.local_agent_client = true
	game.local_device_id = "agent-" + Crypto.new().generate_random_bytes(16).hex_encode()
	game.state_changed.connect(_advance_revision)
	game.lobby_changed.connect(_advance_revision)
	process_frame.connect(_poll)


func _advance_revision() -> void:
	revision += 1


func _poll() -> void:
	var now := Time.get_ticks_msec()
	_forward_pending_action(now)
	while clients.size() < MAX_CLIENTS and listener.is_connection_available():
		var peer := listener.take_connection()
		if peer == null:
			break
		clients.append({"peer": peer, "data": PackedByteArray(), "expires": now + REQUEST_TIMEOUT_MS})
	for index in range(clients.size() - 1, -1, -1):
		var client := clients[index]
		var peer: StreamPeerTCP = client.peer
		peer.poll()
		if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED or now >= client.expires:
			peer.disconnect_from_host()
			clients.remove_at(index)
			continue
		var size := mini(peer.get_available_bytes(), MAX_LINE_BYTES + 1 - client.data.size())
		if size == 0:
			continue
		var received := peer.get_data(size)
		if received[0] != OK:
			peer.disconnect_from_host()
			clients.remove_at(index)
			continue
		var buffer: PackedByteArray = client.data
		buffer.append_array(received[1])
		client.data = buffer
		var newline := buffer.find(10)
		if newline >= 0 or buffer.size() > MAX_LINE_BYTES:
			var answer := _error("request_too_large")
			if newline >= 0 and newline <= MAX_LINE_BYTES:
				var json := JSON.new()
				answer = _error("invalid_request")
				if json.parse(buffer.slice(0, newline).get_string_from_utf8()) == OK:
					answer = _dispatch(json.data)
			peer.put_data((JSON.stringify(answer) + "\n").to_utf8_buffer())
			peer.disconnect_from_host()
			clients.remove_at(index)


func _dispatch(request: Variant) -> Dictionary:
	if not request is Dictionary:
		return _error("invalid_request")
	if request.get("token") != token:
		return _error("unauthorized")
	match request.get("op"):
		"join":
			var host: Variant = request.get("host")
			var name: Variant = request.get("name", "Agent")
			var port: Variant = request.get("port", 42424)
			if not host is String or host.strip_edges().is_empty() or host.length() > 253 \
				or not name is String or name.length() > 64 or not _is_integer(port, 1, 65535):
				return _error("invalid_join")
			if game.is_network_active() or game.is_reconnecting():
				return _error("already_connected")
			return {"ok": true} if game.join_game(host, int(port), name) else _error("join_failed")
		"leave":
			pending_action.clear()
			game.close_connection()
			return {"ok": true}
		"observe":
			return {"ok": true, "state": _observe()}
		"act":
			if not _is_integer(request.get("revision"), 0, revision) or int(request.revision) != revision:
				return _error("stale_revision")
			if acted_revision == revision or not pending_action.is_empty():
				return _error("action_pending")
			var action: Variant = request.get("action")
			if not action is String:
				return _error("invalid_action")
			for option in _action_options():
				if option.id == action:
					_queue_action(option)
					return {"ok": true}
			return _error("action_unavailable")
	return _error("unknown_operation")


func _decision_key() -> Array:
	var state: Dictionary = game.game_state
	return [state.get("stats_match_id", ""), state.get("hand_serial", -1),
		state.get("decision_clock", {}).get("generation", -1), game.get_my_seat()]


func _queue_action(option: Dictionary) -> void:
	var delay := ACTION_DELAY_MS
	var seat: int = game.get_my_seat()
	var clocks: Array = game.visible_decision_times()
	if seat >= 0 and seat < clocks.size() and clocks[seat].active:
		var clock: Dictionary = clocks[seat]
		delay = clampi(clock.free_ms + clock.reserve_ms - DECISION_CLOCK_MARGIN_MS, 0, delay)
	pending_action = {
		"key": _decision_key(), "due": Time.get_ticks_msec() + delay,
		"id": option.id, "tile": option.get("tile"), "tiles": option.get("tiles")
	}
	acted_revision = revision


func _forward_pending_action(now: int) -> void:
	if pending_action.is_empty():
		return
	if game.is_reconnecting() or pending_action.key != _decision_key():
		pending_action.clear()
		return
	if now < pending_action.due:
		return
	var selected := pending_action
	pending_action = {}
	for option in _action_options():
		if option.id == selected.id and option.get("tile") == selected.tile and option.get("tiles") == selected.tiles:
			acted_revision = revision
			option.send.call()
			return
	acted_revision = -1


func _is_integer(value: Variant, minimum: int, maximum: int) -> bool:
	return (value is float or value is int) and value >= minimum and value <= maximum and value == floor(value)


func _error(code: String) -> Dictionary:
	return {"ok": false, "error": code}


func _action_options() -> Array[Dictionary]:
	var options: Array[Dictionary] = []
	var state: Dictionary = game.game_state
	if game.is_reconnecting() or game.get_my_seat() < 0 \
		or not state.has("player_states") or state.get("hand_complete", false):
		return options
	var hand: Dictionary = game.my_state()
	if game.is_my_turn():
		for index in range(hand.closed.size()):
			if game.can_discard_tile_index(index):
				options.append({"id": "discard:%d" % index, "tile": rules.tile_name(hand.closed[index]),
					"send": game.request_discard.bind(index)})
		if game.can_tsumo():
			options.append({"id": "tsumo", "send": game.request_tsumo})
			if game.can_discard_tile_index(-1):
				options.append({"id": "discard:drawn", "tile": rules.tile_name(hand.drawn_tile),
					"send": game.request_discard.bind(-1)})
		if game.can_riichi():
			options.append({"id": "riichi", "send": game.request_riichi})
		if game.can_kyuushu_kyuuhai():
			options.append({"id": "kyuushu", "send": game.request_kyuushu_kyuuhai})
		for tile in game.my_concealed_kan_tiles():
			var code: String = rules.tile_name(tile)
			options.append({"id": "ankan:" + code, "tile": code, "send": game.request_concealed_kan.bind(tile)})
		for tile in game.my_added_kan_tiles():
			var code: String = rules.tile_name(tile)
			options.append({"id": "kakan:" + code, "tile": code, "send": game.request_added_kan.bind(tile)})
	else:
		var claims: Dictionary = game.claim_context_for_me()
		if claims.available:
			options.append({"id": "pass", "send": game.request_pass_claim})
		if claims.ron:
			options.append({"id": "ron", "send": game.request_ron})
		if claims.pon:
			options.append({"id": "pon", "send": game.request_pon})
		if claims.kan:
			options.append({"id": "daiminkan", "send": game.request_open_kan})
		for index in range(claims.chi.size()):
			options.append({"id": "chi:%d" % index, "tiles": _tile_codes(claims.chi[index]),
				"send": game.request_chi.bind(index)})
	return options


func _observe() -> Dictionary:
	var seat: int = game.get_my_seat()
	var state: Dictionary = game.game_state
	var response := {"revision": revision, "seat": seat, "actions": []}
	if game.is_reconnecting():
		response.seat = -1
		response.status = "reconnecting"
		return response
	if not game.is_local_player_registered():
		response.status = "joining" if game.is_network_active() else (
			"join_failed" if not game.last_error.is_empty() else "offline")
		return response
	if not state.has("player_states"):
		response.status = "lobby"
		return response
	response.status = "finished" if state.get("game_over", false) else (
		"settlement" if state.get("hand_complete", false) else ("spectating" if seat < 0 else "playing"))
	if seat >= 0:
		var hand: Dictionary = game.my_state()
		response.hand = {
			"closed": _tile_codes(hand.closed),
			"drawn": rules.tile_name(hand.drawn_tile) if hand.drawn_tile >= 0 else null,
			"melds": _meld_views(hand.melds + hand.concealed_kans, true),
			"riichi": hand.riichi, "riichi_pending": hand.riichi_pending
		}
	response.rivers = state.discards.map(_tile_codes)
	response.riichi = state.player_states.map(func(player): return player.riichi)
	response.discard_history = state.get("discard_history", []).map(_discard_view)
	response.melds = state.player_states.map(
		func(player): return _meld_views(player.melds + player.concealed_kans))
	response.latest_river_seat = state.get("river_highlight_seat", -1)
	response.dora_indicators = _tile_codes(state.get("dora_indicators", []))
	if state.get("show_ura_indicators", false):
		response.ura_indicators = _tile_codes(state.get("ura_indicators", []))
	response.points = state.scores
	response.round = {
		"label": game.displayed_round_label(), "hand_serial": state.hand_serial,
		"dealer": game.displayed_dealer_seat(), "turn": state.get("turn_seat", -1),
		"honba": state.get("hand_start", {}).get("honba", state.honba),
		"riichi_sticks": state.riichi_sticks,
		"tiles_remaining": state.get("wall", []).size()
	}
	response.decision_clock = _decision_clock_view(state, seat)
	if state.has("rules"):
		response.rules = _public_rules(state.rules)
	if state.get("hand_complete", false):
		response.settlement = _settlement(state)
	if acted_revision != revision and pending_action.is_empty():
		for option in _action_options():
			option.erase("send")
			response.actions.append(option)
	return response


func _decision_clock_view(state: Dictionary, viewer_seat: int) -> Dictionary:
	var clocks: Array = game.visible_decision_times()
	return {
		"generation": state.get("decision_clock", {}).get("generation", -1),
		"turn": _active_clock(clocks, state.get("turn_seat", -1)),
		"own": _active_clock(clocks, viewer_seat)
	}


func _active_clock(clocks: Array, seat: int) -> Variant:
	if seat < 0 or seat >= clocks.size() or not clocks[seat].active:
		return null
	return {"seat": seat, "free_ms": clocks[seat].free_ms, "reserve_ms": clocks[seat].reserve_ms}


func _public_rules(active_rules: Dictionary) -> Dictionary:
	var enabled: Array[String] = []
	var disabled: Array[String] = []
	var allowed: Dictionary = active_rules.get("allowed_yaku", {})
	for yaku in rules.selectable_yaku_names():
		if allowed.get(yaku, true):
			enabled.append(yaku)
		else:
			disabled.append(yaku)
	return {
		"han_constraint": active_rules.get("han_constraint", "1"),
		"enabled_yaku": enabled,
		"disabled_yaku": disabled,
		"game_length": active_rules.get("game_length", "tonpuu"),
		"final_dealer_stop": active_rules.get("final_dealer_stop", true)
	}


func _tile_codes(tiles: Array) -> Array:
	return tiles.map(func(tile): return rules.tile_name(tile) if tile >= 0 else null)


func _discard_view(discard: Dictionary) -> Dictionary:
	return {"id": discard.id, "seat": discard.seat, "tile": rules.tile_name(discard.tile),
		"from_draw": discard.from_draw, "riichi_declaration": discard.get("riichi_declaration", false),
		"riichi_cancelled": discard.get("riichi_cancelled", false)}


func _meld_views(melds: Array, show_own_concealed := false) -> Array:
	var result: Array = []
	for meld in melds:
		var tiles := _tile_codes(meld.tiles)
		var concealed: bool = meld.type == "concealed_kan"
		if concealed and not show_own_concealed and not tiles.is_empty():
			tiles[0] = null
			tiles[-1] = null
		var called: int = meld.get("called_tile", -1)
		result.append({
			"type": meld.type, "tiles": tiles,
			"from_seat": null if concealed else meld.get("from"),
			"called_tile": rules.tile_name(called) if called >= 0 else null,
			"discard_id": meld.get("discard_id")
		})
	return result


func _settlement(state: Dictionary) -> Dictionary:
	var scores := {}
	var win_scores: Dictionary = state.get("win_scores", {})
	for seat in win_scores:
		var score: Dictionary = win_scores[seat]
		scores[seat] = _pick(score, ["han", "fu", "yakuman", "dora_han", "payments", "base_payments"])
		scores[seat].yaku = score.get("yaku", []).map(func(entry): return _pick(entry, ["name", "han", "yakuman"]))
	var ledger: Dictionary = state.get("settlement_breakdown", {})
	var payments := {}
	var wins: Dictionary = ledger.get("wins", {})
	for seat in wins:
		payments[seat] = wins[seat].map(func(entry): return _pick(entry, ["seat", "base", "honba"]))
	var result := {
		"type": state.get("win_type", "draw"), "winners": state.get("winner_seats", []),
		"loser": state.get("loser_seat", -1), "tenpai": state.get("draw_tenpai_seats", []),
		"chombo_seat": state.get("chombo_seat", -1), "scores": scores,
		"opening_points": state.get("hand_start", {}).get("scores", []),
		"win_payments": payments,
		"riichi_transfers": ledger.get("riichi", []).map(func(entry): return _pick(entry, ["seat", "amount", "kind"]))
	}
	var winning_tiles: Dictionary = state.get("winning_tiles", {})
	result.winning_tiles = {}
	for seat in result.winners:
		var key := str(seat)
		var tile: int = winning_tiles.get(key, -1)
		if tile >= 0:
			result.winning_tiles[key] = rules.tile_name(tile)
	var waits: Dictionary = state.get("draw_tenpai_waits", {})
	result.tenpai_waits = {}
	for seat in result.tenpai:
		var key := str(seat)
		if waits.has(key):
			result.tenpai_waits[key] = _tile_codes(waits[key])
	if result.type == "draw":
		result.reason = state.get("hand_result_reason", "")
	if state.get("game_over", false):
		result.standings = game.final_seat_order(state.scores)
	return result


func _pick(source: Dictionary, keys: Array) -> Dictionary:
	var selected := {}
	for key in keys:
		if source.has(key):
			selected[key] = source[key]
	return selected
