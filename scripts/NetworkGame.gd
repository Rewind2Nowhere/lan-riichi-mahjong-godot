extends Node

signal lobby_changed
signal state_changed
signal log_added(message: String)
signal stats_changed

const DEFAULT_PORT := 42424
const MAX_PLAYERS := 4
const MAX_REMOTE_CONNECTIONS := 12
const BOT_TURN_DELAY := 0.95
const CLAIM_WINDOW_DELAY := 0.30
const SETTLEMENT_DURATION_MS := 10000
enum BotPhase { IDLE, CLAIM, TURN }
enum Decision { NONE, CLAIM, DISCARD }
const RECONNECT_FIRST_DELAY := 0.5
const RECONNECT_MAX_DELAY := 5.0
const RECONNECT_ATTEMPT_TIMEOUT := 8.0
const STATS_PATH := "user://play_stats.cfg"
const PROFILE_PATH := "user://profile.cfg"
const SELECTABLE_YAKU_NAMES = preload("res://scripts/MahjongRules.gd").SELECTABLE_YAKU


var player_name := "Player"
var local_device_id := ""
var local_stats_enabled := true
var local_agent_client := false
var players := {}
var game_state := {}
var disconnected_spectators := {}
var spectator_table_state := {}
var last_error := ""
var pending_rules := _default_rules()
var recorded_stat_hands := {}
var recorded_stat_matches := {}
var pending_stat_events := {}
var sent_state_by_peer := {}
var sent_snapshot_epoch := {}
var next_snapshot_epoch := 0
var received_snapshot_epoch := 0
var join_address := ""
var join_port := 0
var resume_match_id := ""
var resume_seat := -1
var reconnecting := false
var reconnect_delay := RECONNECT_FIRST_DELAY
var reconnect_timer: Timer
var bot_strategy := preload("res://scripts/MahjongBot.gd").new()
var bot_timer: Timer
var bot_phase := BotPhase.IDLE
var bot_turn_seat := -1
var bot_ready_at_ms := 0
var decision_timer: Timer
var decision_generation := 0
var decision_clocks: Array[Dictionary] = []
var clock_observed_at_ms := 0
var settlement_timer: Timer
var settlement_deadline_ms := 0
var settlement_observed_at_ms := 0


func _ready() -> void:
	local_device_id = _load_or_create_device_id()
	multiplayer.multiplayer_peer = null
	# Clients talk to the host, which already publishes the room roster.
	if multiplayer is SceneMultiplayer:
		multiplayer.server_relay = false
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connected_to_server.connect(_on_connected_to_server)
	multiplayer.connection_failed.connect(_on_connection_failed)
	multiplayer.server_disconnected.connect(_on_server_disconnected)
	reconnect_timer = Timer.new()
	reconnect_timer.one_shot = true
	add_child(reconnect_timer)
	reconnect_timer.timeout.connect(_on_reconnect_timer)
	bot_timer = Timer.new()
	bot_timer.one_shot = true
	bot_timer.ignore_time_scale = true
	add_child(bot_timer)
	bot_timer.timeout.connect(_on_bot_timer)
	decision_timer = Timer.new()
	decision_timer.one_shot = true
	decision_timer.ignore_time_scale = true
	add_child(decision_timer)
	decision_timer.timeout.connect(_expire_decision_clocks)
	settlement_timer = Timer.new()
	settlement_timer.one_shot = true
	settlement_timer.ignore_time_scale = true
	add_child(settlement_timer)
	settlement_timer.timeout.connect(_advance_after_settlement)
	_reset_lobby()


func device_id() -> String:
	if local_device_id.is_empty():
		local_device_id = _load_or_create_device_id()
	return local_device_id


func _load_or_create_device_id() -> String:
	var config := ConfigFile.new()
	config.load(PROFILE_PATH)
	var saved := str(config.get_value("profile", "device_id", "")).strip_edges()
	if not saved.is_empty():
		return saved
	var detected := OS.get_environment("COMPUTERNAME").strip_edges()
	if detected.is_empty():
		detected = OS.get_environment("HOSTNAME").strip_edges()
	if detected.is_empty():
		var rng := RandomNumberGenerator.new()
		rng.randomize()
		detected = "DEVICE-%d-%d" % [Time.get_unix_time_from_system(), rng.randi()]
	config.set_value("profile", "device_id", detected)
	config.save(PROFILE_PATH)
	return detected


func host_game(name: String, port: int = DEFAULT_PORT) -> bool:
	close_connection()
	player_name = name.strip_edges()
	if player_name.is_empty():
		player_name = "Host"
	if not _udp_port_is_available(port):
		last_error = "Host failed. Port %d is already in use." % port
		return false
	var peer := ENetMultiplayerPeer.new()
	var error := peer.create_server(port, MAX_REMOTE_CONNECTIONS)
	if error != OK:
		last_error = "Host failed. Port %d may be busy." % port
		return false
	peer.get_host().compress(ENetConnection.COMPRESS_FASTLZ)
	multiplayer.multiplayer_peer = peer
	_reset_lobby()
	players[1] = {"name": player_name, "seat": -1, "human": true, "m_rating": current_m_rating(), "device_id": device_id()}
	_emit_log("Room created on port %d." % port)
	lobby_changed.emit()
	return true


func join_game(address: String, port: int, name: String) -> bool:
	close_connection()
	player_name = name.strip_edges()
	if player_name.is_empty():
		player_name = "Guest"
	join_address = address.strip_edges()
	if join_address.is_empty():
		join_address = "localhost"
	join_port = port
	return _connect_client()


func _connect_client() -> bool:
	var peer := ENetMultiplayerPeer.new()
	var error := peer.create_client(join_address, join_port)
	if error != OK:
		last_error = "Join failed. Check %s:%d." % [join_address, join_port]
		return false
	peer.get_host().compress(ENetConnection.COMPRESS_FASTLZ)
	multiplayer.multiplayer_peer = peer
	_emit_log("Connecting to %s:%d..." % [join_address, join_port], false)
	return true


func _udp_port_is_available(port: int) -> bool:
	var probe := PacketPeerUDP.new()
	var error := probe.bind(port, "0.0.0.0")
	probe.close()
	return error == OK


func close_connection() -> void:
	reconnect_timer.stop()
	reconnecting = false
	reconnect_delay = RECONNECT_FIRST_DELAY
	resume_match_id = ""
	resume_seat = -1
	join_address = ""
	join_port = 0
	_clear_network_session()


func is_reconnecting() -> bool:
	return reconnecting


func _clear_network_session() -> void:
	_stop_bot_timer()
	decision_timer.stop()
	decision_clocks.clear()
	_stop_settlement_timer()
	var peer := multiplayer.multiplayer_peer
	multiplayer.multiplayer_peer = null
	if peer != null:
		peer.close()
	_reset_lobby()
	if not reconnecting:
		received_snapshot_epoch = 0
	game_state = {}
	disconnected_spectators.clear()
	spectator_table_state = {}
	pending_stat_events = {}
	lobby_changed.emit()
	state_changed.emit()


func _retry_reconnect() -> void:
	reconnecting = true
	_clear_network_session()
	last_error = "Connection lost. Retrying the same room."
	lobby_changed.emit()
	reconnect_timer.start(reconnect_delay)
	reconnect_delay = minf(RECONNECT_MAX_DELAY, reconnect_delay * 2.0)


func _on_reconnect_timer() -> void:
	if not reconnecting:
		return
	if multiplayer.multiplayer_peer != null or not _connect_client():
		_retry_reconnect()
		return
	reconnect_timer.start(RECONNECT_ATTEMPT_TIMEOUT)


func can_configure_room() -> bool:
	return is_network_active() and multiplayer.is_server() and not _match_in_progress()


func can_start_game() -> bool:
	return can_configure_room()


func assign_seat(seat: int, peer_id: int) -> bool:
	if not can_configure_room() or seat < 0 or seat >= MAX_PLAYERS:
		return false
	if peer_id != 0 and (not players.has(peer_id) or players[peer_id].get("bot", false)):
		return false
	var former_seat: int = players[peer_id].seat if peer_id != 0 else -1
	if former_seat == seat:
		return true
	if game_state.get("game_over", false):
		game_state = {}
		_remove_bots()
		_broadcast_state()
	for id in players:
		if players[id].seat == seat:
			players[id].seat = former_seat
			break
	if peer_id != 0:
		players[peer_id].seat = seat
	_broadcast_lobby()
	return true


func is_spectating() -> bool:
	return game_state.has("player_states") and is_local_player_registered() \
		and players[multiplayer.get_unique_id()].get("spectating", false)


func table_state() -> Dictionary:
	return spectator_table_state if is_spectating() and multiplayer.is_server() else game_state


func can_start_next_hand() -> bool:
	return is_network_active() \
		and multiplayer.is_server() \
		and game_state.has("started") \
		and game_state.get("hand_complete", false) \
		and not game_state.get("game_over", false)


func set_pending_rules(rules: Dictionary) -> void:
	pending_rules = _normalized_rules(rules)
	lobby_changed.emit()


func update_player_name(name: String) -> void:
	player_name = name.strip_edges()
	if player_name.is_empty():
		player_name = "Player"
	if not is_network_active() or reconnecting:
		return
	if multiplayer.is_server():
		var id := multiplayer.get_unique_id()
		if players.has(id):
			players[id].name = player_name
			players[id].m_rating = current_m_rating()
			players[id].device_id = device_id()
			_broadcast_lobby()
	else:
		server_register_player.rpc_id(1, player_name, current_m_rating(), device_id(), "", -1, local_agent_client)


func current_rules() -> Dictionary:
	if game_state.has("rules"):
		return game_state.rules
	return pending_rules


func is_network_active() -> bool:
	var peer := multiplayer.multiplayer_peer
	return peer is ENetMultiplayerPeer \
		and peer.get_connection_status() != MultiplayerPeer.CONNECTION_DISCONNECTED


func round_label() -> String:
	return _round_label(int(game_state.get("hand_number", 0)))


func displayed_round_label() -> String:
	return _round_label(int(game_state.get("hand_start", {}).get("number", game_state.get("hand_number", 0))))


func displayed_dealer_seat() -> int:
	return int(game_state.get("hand_start", {}).get("dealer", game_state.get("dealer_seat", 0)))


func final_seat_order(scores: Array) -> Array:
	var order := range(MAX_PLAYERS)
	order.sort_custom(func(a, b): return _placement_for_seat(a, scores) < _placement_for_seat(b, scores))
	return order


func start_game() -> void:
	if not can_start_game():
		return
	var active_rules: Dictionary = _normalized_rules(pending_rules)
	var human_count_at_start := _human_player_count()
	var single_player := get_my_seat() >= 0 and human_count_at_start == 1
	disconnected_spectators.clear()
	_remove_bots()
	for player in players.values():
		player.spectating = player.seat < 0
	_mark_current_humans_for_stats()
	_fill_empty_seats_with_bots()
	var match_player_ratings := _match_player_ratings()
	var match_player_devices := _match_player_devices()
	game_state = {
		"started": true,
		"test_mode": single_player,
		"stats_match_id": "%d-%d" % [Time.get_unix_time_from_system(), randi()],
		"stats_match_human_count": human_count_at_start,
		"match_player_ratings": match_player_ratings,
		"match_player_devices": match_player_devices,
		"hand_serial": 0,
		"rules": active_rules,
		"scores": _initial_scores(active_rules),
		"riichi_sticks": 0,
		"hand_number": 0,
		"dealer_seat": 0,
		"honba": 0,
		"game_over": false
	}
	_deal_new_hand("Match started. %s %d honba." % [_round_label(0), 0])
	_broadcast_lobby()
	_advance_bot_play()
	_broadcast_state()


func settlement_seconds_left() -> int:
	var elapsed := maxi(0, Time.get_ticks_msec() - settlement_observed_at_ms)
	var remaining := maxi(0, int(game_state.get("settlement_ms", 0)) - elapsed)
	return ceili(remaining / 1000.0)


func _observe_settlement_clock() -> void:
	settlement_observed_at_ms = Time.get_ticks_msec()
	var transport := multiplayer.multiplayer_peer as ENetMultiplayerPeer
	if not game_state.has("settlement_ms") or transport == null:
		return
	var host := transport.get_peer(1)
	if host != null:
		# The host stamps the remaining time when it sends the snapshot.
		settlement_observed_at_ms -= roundi(host.get_statistic(ENetPacketPeer.PEER_ROUND_TRIP_TIME) * 0.5)


func _refresh_settlement_timer() -> void:
	if not can_start_next_hand():
		_stop_settlement_timer()
		game_state.erase("settlement_ms")
		return
	var now := Time.get_ticks_msec()
	if settlement_deadline_ms == 0:
		settlement_deadline_ms = now + SETTLEMENT_DURATION_MS
		settlement_timer.start(SETTLEMENT_DURATION_MS / 1000.0)
	game_state.settlement_ms = maxi(0, settlement_deadline_ms - now)
	settlement_observed_at_ms = now


func _advance_after_settlement() -> void:
	if not can_start_next_hand():
		_stop_settlement_timer()
		return
	var remaining := settlement_deadline_ms - Time.get_ticks_msec()
	if remaining > 0:
		settlement_timer.start(remaining / 1000.0)
	else:
		start_next_hand()


func _stop_settlement_timer() -> void:
	settlement_timer.stop()
	settlement_deadline_ms = 0


func start_next_hand() -> void:
	if not can_start_next_hand():
		return
	_deal_new_hand("%s %d honba starts." % [_round_label(game_state.get("hand_number", 0)), game_state.get("honba", 0)])
	_advance_bot_play()
	_broadcast_state()


func _deal_new_hand(message: String) -> void:
	_stop_bot_timer()
	_stop_settlement_timer()
	game_state.erase("settlement_ms")
	var active_rules: Dictionary = _normalized_rules(game_state.get("rules", pending_rules))
	decision_timer.stop()
	decision_generation = 0
	decision_clocks.clear()
	game_state.erase("decision_clock")
	for seat in range(MAX_PLAYERS):
		decision_clocks.append({
			"generation": -1, "kind": Decision.NONE, "started_ms": 0,
			"reserve_ms": int(active_rules.reserve_seconds) * 1000
		})
	game_state.erase("discard_event")
	game_state.discard_history = []
	game_state.discard_slots = [-1.0, -1.0, -1.0, -1.0]
	game_state.hand_serial = int(game_state.get("hand_serial", 0)) + 1
	game_state.hand_start = {
		"number": int(game_state.get("hand_number", 0)),
		"dealer": int(game_state.get("dealer_seat", 0)),
		"honba": int(game_state.get("honba", 0)),
		"scores": game_state.scores.duplicate(),
		"players": range(MAX_PLAYERS).map(get_seat_display_name)
	}
	game_state.erase("hand_result_reason")
	game_state.erase("settlement_breakdown")
	game_state.river_highlight_seat = -1
	var wall: Array = MahjongRules.make_wall(0, int(active_rules.red_five_count))
	var wall_parts: Dictionary = _split_dead_wall(wall)
	var states: Array = []
	var discards: Array = [[], [], [], []]
	var all_discards: Array = [[], [], [], []]
	for seat in range(MAX_PLAYERS):
		states.append(_new_player_state())
	var dealer: int = int(game_state.get("dealer_seat", 0))
	for _round in range(13):
		for seat in range(MAX_PLAYERS):
			states[seat].closed.append(wall_parts.wall.pop_back())
	for seat in range(MAX_PLAYERS):
		states[seat].closed = MahjongRules.sorted_tiles(states[seat].closed)
	states[dealer].drawn_tile = wall_parts.wall.pop_back()
	states[dealer].draw_count = 1

	game_state.player_states = states
	game_state.discards = discards
	game_state.all_discards = all_discards
	game_state.wall = wall_parts.wall
	game_state.rinshan_tiles = wall_parts.rinshan_tiles
	game_state.dead_wall_fill = []
	game_state.dora_indicator_pool = wall_parts.dora_indicator_pool
	game_state.ura_indicator_pool = wall_parts.ura_indicator_pool
	game_state.kan_count = 0
	game_state.kan_declared_count = 0
	game_state.kan_owners = []
	game_state.turn_seat = dealer
	game_state.riichi_declaration_discard = false
	game_state.last_discard = -1
	game_state.last_discard_seat = -1
	game_state.claim_passes = []
	game_state.ron_claims = []
	game_state.pending_open_kan = {}
	game_state.pending_pon = {}
	game_state.pending_chi = {}
	game_state.discard_claimed = [false, false, false, false]
	game_state.pending_added_kan = {}
	game_state.robbed_kan = false
	game_state.rinshan_winner_pending = -1
	game_state.first_turn_uninterrupted = true
	game_state.pending_kan_dora_reveal = 0
	game_state.dora_indicators = [wall_parts.dora_indicator_pool[0]]
	game_state.ura_indicators = [wall_parts.ura_indicator_pool[0]]
	game_state.winner_seat = -1
	game_state.loser_seat = -1
	game_state.hand_complete = false
	game_state.erase("score")
	game_state.erase("win_type")
	game_state.erase("chombo_seat")
	game_state.erase("chombo_win_type")
	game_state.erase("ron_chombo_claims")
	game_state.erase("winner_seats")
	game_state.erase("draw_tenpai_seats")
	game_state.erase("draw_tenpai_waits")
	game_state.erase("draw_reveal_seats")
	game_state.erase("kyuushu_reveal_seats")
	game_state.erase("ron_display_seats")
	game_state.erase("show_win_indicators")
	game_state.erase("show_ura_indicators")
	game_state.erase("win_scores")
	game_state.message = "%s Dealer: %s." % [message, MahjongRules.SEAT_NAMES[dealer]]


func request_discard(tile_index: int) -> void:
	if multiplayer.is_server():
		_handle_discard(multiplayer.get_unique_id(), tile_index)
	else:
		server_request_discard.rpc_id(1, tile_index)


func request_tsumo() -> void:
	if multiplayer.is_server():
		_handle_tsumo(multiplayer.get_unique_id())
	else:
		server_request_tsumo.rpc_id(1)


func request_chi(option_index: int) -> void:
	if multiplayer.is_server():
		_handle_chi(multiplayer.get_unique_id(), option_index)
	else:
		server_request_chi.rpc_id(1, option_index)


func request_pon() -> void:
	if multiplayer.is_server():
		_handle_pon(multiplayer.get_unique_id())
	else:
		server_request_pon.rpc_id(1)


func request_open_kan() -> void:
	if multiplayer.is_server():
		_handle_open_kan(multiplayer.get_unique_id())
	else:
		server_request_open_kan.rpc_id(1)


func request_concealed_kan(tile: int) -> void:
	if multiplayer.is_server():
		_handle_concealed_kan(multiplayer.get_unique_id(), tile)
	else:
		server_request_concealed_kan.rpc_id(1, tile)


func request_added_kan(tile: int) -> void:
	if multiplayer.is_server():
		_handle_added_kan(multiplayer.get_unique_id(), tile)
	else:
		server_request_added_kan.rpc_id(1, tile)


func request_pass_claim() -> void:
	if multiplayer.is_server():
		_handle_pass_claim(multiplayer.get_unique_id())
	else:
		server_request_pass_claim.rpc_id(1)


func request_ron() -> void:
	if multiplayer.is_server():
		_handle_ron(multiplayer.get_unique_id())
	else:
		server_request_ron.rpc_id(1)


func request_riichi() -> void:
	if multiplayer.is_server():
		_handle_riichi(multiplayer.get_unique_id())
	else:
		server_request_riichi.rpc_id(1)


func request_kyuushu_kyuuhai() -> void:
	if multiplayer.is_server():
		_handle_kyuushu_kyuuhai(multiplayer.get_unique_id())
	else:
		server_request_kyuushu_kyuuhai.rpc_id(1)


func send_chat(message: String) -> void:
	var text := message.strip_edges()
	if text.is_empty():
		return
	if not is_network_active():
		_emit_log("Join or host a room before chatting.")
		return
	if multiplayer.is_server():
		_broadcast_chat(multiplayer.get_unique_id(), text)
	else:
		server_receive_chat.rpc_id(1, text)


func is_local_player_registered() -> bool:
	return is_network_active() and players.has(multiplayer.get_unique_id())


func get_my_seat() -> int:
	return players[multiplayer.get_unique_id()].seat if is_local_player_registered() else -1


func get_seat_name(seat: int) -> String:
	for id in players:
		if players[id].seat == seat:
			var display := str(players[id].name)
			if bool(players[id].get("disconnected", false)):
				display += " (bot)"
			display += "  MR %d" % int(players[id].get("m_rating", 0))
			return display
	return "Empty"


func get_seat_display_name(seat: int) -> String:
	for id in players:
		if int(players[id].seat) == seat:
			if bool(players[id].get("disconnected", false)):
				return "%s (bot)" % str(players[id].name)
			return "bot" if bool(players[id].get("bot", false)) else str(players[id].name)
	return ""


func is_my_turn() -> bool:
	var seat := get_my_seat()
	return seat >= 0 and game_state.get("turn_seat", -1) == seat \
		and not game_state.get("hand_complete", false) and game_state.winner_seat == -1


func can_pass_claim() -> bool:
	return claim_context_for_me().available


func can_ron() -> bool:
	return claim_context_for_me().ron


func my_state() -> Dictionary:
	var seat: int = get_my_seat()
	if seat == -1 or not game_state.has("player_states"):
		return _new_player_state()
	return game_state.player_states[seat]


func can_tsumo() -> bool:
	return is_my_turn() and my_state().get("drawn_tile", -1) != -1


func can_discard_tile_index(tile_index: int) -> bool:
	if not is_my_turn():
		return false
	var state: Dictionary = my_state()
	if state.get("riichi", false) and not state.get("riichi_pending", false):
		return tile_index == -1 and state.get("drawn_tile", -1) != -1
	return not _discard_violates_kuikae(state, tile_index)


func can_riichi() -> bool:
	if not is_my_turn():
		return false
	var seat: int = get_my_seat()
	if _riichi_requires_1000() and int(game_state.get("scores", [0, 0, 0, 0])[seat]) < 1000:
		return false
	var state: Dictionary = my_state()
	return MahjongRules.is_menzen(state) and not state.get("riichi", false) and not state.get("riichi_pending", false)


func can_kyuushu_kyuuhai() -> bool:
	if not is_my_turn() or not bool(current_rules().get("abort_kyuushu_kyuuhai", false)):
		return false
	if not game_state.get("first_turn_uninterrupted", false):
		return false
	var state: Dictionary = my_state()
	if int(state.get("draw_count", 0)) != 1 or not state.get("melds", []).is_empty():
		return false
	var terminals := {}
	for tile in MahjongRules.state_closed_tiles(state):
		var base: int = MahjongRules.base_tile(tile)
		if base >= 27 or base % 9 == 0 or base % 9 == 8:
			terminals[base] = true
	return terminals.size() >= 9


func claim_context_for_me() -> Dictionary:
	return _claim_options(get_my_seat())


func _claim_options(seat: int) -> Dictionary:
	var claims := {"chi": [], "pon": false, "kan": false, "ron": false, "available": false}
	if not _can_seat_claim(seat):
		return claims
	var state: Dictionary = game_state.player_states[seat]
	var discard: int = game_state.last_discard
	# A wait opens the full window even if furiten or the yaku rules make ron illegal.
	claims.ron = MahjongRules.can_ron(state, discard)
	if not _only_ron_allowed() and not state.get("riichi", false):
		var closed: Array = MahjongRules.state_closed_tiles(state)
		if game_state.get("pending_chi", {}).is_empty() and seat == (game_state.last_discard_seat + 1) % MAX_PLAYERS:
			claims.chi = _chi_options_with_discard(closed, discard)
		claims.pon = _can_pon_with_discard(closed, discard)
		claims.kan = MahjongRules.can_open_kan(closed, discard) and _has_kan_capacity()
	claims.available = claims.ron or claims.pon or claims.kan or not claims.chi.is_empty()
	return claims


func my_concealed_kan_tiles() -> Array:
	if not can_tsumo() or not _has_kan_capacity():
		return []
	var state: Dictionary = my_state()
	if state.get("riichi_pending", false):
		return []
	var candidates: Array = MahjongRules.concealed_kan_tiles(MahjongRules.state_closed_tiles(my_state()))
	if not state.get("riichi", false):
		return candidates
	var allowed: Array = []
	for tile in candidates:
		if MahjongRules.same_waits_after_concealed_kan(state, tile):
			allowed.append(tile)
	return allowed


func my_added_kan_tiles() -> Array:
	if not can_tsumo() or not _has_kan_capacity():
		return []
	var state: Dictionary = my_state()
	if state.get("riichi", false):
		return []
	return MahjongRules.added_kan_tiles(state)


@rpc("any_peer", "reliable")
func server_register_player(name: String, m_rating: int = 0, remote_device_id: String = "", match_to_resume: String = "", seat_to_resume: int = -1, agent_client: bool = false) -> void:
	if not multiplayer.is_server():
		return
	var sender: int = multiplayer.get_remote_sender_id()
	name = name.strip_edges()
	if name.is_empty():
		name = "Guest"
	remote_device_id = remote_device_id.strip_edges()
	if remote_device_id.is_empty():
		remote_device_id = "peer-%d" % sender
	var reclaimed_id := 0
	var rejoin_spectator := false
	if not match_to_resume.is_empty():
		if not _match_in_progress() or match_to_resume != game_state.get("stats_match_id", ""):
			client_join_rejected.rpc_id(sender, "The match you were in has ended.", false)
			return
		if not players.has(sender):
			reclaimed_id = _disconnected_player_id_for_device(remote_device_id, seat_to_resume) if seat_to_resume >= 0 else 0
			rejoin_spectator = seat_to_resume == -1 and disconnected_spectators.has(remote_device_id)
			if reclaimed_id == 0 and not rejoin_spectator:
				var still_connected := players.values().any(func(player):
					return player.seat == seat_to_resume and player.get("device_id", "") == remote_device_id and not player.get("bot", false)
				)
				var error := "Waiting for your previous connection to close." if still_connected else "Your place is no longer reserved."
				client_join_rejected.rpc_id(sender, error, still_connected)
				return
	if players.has(sender):
		players[sender].name = name
		players[sender].bot = false
		players[sender].disconnected = false
		players[sender].m_rating = max(0, m_rating)
		players[sender].device_id = remote_device_id
	else:
		sent_state_by_peer.erase(sender)
		sent_snapshot_epoch.erase(sender)
		if reclaimed_id != 0:
			var reclaimed: Dictionary = players[reclaimed_id]
			players.erase(reclaimed_id)
			reclaimed.name = name
			reclaimed.bot = false
			reclaimed.disconnected = false
			reclaimed.human = true
			reclaimed.m_rating = max(0, m_rating)
			reclaimed.device_id = remote_device_id
			players[sender] = reclaimed
			_emit_log("%s reconnected." % name)
			_broadcast_lobby()
			_advance_bot_play()
			_broadcast_state()
			_flush_pending_stat_events(remote_device_id, sender)
			return
		if _match_in_progress() and not rejoin_spectator:
			client_join_rejected.rpc_id(sender, "A match is in progress. Join after it ends.")
			return
		if rejoin_spectator:
			agent_client = disconnected_spectators[remote_device_id]
			disconnected_spectators.erase(remote_device_id)
		else:
			_remove_bots()
		players[sender] = {"name": name, "seat": -1, "human": not rejoin_spectator, "spectating": rejoin_spectator,
			"agent_client": agent_client, "m_rating": max(0, m_rating), "device_id": remote_device_id}
	_emit_log("%s joined." % name)
	_broadcast_lobby()
	if game_state.has("started"):
		_broadcast_state()
	_flush_pending_stat_events(remote_device_id, sender)


@rpc("any_peer", "reliable")
func server_request_discard(tile_index: int) -> void:
	if multiplayer.is_server():
		_handle_discard(multiplayer.get_remote_sender_id(), tile_index)


@rpc("any_peer", "reliable")
func server_request_tsumo() -> void:
	if multiplayer.is_server():
		_handle_tsumo(multiplayer.get_remote_sender_id())


@rpc("any_peer", "reliable")
func server_request_chi(option_index: int) -> void:
	if multiplayer.is_server():
		_handle_chi(multiplayer.get_remote_sender_id(), option_index)


@rpc("any_peer", "reliable")
func server_request_pon() -> void:
	if multiplayer.is_server():
		_handle_pon(multiplayer.get_remote_sender_id())


@rpc("any_peer", "reliable")
func server_request_open_kan() -> void:
	if multiplayer.is_server():
		_handle_open_kan(multiplayer.get_remote_sender_id())


@rpc("any_peer", "reliable")
func server_request_concealed_kan(tile: int) -> void:
	if multiplayer.is_server():
		_handle_concealed_kan(multiplayer.get_remote_sender_id(), tile)


@rpc("any_peer", "reliable")
func server_request_added_kan(tile: int) -> void:
	if multiplayer.is_server():
		_handle_added_kan(multiplayer.get_remote_sender_id(), tile)


@rpc("any_peer", "reliable")
func server_request_pass_claim() -> void:
	if multiplayer.is_server():
		_handle_pass_claim(multiplayer.get_remote_sender_id())


@rpc("any_peer", "reliable")
func server_request_ron() -> void:
	if multiplayer.is_server():
		_handle_ron(multiplayer.get_remote_sender_id())


@rpc("any_peer", "reliable")
func server_request_riichi() -> void:
	if multiplayer.is_server():
		_handle_riichi(multiplayer.get_remote_sender_id())


@rpc("any_peer", "reliable")
func server_request_kyuushu_kyuuhai() -> void:
	if multiplayer.is_server():
		_handle_kyuushu_kyuuhai(multiplayer.get_remote_sender_id())


@rpc("any_peer", "reliable")
func server_receive_chat(message: String) -> void:
	if multiplayer.is_server():
		_broadcast_chat(multiplayer.get_remote_sender_id(), message)


@rpc("any_peer", "reliable")
func server_update_m_rating(m_rating: int) -> void:
	if multiplayer.is_server():
		var sender := multiplayer.get_remote_sender_id()
		if players.has(sender):
			players[sender].m_rating = max(0, m_rating)
			_broadcast_lobby()


@rpc("authority", "call_local", "reliable")
func client_receive_lobby(serialized_players: Dictionary) -> void:
	players = serialized_players
	lobby_changed.emit()


@rpc("authority", "reliable")
func client_receive_state(serialized_state: Dictionary, epoch: int) -> void:
	if epoch <= received_snapshot_epoch:
		return
	var seat := get_my_seat()
	var match_id: String = serialized_state.get("stats_match_id", "")
	if reconnecting:
		if seat != resume_seat or match_id != resume_match_id:
			_report_join_error("Your previous seat could not be restored.")
			return
		reconnect_timer.stop()
		reconnect_delay = RECONNECT_FIRST_DELAY
		reconnecting = false
		last_error = ""
		_emit_log("Reconnected. Your view has been restored.", false)
	received_snapshot_epoch = epoch
	game_state = serialized_state
	clock_observed_at_ms = Time.get_ticks_msec()
	_observe_settlement_clock()
	if is_local_player_registered() and _match_in_progress():
		resume_match_id = match_id
		resume_seat = seat
	else:
		resume_match_id = ""
		resume_seat = -1
	state_changed.emit()


@rpc("authority", "reliable")
func client_receive_state_patch(fields: Dictionary, removed: Array, seat_states: Dictionary, epoch: int) -> void:
	if reconnecting or received_snapshot_epoch == 0 or epoch != received_snapshot_epoch:
		return
	var next_state := game_state.duplicate()
	_apply_state_patch(next_state, fields, removed, seat_states)
	game_state = next_state
	if fields.has("decision_clock"):
		clock_observed_at_ms = Time.get_ticks_msec()
	if fields.has("settlement_ms"):
		_observe_settlement_clock()
	if not _match_in_progress():
		resume_match_id = ""
		resume_seat = -1
	state_changed.emit()


@rpc("authority", "reliable")
func client_join_rejected(message: String, retryable: bool = false) -> void:
	if reconnecting and retryable:
		_retry_reconnect()
	else:
		_report_join_error(message)


@rpc("authority", "reliable")
func client_log(message: String) -> void:
	_emit_formatted_log(message, false)


@rpc("authority", "reliable")
func client_apply_stat_delta(delta: Dictionary) -> void:
	_apply_stats_delta(delta)


func _handle_discard(peer_id: int, tile_index: int) -> void:
	if not _can_act(peer_id):
		return
	var seat: int = players[peer_id].seat
	if not _discard_tile_from_state(seat, tile_index):
		return
	_advance_bot_play()
	_broadcast_state()


func _handle_tsumo(peer_id: int) -> void:
	if not _can_act(peer_id):
		return
	var seat: int = players[peer_id].seat
	var state: Dictionary = game_state.player_states[seat]
	if state.get("drawn_tile", -1) == -1:
		return
	var score: Dictionary = MahjongRules.evaluate_win(state, _win_context("tsumo", seat, -1))
	if not score.legal:
		_set_chombo(seat, "false tsumo")
		_broadcast_state()
		return
	if not MahjongRules.score_meets_han_constraint(score, current_rules()):
		_set_chombo(seat, "false tsumo: hand does not meet han constraint")
		_broadcast_state()
		return
	_settle_tsumo(seat, score)
	_broadcast_state()


func _settle_tsumo(seat: int, score: Dictionary) -> void:
	var state: Dictionary = game_state.player_states[seat]
	game_state.winner_seat = seat
	game_state.win_type = "tsumo"
	game_state.score = score
	game_state.win_scores = {str(seat): score}
	game_state.winner_seats = [seat]
	game_state.show_win_indicators = true
	game_state.show_ura_indicators = bool(state.get("riichi", false)) or bool(state.get("double_riichi", false))
	_apply_win_payments(seat, score.payments, score.base_payments)
	_complete_hand_after_win(seat)
	game_state.message = "%s tsumo. %s %s" % [MahjongRules.SEAT_NAMES[seat], score.summary, _next_hand_message()]


func _handle_ron(peer_id: int) -> void:
	if not _can_claim(peer_id):
		return
	var seat: int = players[peer_id].seat
	game_state.ron_claims.append(seat)
	game_state.message = "%s declares ron. Waiting for other players to ron or pass." % MahjongRules.SEAT_NAMES[seat]
	_update_claim_window()


func _discard_tile_from_state(seat: int, tile_index: int) -> bool:
	var state: Dictionary = game_state.player_states[seat]
	if state.get("riichi", false) and not state.get("riichi_pending", false) and tile_index != -1:
		game_state.message = "Discard rejected after riichi: only the drawn tile may be discarded."
		return false
	var hand: Array = state.closed
	if tile_index != -1 and (tile_index < 0 or tile_index >= hand.size()):
		return false
	if _discard_violates_kuikae(state, tile_index):
		game_state.message = "Discard rejected by kuikae: choose a tile outside the swap-call restriction."
		return false

	# Public visual slot only. No identities of the remaining concealed tiles are sent.
	var origin_slot := float(hand.size()) + 0.65 if tile_index == -1 else float(tile_index)
	var tile: int
	if tile_index == -1:
		if state.get("drawn_tile", -1) == -1:
			return false
		tile = state.drawn_tile
		state.drawn_tile = -1
	else:
		tile = hand.pop_at(tile_index)
		if state.get("drawn_tile", -1) != -1:
			hand.append(state.drawn_tile)
			state.drawn_tile = -1
	state.closed = MahjongRules.sorted_tiles(hand)
	game_state.riichi_declaration_discard = state.get("riichi_pending", false) and MahjongRules.is_menzen(state)
	if game_state.riichi_declaration_discard:
		state.riichi_discard_index = game_state.discards[seat].size()
		_pay_riichi_stick(seat)
		state.riichi = true
		state.double_riichi = state.get("double_riichi_pending", false)
		state.double_riichi_pending = false
		state.riichi_pending = false
		state.ippatsu = true
	elif state.get("riichi", false):
		state.ippatsu = false
	game_state.discards[seat].append(tile)
	game_state.river_highlight_seat = seat
	if not game_state.has("discard_slots"):
		game_state.discard_slots = [-1.0, -1.0, -1.0, -1.0]
	game_state.discard_slots[seat] = origin_slot
	if not game_state.has("all_discards"):
		game_state.all_discards = [[], [], [], []]
	game_state.all_discards[seat].append(tile)
	decision_generation += 1
	var discard_event := {
		"id": decision_generation, "seat": seat, "tile": tile, "from_draw": tile_index == -1,
		"riichi_declaration": game_state.riichi_declaration_discard
	}
	game_state.discard_event = discard_event
	game_state.get_or_add("discard_history", []).append(discard_event)
	game_state.last_discard = tile
	game_state.last_discard_seat = seat
	game_state.claim_passes = []
	game_state.ron_claims = []
	game_state.pending_open_kan = {}
	game_state.pending_pon = {}
	game_state.pending_chi = {}
	game_state.robbed_kan = false
	game_state.pending_added_kan = {}
	state.temporary_furiten = false
	state.rinshan_draw = false
	state.kuikae_forbidden = []
	game_state.turn_seat = -1
	_reveal_pending_kan_dora_if_needed()
	game_state.message = "%s discards %s. Waiting for calls or pass." % [
		MahjongRules.SEAT_NAMES[seat],
		MahjongRules.tile_name(tile)
	]
	return true


func _handle_riichi(peer_id: int) -> void:
	if not _can_act(peer_id):
		return
	var seat: int = players[peer_id].seat
	var state: Dictionary = game_state.player_states[seat]
	if state.get("riichi", false):
		return
	if _riichi_requires_1000() and int(game_state.get("scores", [0, 0, 0, 0])[seat]) < 1000:
		game_state.message = "%s cannot declare riichi: fewer than 1000 points." % MahjongRules.SEAT_NAMES[seat]
		_broadcast_state()
		return
	if not MahjongRules.is_menzen(state):
		return
	state.riichi_pending = true
	state.double_riichi_pending = game_state.get("first_turn_uninterrupted", false) and int(state.get("draw_count", 0)) == 1
	game_state.message = "%s declares %s. Discard one tile to lock it." % [
		MahjongRules.SEAT_NAMES[seat],
		"double riichi" if state.double_riichi_pending else "riichi"
	]
	_broadcast_state()


func _handle_kyuushu_kyuuhai(peer_id: int) -> void:
	if not _can_act(peer_id) or not bool(current_rules().get("abort_kyuushu_kyuuhai", false)):
		return
	var seat: int = players[peer_id].seat
	var state: Dictionary = game_state.player_states[seat]
	if not game_state.get("first_turn_uninterrupted", false) or int(state.get("draw_count", 0)) != 1:
		return
	var terminals := {}
	for tile in MahjongRules.state_closed_tiles(state):
		var base: int = MahjongRules.base_tile(tile)
		if base >= 27 or base % 9 == 0 or base % 9 == 8:
			terminals[base] = true
	if terminals.size() < 9:
		return
	game_state.draw_reveal_seats = [seat]
	_set_abortive_draw_result("%s abortive draw: kyuushu kyuuhai" % MahjongRules.SEAT_NAMES[seat])
	_broadcast_state()


func _handle_chi(peer_id: int, option_index: int) -> void:
	if not _can_claim(peer_id) or _only_ron_allowed() or not game_state.pending_chi.is_empty():
		return
	var seat: int = players[peer_id].seat
	var state: Dictionary = game_state.player_states[seat]
	if state.get("riichi", false) or seat != (game_state.last_discard_seat + 1) % MAX_PLAYERS:
		return
	var options: Array = _chi_options_with_discard(MahjongRules.state_closed_tiles(state), game_state.last_discard)
	if option_index < 0 or option_index >= options.size():
		return
	game_state.pending_chi = {"seat": seat, "option": options[option_index]}
	_record_claim_pass(seat)
	game_state.message = "%s declares chi. Waiting for pon/kan/ron or pass." % MahjongRules.SEAT_NAMES[seat]
	_update_claim_window()


func _handle_pon(peer_id: int) -> void:
	if not _can_claim(peer_id) or _only_ron_allowed():
		return
	var seat: int = players[peer_id].seat
	var state: Dictionary = game_state.player_states[seat]
	var tile: int = game_state.last_discard
	if state.get("riichi", false) or not _can_pon_with_discard(MahjongRules.state_closed_tiles(state), tile):
		return
	game_state.pending_pon = {"seat": seat, "tile": tile}
	_record_claim_pass(seat)
	game_state.message = "%s declares pon. Waiting for ron or pass." % MahjongRules.SEAT_NAMES[seat]
	_update_claim_window()


func _handle_open_kan(peer_id: int) -> void:
	if not _can_claim(peer_id) or _only_ron_allowed():
		return
	var seat: int = players[peer_id].seat
	var state: Dictionary = game_state.player_states[seat]
	var tile: int = game_state.last_discard
	if state.get("riichi", false) or not MahjongRules.can_open_kan(MahjongRules.state_closed_tiles(state), tile):
		return
	if not _can_kan_now():
		return
	game_state.pending_open_kan = {"seat": seat, "tile": tile}
	_record_claim_pass(seat)
	game_state.message = "%s declares open kan %s. Waiting for ron or pass." % [
		MahjongRules.SEAT_NAMES[seat],
		MahjongRules.tile_name(tile)
	]
	_update_claim_window()


func _handle_pass_claim(peer_id: int) -> void:
	if not _can_claim(peer_id):
		return
	_record_claim_pass(int(players[peer_id].seat))
	game_state.message = "Waiting for calls, ron, or pass. Passes: %d/3 Ron: %d." % [game_state.claim_passes.size(), game_state.ron_claims.size()]
	_update_claim_window()


func _record_claim_pass(seat: int) -> void:
	_mark_furiten_on_pass(seat)
	game_state.claim_passes.append(seat)


func _only_ron_allowed() -> bool:
	return game_state.get("robbed_kan", false) \
		or game_state.get("wall", []).is_empty() \
		or not game_state.get("pending_pon", {}).is_empty() \
		or not game_state.get("pending_open_kan", {}).is_empty() \
		or not game_state.get("ron_claims", []).is_empty()


func _update_claim_window() -> void:
	if _all_claims_resolved():
		_resolve_claim_window()
	_advance_bot_play()
	_broadcast_state()


func _resolve_claim_window() -> void:
	if not game_state.ron_claims.is_empty():
		_resolve_ron_claims()
	elif game_state.get("robbed_kan", false):
		_finalize_added_kan_after_pass()
	elif not game_state.pending_open_kan.is_empty():
		_finalize_open_kan_after_pass()
	elif not game_state.pending_pon.is_empty():
		var pending: Dictionary = game_state.pending_pon
		var tile: int = pending.tile
		_apply_claim(int(pending.seat), "pon", [tile, tile, tile])
	elif not game_state.pending_chi.is_empty():
		var pending: Dictionary = game_state.pending_chi
		_apply_claim(int(pending.seat), "chi", pending.option)
	elif not _check_passed_discard_abortive_draws():
		_advance_after_discard(game_state.last_discard_seat, game_state.last_discard)


func _handle_concealed_kan(peer_id: int, tile: int) -> void:
	if not _can_act(peer_id):
		return
	var seat: int = players[peer_id].seat
	var state: Dictionary = game_state.player_states[seat]
	if state.get("drawn_tile", -1) == -1:
		return
	if state.get("riichi_pending", false):
		game_state.message = "Concealed kan rejected: discard to lock riichi first."
		_broadcast_state()
		return
	if not MahjongRules.concealed_kan_tiles(MahjongRules.state_closed_tiles(game_state.player_states[seat])).has(tile):
		return
	if state.get("riichi", false) and not MahjongRules.same_waits_after_concealed_kan(state, tile):
		game_state.message = "Concealed kan rejected after riichi: waits would change."
		_broadcast_state()
		return
	if not _can_kan_now():
		return
	_apply_concealed_kan(seat, tile)
	_broadcast_state()


func _apply_concealed_kan(seat: int, tile: int) -> void:
	var state: Dictionary = game_state.player_states[seat]
	_clear_all_ippatsu()
	game_state.first_turn_uninterrupted = false
	var kan_tiles := _take_from_state_closed(state, [tile, tile, tile, tile])
	state.concealed_kans.append({"type": "concealed_kan", "tiles": kan_tiles, "from": seat, "order": _next_meld_order(state)})
	_register_kan_declared(seat)
	game_state.last_discard = -1
	game_state.last_discard_seat = -1
	game_state.claim_passes = []
	game_state.ron_claims = []
	_after_kan_draw(seat)
	if game_state.hand_complete:
		return
	game_state.message = "%s concealed kan %s, %s draws rinshan. Menzen is preserved." % [
		MahjongRules.SEAT_NAMES[seat],
		MahjongRules.tile_name(tile),
		"reveals dora and" if _kan_dora_reveal_is_immediate() else ""
	]


func _handle_added_kan(peer_id: int, tile: int) -> void:
	if not _can_act(peer_id):
		return
	var seat: int = players[peer_id].seat
	var state: Dictionary = game_state.player_states[seat]
	if state.get("drawn_tile", -1) == -1 or state.get("riichi", false):
		return
	if not MahjongRules.added_kan_tiles(state).has(MahjongRules.base_tile(tile)):
		return
	if not _can_kan_now():
		return
	var actual_tile := _tile_from_state_closed_by_base(state, tile)
	if actual_tile == -1:
		return
	_begin_added_kan(seat, actual_tile)
	_update_claim_window()


func _begin_added_kan(seat: int, actual_tile: int) -> void:
	decision_generation += 1
	game_state.pending_added_kan = {"seat": seat, "tile": actual_tile}
	game_state.robbed_kan = true
	game_state.riichi_declaration_discard = false
	game_state.last_discard = actual_tile
	game_state.last_discard_seat = seat
	game_state.claim_passes = []
	game_state.ron_claims = []
	game_state.turn_seat = -1
	game_state.message = "%s declares added kan %s. Waiting for chankan or pass." % [
		MahjongRules.SEAT_NAMES[seat],
		MahjongRules.tile_name(actual_tile)
	]


func _apply_claim(seat: int, meld_type: String, meld_tiles: Array) -> void:
	decision_generation += 1
	_clear_all_ippatsu()
	game_state.first_turn_uninterrupted = false
	var discard_seat: int = game_state.last_discard_seat
	var discard_tile: int = game_state.last_discard
	var remove_tiles: Array = meld_tiles.duplicate()
	remove_tiles.erase(discard_tile)
	var state: Dictionary = game_state.player_states[seat]
	var taken_tiles: Array = _take_from_state_closed(state, remove_tiles)
	var actual_meld_tiles: Array = [discard_tile]
	actual_meld_tiles.append_array(taken_tiles)
	actual_meld_tiles = MahjongRules.sorted_tiles(actual_meld_tiles)
	state.melds.append({
		"type": meld_type, "tiles": actual_meld_tiles, "from": discard_seat,
		"called_tile": discard_tile, "discard_id": game_state.get("discard_event", {}).get("id"),
		"order": _next_meld_order(state)
	})
	_clear_discard_slot(seat)
	if meld_type == "chi" or meld_type == "pon":
		state.kuikae_forbidden = _kuikae_forbidden_bases(discard_tile, actual_meld_tiles)
	else:
		state.kuikae_forbidden = []
	if game_state.has("discard_claimed"):
		game_state.discard_claimed[discard_seat] = true
	if not game_state.discards[discard_seat].is_empty():
		game_state.discards[discard_seat].pop_back()
		game_state.river_highlight_seat = -1
	game_state.last_discard = -1
	game_state.last_discard_seat = -1
	game_state.claim_passes = []
	game_state.ron_claims = []
	game_state.pending_chi = {}
	game_state.pending_pon = {}
	game_state.pending_open_kan = {}
	game_state.turn_seat = seat
	game_state.message = "%s calls %s with %s. Discard next." % [
		MahjongRules.SEAT_NAMES[seat],
		meld_type,
		MahjongRules.tiles_to_text(actual_meld_tiles)
	]


func _advance_after_discard(seat: int, tile: int) -> void:
	if game_state.get("hand_complete", false):
		return
	var next_seat: int = (seat + 1) % MAX_PLAYERS
	if game_state.wall.is_empty():
		_set_exhaustive_draw_result()
		return
	_draw_for_seat(next_seat)
	game_state.turn_seat = next_seat
	game_state.last_discard = -1
	game_state.last_discard_seat = -1
	game_state.claim_passes = []
	game_state.message = "%s discards %s. %s draws." % [
		MahjongRules.SEAT_NAMES[seat],
		MahjongRules.tile_name(tile),
		MahjongRules.SEAT_NAMES[next_seat]
	]


func _clear_discard_slot(seat: int) -> void:
	if game_state.has("discard_slots"):
		game_state.discard_slots[seat] = -1.0


func _draw_for_seat(seat: int) -> void:
	if game_state.wall.is_empty():
		return
	decision_generation += 1
	var state: Dictionary = game_state.player_states[seat]
	state.drawn_tile = game_state.wall.pop_back()
	_clear_discard_slot(seat)
	state.draw_count = state.get("draw_count", 0) + 1
	state.temporary_furiten = false
	state.rinshan_draw = false
	state.kuikae_forbidden = []


func _after_kan_draw(seat: int) -> void:
	decision_generation += 1
	if _kan_dora_reveal_is_immediate():
		_reveal_next_dora_after_kan()
	else:
		game_state.pending_kan_dora_reveal += 1
	game_state.dead_wall_fill.append(game_state.wall.pop_front())
	var state: Dictionary = game_state.player_states[seat]
	state.drawn_tile = game_state.rinshan_tiles.pop_front()
	_clear_discard_slot(seat)
	state.draw_count = state.get("draw_count", 0) + 1
	state.temporary_furiten = false
	state.rinshan_draw = true
	game_state.turn_seat = seat
	_check_suukaikan_abortive_draw()


func _all_claims_resolved() -> bool:
	return game_state.get("claim_passes", []).size() + game_state.get("ron_claims", []).size() >= MAX_PLAYERS - 1


func _ordered_ron_claims(discarder: int) -> Array:
	var claims: Array = game_state.get("ron_claims", []).duplicate()
	var ordered: Array = []
	for offset in range(1, MAX_PLAYERS):
		var seat: int = (discarder + offset) % MAX_PLAYERS
		if claims.has(seat):
			ordered.append(seat)
	return ordered


func _resolve_ron_claims() -> void:
	var loser: int = game_state.last_discard_seat
	var ordered := _ordered_ron_claims(loser)
	var dealer: int = game_state.dealer_seat
	var legal_claims := {}
	var chombo_claims := {}
	for seat in ordered:
		if _is_furiten(seat):
			chombo_claims[seat] = "false ron: furiten"
			continue
		var win_state := _state_with_tile(game_state.player_states[seat], game_state.last_discard)
		var score: Dictionary = MahjongRules.evaluate_win(win_state, _win_context("ron", seat, loser))
		if not score.legal:
			chombo_claims[seat] = "false ron"
		elif not MahjongRules.score_meets_han_constraint(score, current_rules()):
			chombo_claims[seat] = "false ron: hand does not meet han constraint"
		else:
			legal_claims[seat] = score

	game_state.ron_display_seats = ordered
	game_state.ron_chombo_claims = chombo_claims
	if legal_claims.size() == MAX_PLAYERS - 1 and current_rules().get("triple_ron_abort", false):
		_set_abortive_draw_result("Triple ron abortive draw", loser == dealer)
		return

	var scores: Array = game_state.scores.duplicate()
	if not legal_claims.is_empty() and game_state.get("riichi_declaration_discard", false):
		_refund_riichi_declaration(scores, loser)
	var summaries: Array[String] = []
	var winners: Array = []
	var win_scores := {}
	for seat in ordered:
		if chombo_claims.has(seat):
			var penalty_payments := _chombo_penalty_payments(seat)
			_transfer_hand_payments(scores, seat, penalty_payments, -1)
			summaries.append("%s: %s chombo payments=%s" % [MahjongRules.SEAT_NAMES[seat], chombo_claims[seat], str(penalty_payments)])
			continue
		if current_rules().get("head_bump", false) and not winners.is_empty():
			continue
		var score: Dictionary = legal_claims[seat]
		_transfer_win_payments(scores, seat, score.payments, score.base_payments)
		if winners.is_empty():
			_give_riichi_sticks(scores, seat)
		winners.append(seat)
		win_scores[str(seat)] = score
		summaries.append("%s: %s" % [MahjongRules.SEAT_NAMES[seat], score.summary])

	game_state.scores = scores
	game_state.winner_seats = winners
	game_state.loser_seat = loser
	game_state.win_scores = win_scores
	game_state.show_win_indicators = not winners.is_empty()
	game_state.show_ura_indicators = winners.any(func(seat): return game_state.player_states[seat].get("riichi", false))
	_check_tobi_end()
	if winners.is_empty():
		game_state.winner_seat = -2
		game_state.win_type = "chombo"
		game_state.chombo_seat = ordered[0]
		game_state.chombo_win_type = "ron"
		game_state.score = {}
		game_state.turn_seat = -1
		game_state.hand_complete = true
	else:
		game_state.winner_seat = winners[0]
		game_state.win_type = "ron"
		game_state.score = legal_claims[winners[0]]
		_complete_hand_after_multi_ron(winners.has(dealer))
	game_state.message = "Ron on %s from %s. %s %s" % [
		MahjongRules.tile_name(game_state.last_discard),
		MahjongRules.SEAT_NAMES[loser],
		" | ".join(summaries),
		_next_hand_message()
	]


func _complete_hand_after_multi_ron(dealer_won: bool) -> void:
	if game_state.get("game_over", false):
		game_state.turn_seat = -1
		game_state.hand_complete = true
		return
	_advance_hand_position(dealer_won)
	game_state.turn_seat = -1
	game_state.hand_complete = true


func _is_furiten(seat: int) -> bool:
	var state: Dictionary = game_state.player_states[seat]
	if state.get("temporary_furiten", false) or state.get("riichi_furiten", false):
		return true
	var waits: Array = MahjongRules.winning_tiles_for_player_state(state)
	for discard in game_state.get("all_discards", game_state.get("discards", [[], [], [], []]))[seat]:
		if waits.has(MahjongRules.base_tile(discard)):
			return true
	return false


func _mark_furiten_on_pass(seat: int) -> void:
	var discard: int = int(game_state.get("last_discard", -1))
	if discard == -1:
		return
	if MahjongRules.can_ron(game_state.player_states[seat], discard):
		game_state.player_states[seat].temporary_furiten = true
		if game_state.player_states[seat].get("riichi", false):
			game_state.player_states[seat].riichi_furiten = true


func _finalize_added_kan_after_pass() -> void:
	var pending: Dictionary = game_state.get("pending_added_kan", {})
	if pending.is_empty():
		return
	var seat: int = int(pending.get("seat", -1))
	var tile: int = int(pending.get("tile", -1))
	if seat < 0 or tile < 0:
		return
	var state: Dictionary = game_state.player_states[seat]
	var meld_index := -1
	for i in range(state.melds.size()):
		var meld: Dictionary = state.melds[i]
		if str(meld.get("type", "")) == "pon" and MahjongRules.base_tile(meld.get("tiles", [])[0]) == MahjongRules.base_tile(tile):
			meld_index = i
			break
	if meld_index == -1:
		return
	_clear_all_ippatsu()
	game_state.first_turn_uninterrupted = false
	_remove_from_state_closed(state, [tile])
	var meld_to_upgrade: Dictionary = state.melds[meld_index]
	meld_to_upgrade.type = "added_kan"
	meld_to_upgrade.tiles.append(tile)
	state.melds[meld_index] = meld_to_upgrade
	_register_kan_declared(seat)
	game_state.pending_added_kan = {}
	game_state.robbed_kan = false
	game_state.last_discard = -1
	game_state.last_discard_seat = -1
	game_state.claim_passes = []
	game_state.ron_claims = []
	_after_kan_draw(seat)
	if game_state.hand_complete:
		return
	game_state.message = "%s added kan %s, %s draws rinshan, then discards." % [
		MahjongRules.SEAT_NAMES[seat],
		MahjongRules.tile_name(tile),
		"reveals dora and" if _kan_dora_reveal_is_immediate() else ""
	]


func _finalize_open_kan_after_pass() -> void:
	var pending: Dictionary = game_state.get("pending_open_kan", {})
	if pending.is_empty():
		return
	var seat: int = int(pending.get("seat", -1))
	var tile: int = int(pending.get("tile", -1))
	if seat < 0 or tile < 0:
		game_state.pending_open_kan = {}
		return
	_clear_all_ippatsu()
	game_state.first_turn_uninterrupted = false
	_apply_claim(seat, "open_kan", [tile, tile, tile, tile])
	game_state.pending_open_kan = {}
	_register_kan_declared(seat)
	_after_kan_draw(seat)
	if game_state.hand_complete:
		return
	game_state.message = "%s open kan %s, %s draws rinshan, then discards." % [
		MahjongRules.SEAT_NAMES[seat],
		MahjongRules.tile_name(tile),
		"reveals dora and" if _kan_dora_reveal_is_immediate() else ""
	]


func _set_chombo(offender_seat: int, reason: String) -> void:
	var penalty_payments: Array = _chombo_penalty_payments(offender_seat)
	var score := {
		"legal": false,
		"han": 0,
		"fu": 0,
		"yakuman": 0,
		"yaku": [],
		"dora_han": 0,
		"payments": penalty_payments,
		"summary": "%s chombo by %s payments=%s" % [
			reason,
			MahjongRules.SEAT_NAMES[offender_seat],
			str(penalty_payments)
		]
	}
	game_state.winner_seat = -2
	game_state.chombo_seat = offender_seat
	game_state.show_win_indicators = false
	game_state.show_ura_indicators = false
	if reason.contains("tsumo"):
		game_state.chombo_win_type = "tsumo"
	elif reason.contains("ron"):
		game_state.chombo_win_type = "ron"
	else:
		game_state.chombo_win_type = ""
	game_state.win_type = "chombo"
	game_state.hand_result_reason = reason
	game_state.score = score
	_apply_chombo_payments(offender_seat, score.payments)
	game_state.turn_seat = -1
	game_state.hand_complete = true
	game_state.message = "%s declares %s. Chombo penalty: %s" % [
		MahjongRules.SEAT_NAMES[offender_seat],
		reason,
		score.summary
	]
	if game_state.game_over:
		game_state.message += " " + _next_hand_message()


func _set_exhaustive_draw_result() -> void:
	if game_state.get("hand_complete", false):
		return
	for seat in range(MAX_PLAYERS):
		var state: Dictionary = game_state.player_states[seat]
		if state.get("riichi", false) and not MahjongRules.is_tenpai(state):
			_set_chombo(seat, "false riichi at exhaustive draw")
			return
	if bool(current_rules().get("nagashi_mangan", false)) and _settle_nagashi_mangan():
		return
	var dealer: int = int(game_state.get("dealer_seat", 0))
	var tenpai_seats: Array = _tenpai_seats()
	var dealer_tenpai: bool = tenpai_seats.has(dealer)
	_apply_exhaustive_draw_payments(tenpai_seats)
	_record_draw_tenpai(tenpai_seats)
	game_state.hand_result_reason = "The live wall is exhausted."
	_advance_hand_position(dealer_tenpai, true)
	_check_tobi_end()
	game_state.turn_seat = -1
	game_state.winner_seat = -1
	game_state.hand_complete = true
	game_state.message = "Draw: wall exhausted. Tenpai seats: %s. Dealer tenpai: %s. %s" % [
		str(tenpai_seats),
		str(dealer_tenpai),
		_next_hand_message()
	]


func _record_draw_tenpai(seats: Array) -> void:
	game_state.draw_tenpai_seats = seats
	var waits := {}
	for seat in seats:
		waits[str(seat)] = MahjongRules.winning_tiles_for_player_state(game_state.player_states[seat])
	game_state.draw_tenpai_waits = waits


func _set_abortive_draw_result(reason: String, dealer_repeats: bool = true) -> void:
	if game_state.get("hand_complete", false):
		return
	_advance_hand_position(dealer_repeats, true)
	game_state.turn_seat = -1
	game_state.winner_seat = -1
	game_state.hand_complete = true
	game_state.hand_result_reason = reason
	game_state.message = "%s. No point exchange. %s" % [reason, _next_hand_message()]


func _check_passed_discard_abortive_draws() -> bool:
	if bool(current_rules().get("abort_suufon_renda", false)) and _is_suufon_renda():
		_set_abortive_draw_result("Abortive draw: four winds in first row")
		return true
	if bool(current_rules().get("abort_suucha_riichi", false)) and _all_players_riichi():
		_set_abortive_draw_result("Abortive draw: four players riichi")
		return true
	return false


func _check_suukaikan_abortive_draw() -> void:
	if not bool(current_rules().get("abort_suukaikan", false)):
		return
	if int(game_state.get("kan_declared_count", game_state.get("kan_count", 0))) < 4:
		return
	var owners := {}
	for seat in game_state.get("kan_owners", []):
		owners[int(seat)] = true
	if owners.size() > 1:
		_set_abortive_draw_result("Abortive draw: four kans")


func _is_suufon_renda() -> bool:
	if not game_state.get("first_turn_uninterrupted", false):
		return false
	var first_wind := -1
	for seat in range(MAX_PLAYERS):
		var discards: Array = game_state.get("discards", [[], [], [], []])[seat]
		if discards.size() != 1:
			return false
		var tile: int = MahjongRules.base_tile(discards[0])
		if tile < 27 or tile > 30:
			return false
		if first_wind == -1:
			first_wind = tile
		elif tile != first_wind:
			return false
	return true


func _all_players_riichi() -> bool:
	if not game_state.has("player_states"):
		return false
	for state in game_state.player_states:
		if not state.get("riichi", false):
			return false
	return true


func _settle_nagashi_mangan() -> bool:
	var winners: Array = []
	for seat in range(MAX_PLAYERS):
		if game_state.get("discard_claimed", [false, false, false, false])[seat]:
			continue
		var discards: Array = game_state.get("discards", [[], [], [], []])[seat]
		if discards.is_empty():
			continue
		var ok := true
		for tile in discards:
			if not MahjongRules._is_terminal_or_honor(MahjongRules.base_tile(tile)):
				ok = false
				break
		if ok:
			winners.append(seat)
	if winners.is_empty():
		return false
	var count_as_draw: bool = current_rules().get("nagashi_mangan_mode", "win") == "draw"
	var dealer: int = game_state.dealer_seat
	var scores: Array = game_state.scores.duplicate()
	var summaries: Array[String] = []
	var win_scores := {}
	for winner in winners:
		var payments := _mangan_tsumo_payments(winner, not count_as_draw)
		_transfer_win_payments(scores, winner, payments, _mangan_tsumo_payments(winner, false))
		var summary := "%s Nagashi Mangan payments=%s" % [MahjongRules.SEAT_NAMES[winner], str(payments)]
		summaries.append(summary)
		win_scores[str(winner)] = {"legal": true, "han": 5, "fu": 0, "yakuman": 0, "yaku": [{"name": "Nagashi Mangan", "han": 5}], "payments": payments, "summary": summary}

	game_state.scores = scores
	game_state.win_scores = win_scores
	game_state.score = win_scores[str(winners[0])]
	if count_as_draw:
		game_state.hand_result_reason = "Nagashi Mangan is counted as a draw."
		var tenpai_seats := _tenpai_seats()
		var dealer_tenpai := tenpai_seats.has(dealer)
		_record_draw_tenpai(tenpai_seats)
		_advance_hand_position(dealer_tenpai, true)
		_check_tobi_end()
		game_state.turn_seat = -1
		game_state.winner_seat = -1
		game_state.hand_complete = true
		game_state.message = "Draw: Nagashi Mangan counted as draw. %s Dealer tenpai: %s. %s" % [
			" | ".join(summaries), str(dealer_tenpai), _next_hand_message()
		]
	else:
		_give_riichi_sticks(game_state.scores, winners[0])
		game_state.win_type = "nagashi_mangan"
		game_state.winner_seats = winners
		game_state.winner_seat = winners[0]
		_check_tobi_end()
		_complete_hand_after_multi_ron(winners.has(dealer))
		game_state.message = "Draw: Nagashi Mangan. %s %s" % [" | ".join(summaries), _next_hand_message()]
	return true


func _mangan_tsumo_payments(winner_seat: int, include_honba: bool) -> Array:
	var dealer: int = game_state.dealer_seat
	var honba: int = game_state.honba if include_honba else 0
	return MahjongRules.payments_for_base(2000, winner_seat, -1, true, dealer, honba)


func _chombo_penalty_payments(offender_seat: int) -> Array:
	var payments := _mangan_tsumo_payments(offender_seat, false)
	for seat in range(MAX_PLAYERS):
		if seat != offender_seat:
			payments[seat] += _max_tenpai_ron_payment(seat, offender_seat)
	return payments


func _max_tenpai_ron_payment(tenpai_seat: int, offender_seat: int) -> int:
	var best := 0
	var state: Dictionary = game_state.player_states[tenpai_seat]
	var rules := current_rules()
	for wait in MahjongRules.winning_tiles_for_player_state(state):
		var candidates := [wait]
		var red: int = MahjongRules.available_red_five(wait, state, rules.red_five_count)
		if red != -1:
			candidates.append(red)
		for tile in candidates:
			var win_state := _state_with_tile(state, tile)
			var score: Dictionary = MahjongRules.evaluate_win(win_state, _win_context("ron", tenpai_seat, offender_seat, tile))
			if score.legal and MahjongRules.score_meets_han_constraint(score, rules):
				best = maxi(best, int(score.payments[offender_seat]))
	return best


func _tenpai_seats() -> Array:
	var result: Array = []
	for seat in range(MAX_PLAYERS):
		if MahjongRules.is_tenpai(game_state.player_states[seat]):
			result.append(seat)
	return result


func _apply_exhaustive_draw_payments(tenpai_seats: Array) -> void:
	if tenpai_seats.is_empty() or tenpai_seats.size() == MAX_PLAYERS:
		return
	var scores: Array = game_state.get("scores", _initial_scores(current_rules())).duplicate()
	var noten_seats: Array = []
	for seat in range(MAX_PLAYERS):
		if not tenpai_seats.has(seat):
			noten_seats.append(seat)
	var pay_each: int = int(3000 / noten_seats.size())
	var gain_each: int = int(3000 / tenpai_seats.size())
	for seat in noten_seats:
		scores[seat] = int(scores[seat]) - pay_each
	for seat in tenpai_seats:
		scores[seat] = int(scores[seat]) + gain_each
	game_state.scores = scores


func _award_riichi_sticks_to_top_score() -> void:
	var stick_count: int = int(game_state.get("riichi_sticks", 0))
	if stick_count <= 0:
		return
	var scores: Array = game_state.get("scores", _initial_scores(current_rules())).duplicate()
	var top_seat := 0
	for seat in range(1, MAX_PLAYERS):
		if int(scores[seat]) > int(scores[top_seat]):
			top_seat = seat
	_give_riichi_sticks(scores, top_seat, "match_end")
	game_state.scores = scores


func _check_tobi_end() -> bool:
	if not bool(current_rules().get("tobi", true)):
		return false
	for score in game_state.get("scores", []):
		if int(score) < 0:
			game_state.game_over = true
			game_state.hand_complete = true
			game_state.turn_seat = -1
			_award_riichi_sticks_to_top_score()
			return true
	return false


func _settlement_breakdown() -> Dictionary:
	return game_state.get_or_add("settlement_breakdown", {"wins": {}, "riichi": []})


func _give_riichi_sticks(scores: Array, seat: int, reason := "win") -> void:
	var amount := int(game_state.riichi_sticks) * 1000
	if amount <= 0:
		return
	scores[seat] += amount
	game_state.riichi_sticks = 0
	_settlement_breakdown().riichi.append({"seat": seat, "amount": amount, "kind": reason})


func _refund_riichi_declaration(scores: Array, seat: int) -> void:
	scores[seat] += 1000
	_settlement_breakdown().riichi.append({"seat": seat, "amount": 1000, "kind": "refund"})
	game_state.riichi_sticks -= 1
	game_state.riichi_declaration_discard = false
	var discard: Dictionary = game_state.get("discard_event", {})
	if discard.get("seat", -1) == seat and discard.get("riichi_declaration", false):
		discard.riichi_cancelled = true
	var state: Dictionary = game_state.player_states[seat]
	state.riichi = false
	state.double_riichi = false
	state.ippatsu = false
	state.riichi_discard_index = -1


func _transfer_hand_payments(scores: Array, seat: int, payments: Array, direction: int = 1) -> void:
	for other in range(MAX_PLAYERS):
		if other == seat:
			continue
		var payment := int(payments[other]) * direction
		scores[other] -= payment
		scores[seat] += payment


func _transfer_win_payments(scores: Array, winner: int, payments: Array, base_payments: Array) -> void:
	_transfer_hand_payments(scores, winner, payments)
	var payers: Array = []
	for seat in range(MAX_PLAYERS):
		if int(payments[seat]) > 0:
			payers.append({
				"seat": seat, "base": int(base_payments[seat]),
				"honba": int(payments[seat]) - int(base_payments[seat])
			})
	_settlement_breakdown().wins[str(winner)] = payers


func _apply_win_payments(winner_seat: int, payments: Array, base_payments: Array) -> void:
	var scores: Array = game_state.scores.duplicate()
	_transfer_win_payments(scores, winner_seat, payments, base_payments)
	_give_riichi_sticks(scores, winner_seat)
	game_state.scores = scores
	_check_tobi_end()


func _apply_chombo_payments(offender_seat: int, payments: Array) -> void:
	var scores: Array = game_state.scores.duplicate()
	_transfer_hand_payments(scores, offender_seat, payments, -1)
	game_state.scores = scores
	_check_tobi_end()


func _complete_hand_after_win(winner_seat: int) -> void:
	var dealer: int = int(game_state.get("dealer_seat", 0))
	if game_state.get("game_over", false):
		game_state.turn_seat = -1
		game_state.hand_complete = true
		return
	_advance_hand_position(winner_seat == dealer)
	game_state.turn_seat = -1
	game_state.hand_complete = true


func _riichi_requires_1000() -> bool:
	return bool(current_rules().get("tobi", true))


func _pay_riichi_stick(seat: int) -> void:
	var scores: Array = game_state.get("scores", _initial_scores(current_rules())).duplicate()
	scores[seat] = int(scores[seat]) - 1000
	_settlement_breakdown().riichi.append({"seat": seat, "amount": -1000, "kind": "deposit"})
	game_state.scores = scores
	game_state.riichi_sticks = int(game_state.get("riichi_sticks", 0)) + 1
	_check_tobi_end()


func _advance_hand_position(dealer_repeats: bool, carry_honba: bool = false) -> void:
	if dealer_repeats and _is_final_hand() and current_rules().get("final_dealer_stop", true):
		if _placement_for_seat(game_state.dealer_seat, game_state.scores) == 1:
			_finish_match()
			return
	game_state.honba = int(game_state.get("honba", 0)) + 1 if dealer_repeats or carry_honba else 0
	if dealer_repeats:
		return
	game_state.hand_number = int(game_state.get("hand_number", 0)) + 1
	game_state.dealer_seat = (int(game_state.get("dealer_seat", 0)) + 1) % MAX_PLAYERS
	if int(game_state.hand_number) >= _max_hand_number(current_rules()):
		_finish_match()


func _finish_match() -> void:
	game_state.game_over = true
	_award_riichi_sticks_to_top_score()


func _next_hand_message() -> String:
	if game_state.get("game_over", false):
		return "Match complete. Final points: %s." % str(game_state.get("scores", []))
	return "Next: %s, dealer %s, %d honba. Host may start next hand." % [
		_round_label(int(game_state.get("hand_number", 0))),
		MahjongRules.SEAT_NAMES[int(game_state.get("dealer_seat", 0))],
		int(game_state.get("honba", 0))
	]


func _max_hand_number(rules: Dictionary) -> int:
	return 8 if str(rules.get("game_length", "tonpuu")) == "hanchan" else 4


func _is_final_hand() -> bool:
	return int(game_state.get("hand_number", 0)) >= _max_hand_number(current_rules()) - 1


func _round_label(hand_number: int) -> String:
	var wind := "East" if hand_number < 4 else "South"
	return "%s %d" % [wind, hand_number % 4 + 1]


func _clear_all_ippatsu() -> void:
	if not game_state.has("player_states"):
		return
	for state in game_state.player_states:
		state.ippatsu = false


func _can_kan_now() -> bool:
	if game_state.get("kan_declared_count", game_state.get("kan_count", 0)) >= 4:
		game_state.message = "Kan rejected: no kan reveal remains."
		_broadcast_state()
		return false
	if not _has_kan_capacity():
		game_state.message = "Kan rejected: no live-wall or rinshan tile remains."
		_broadcast_state()
		return false
	return true


func _has_kan_capacity() -> bool:
	return game_state.get("kan_declared_count", 0) < 4 \
		and not game_state.get("rinshan_tiles", []).is_empty() \
		and not game_state.get("wall", []).is_empty()


func _register_kan_declared(seat: int) -> void:
	game_state.kan_declared_count = int(game_state.get("kan_declared_count", game_state.get("kan_count", 0))) + 1
	if not game_state.has("kan_owners"):
		game_state.kan_owners = []
	game_state.kan_owners.append(seat)


func _reveal_next_dora_after_kan() -> void:
	var next_count: int = game_state.get("kan_count", 0) + 1
	game_state.kan_count = next_count
	var visible_count: int = min(next_count + 1, game_state.dora_indicator_pool.size())
	game_state.dora_indicators = game_state.dora_indicator_pool.slice(0, visible_count)
	game_state.ura_indicators = game_state.ura_indicator_pool.slice(0, visible_count)


func _reveal_pending_kan_dora_if_needed() -> void:
	for _i in range(int(game_state.get("pending_kan_dora_reveal", 0))):
		_reveal_next_dora_after_kan()
	game_state.pending_kan_dora_reveal = 0


func _kan_dora_reveal_is_immediate() -> bool:
	return str(current_rules().get("kan_dora_timing", "immediate")) == "immediate"


func _split_dead_wall(shuffled_wall: Array) -> Dictionary:
	var dead_wall: Array = []
	for _i in range(14):
		dead_wall.append(shuffled_wall.pop_front())
	var bottom_row: Array = dead_wall.slice(0, 8)
	var top_row: Array = dead_wall.slice(8, 14)
	return {
		"wall": shuffled_wall,
		"rinshan_tiles": [bottom_row[0], bottom_row[1], top_row[0], bottom_row[2]],
		"dora_indicator_pool": top_row.slice(1, 6),
		"ura_indicator_pool": bottom_row.slice(3, 8)
	}


func _decision_kind(seat: int) -> Decision:
	if not _bot_hand_active():
		return Decision.NONE
	if seat == game_state.get("turn_seat", -1):
		return Decision.DISCARD
	return Decision.CLAIM if _claim_options(seat).available else Decision.NONE


func _decision_time(clock: Dictionary, now_ms: int) -> Vector2i:
	var base_ms := int(current_rules().get("decision_seconds", 5)) * 1000
	var elapsed := maxi(0, now_ms - int(clock.started_ms)) if clock.kind != Decision.NONE else 0
	return Vector2i(maxi(0, base_ms - elapsed), maxi(0, int(clock.reserve_ms) - maxi(0, elapsed - base_ms)))


func _decision_has_expired(seat: int, kind: Decision) -> bool:
	if seat < 0 or seat >= decision_clocks.size():
		return false
	var clock: Dictionary = decision_clocks[seat]
	return clock.kind == kind and clock.generation == decision_generation \
		and _decision_time(clock, Time.get_ticks_msec()) == Vector2i.ZERO


func _refresh_decision_clocks() -> void:
	decision_timer.stop()
	if decision_clocks.is_empty():
		return
	var now := Time.get_ticks_msec()
	var next_timeout := 0
	var timers: Array = []
	for seat in range(decision_clocks.size()):
		var clock: Dictionary = decision_clocks[seat]
		var kind := _decision_kind(seat)
		if clock.kind != kind or clock.generation != decision_generation:
			clock.reserve_ms = _decision_time(clock, now).y
			clock.started_ms = now
			clock.generation = decision_generation
			clock.kind = kind
		var time := _decision_time(clock, now)
		var active: bool = kind != Decision.NONE and not _is_bot_seat(seat)
		timers.append({"active": active, "free_ms": time.x if active else 0, "reserve_ms": time.y})
		if active:
			var total := maxi(1, time.x + time.y)
			next_timeout = total if next_timeout == 0 else mini(next_timeout, total)
	game_state.decision_clock = {"generation": decision_generation, "seats": timers}
	clock_observed_at_ms = now
	if next_timeout > 0:
		decision_timer.start(next_timeout / 1000.0)


func visible_decision_times() -> Array:
	var elapsed := maxi(0, Time.get_ticks_msec() - clock_observed_at_ms)
	var result: Array = []
	for clock in game_state.get("decision_clock", {}).get("seats", []):
		var free: int = clock.free_ms
		var reserve: int = clock.reserve_ms
		if clock.active:
			reserve = maxi(0, reserve - maxi(0, elapsed - free))
			free = maxi(0, free - elapsed)
		result.append({"active": clock.active, "free_ms": free, "reserve_ms": reserve})
	return result


func _expire_decision_clocks() -> void:
	if not multiplayer.is_server() or not _bot_hand_active():
		return
	var passed := false
	for seat in range(decision_clocks.size()):
		var kind := _decision_kind(seat)
		if _is_bot_seat(seat) or kind == Decision.NONE or not _decision_has_expired(seat, kind):
			continue
		if kind == Decision.CLAIM:
			_record_claim_pass(seat)
			passed = true
		elif _discard_at_timeout(seat):
			_advance_bot_play()
			_broadcast_state()
			return
	if passed:
		_update_claim_window()
	else:
		_refresh_decision_clocks()


func _discard_at_timeout(seat: int) -> bool:
	var state: Dictionary = game_state.player_states[seat]
	if state.get("drawn_tile", -1) != -1:
		return _discard_tile_from_state(seat, -1)
	# After chi or pon a player owes a discard without drawing a tile.
	for index in range(state.closed.size()):
		if not _discard_violates_kuikae(state, index):
			return _discard_tile_from_state(seat, index)
	return false


func _advance_bot_play() -> void:
	if not _bot_hand_active():
		_stop_bot_timer()
		return
	if game_state.get("last_discard", -1) != -1:
		for seat in range(MAX_PLAYERS):
			if _can_seat_claim(seat) and (_is_bot_seat(seat) or not _claim_options(seat).available):
				_schedule_bot_action(BotPhase.CLAIM, CLAIM_WINDOW_DELAY)
				return
		if not _all_claims_resolved():
			_stop_bot_timer()
			return
		_resolve_claim_window()

	var seat: int = game_state.get("turn_seat", -1)
	if _bot_hand_active() and seat >= 0 and _is_bot_seat(seat):
		_schedule_bot_action(BotPhase.TURN, BOT_TURN_DELAY, seat)
	else:
		_stop_bot_timer()


func _bot_hand_active() -> bool:
	return game_state.get("started", false) and not game_state.get("hand_complete", false) \
		and not game_state.get("game_over", false)


func _schedule_bot_action(phase: BotPhase, delay: float, seat := -1) -> void:
	if not bot_timer.is_stopped() and phase == bot_phase and seat == bot_turn_seat:
		return
	bot_phase = phase
	bot_turn_seat = seat
	bot_ready_at_ms = Time.get_ticks_msec() + roundi(delay * 1000.0)
	bot_timer.start(delay)


func _stop_bot_timer() -> void:
	bot_timer.stop()
	bot_phase = BotPhase.IDLE
	bot_turn_seat = -1
	bot_ready_at_ms = 0


func _on_bot_timer() -> void:
	var remaining_ms := bot_ready_at_ms - Time.get_ticks_msec()
	if remaining_ms > 0:
		bot_timer.start(remaining_ms / 1000.0)
		return
	var phase := bot_phase
	var seat := bot_turn_seat
	_stop_bot_timer()
	if not multiplayer.is_server() or not _bot_hand_active():
		return
	if phase == BotPhase.CLAIM and game_state.get("last_discard", -1) != -1:
		_resolve_bot_responses()
		if _all_claims_resolved():
			_resolve_claim_window()
	elif phase == BotPhase.TURN and seat == game_state.get("turn_seat", -1) and _is_bot_seat(seat):
		_take_bot_turn(seat)
	_advance_bot_play()
	_broadcast_state()


func _resolve_bot_responses() -> void:
	var discard: int = game_state.last_discard
	var discarder: int = game_state.last_discard_seat
	# Collect every bot ron before considering melds or automatic human passes.
	for offset in range(1, MAX_PLAYERS):
		var seat := (discarder + offset) % MAX_PLAYERS
		if not _can_seat_claim(seat) or not _is_bot_seat(seat):
			continue
		var state: Dictionary = game_state.player_states[seat]
		if MahjongRules.can_ron(state, discard) and not _is_furiten(seat) \
			and MahjongRules.can_win_with_yaku(_state_with_tile(state, discard), _win_context("ron", seat, discarder)):
			game_state.ron_claims.append(seat)
			game_state.message = "%s declares ron. Waiting for other players to ron or pass." % MahjongRules.SEAT_NAMES[seat]

	if not _only_ron_allowed():
		_queue_bot_meld(discard, discarder)
	for offset in range(1, MAX_PLAYERS):
		var seat := (discarder + offset) % MAX_PLAYERS
		if _can_seat_claim(seat) and (_is_bot_seat(seat) or not _claim_options(seat).available):
			_record_claim_pass(seat)


func _queue_bot_meld(discard: int, discarder: int) -> void:
	# Consider higher-priority calls before chi, which a human pon/kan can still override.
	for offset in range(1, MAX_PLAYERS):
		var seat := (discarder + offset) % MAX_PLAYERS
		if not _can_seat_claim(seat) or not _is_bot_seat(seat) or _bot_avoids_calls(seat):
			continue
		var state: Dictionary = game_state.player_states[seat]
		if state.riichi:
			continue
		if _has_kan_capacity() and MahjongRules.can_open_kan(state.closed, discard) \
			and _bot_call_plan(seat, "open_kan", [discard, discard, discard, discard]).has("distance"):
			game_state.pending_open_kan = {"seat": seat, "tile": discard}
			game_state.message = "%s declares open kan. Waiting for ron or pass." % MahjongRules.SEAT_NAMES[seat]
			_record_claim_pass(seat)
			return
		if _can_pon_with_discard(state.closed, discard) \
			and _bot_call_plan(seat, "pon", [discard, discard, discard]).has("distance"):
			game_state.pending_pon = {"seat": seat, "tile": discard}
			game_state.message = "%s declares pon. Waiting for ron or pass." % MahjongRules.SEAT_NAMES[seat]
			_record_claim_pass(seat)
			return

	var next_seat := (discarder + 1) % MAX_PLAYERS
	if not game_state.pending_chi.is_empty() or not _can_seat_claim(next_seat) \
		or not _is_bot_seat(next_seat) or _bot_avoids_calls(next_seat):
		return
	var next_state: Dictionary = game_state.player_states[next_seat]
	if next_state.riichi:
		return
	var best: Dictionary = {}
	var best_option: Array = []
	for option in _chi_options_with_discard(next_state.closed, discard):
		var plan := _bot_call_plan(next_seat, "chi", option)
		if not plan.is_empty() and (best.is_empty() or plan.distance < best.distance \
			or (plan.distance == best.distance and plan.ukeire > best.ukeire)):
			best = plan
			best_option = option
	if not best_option.is_empty():
		game_state.pending_chi = {"seat": next_seat, "option": best_option}
		game_state.message = "%s declares chi. Waiting for pon/kan/ron or pass." % MahjongRules.SEAT_NAMES[next_seat]
		_record_claim_pass(next_seat)


func _bot_avoids_calls(seat: int) -> bool:
	if game_state.wall.size() < MAX_PLAYERS * 2:
		return true
	for opponent in range(MAX_PLAYERS):
		if opponent != seat and game_state.player_states[opponent].get("riichi", false):
			return true
	return false


func _bot_call_plan(seat: int, type: String, meld_tiles: Array) -> Dictionary:
	var state: Dictionary = game_state.player_states[seat]
	var discard: int = game_state.last_discard
	var discarder: int = game_state.last_discard_seat
	var distance: int = bot_strategy.hand_distance(state.closed, _bot_fixed_sets(state))
	if distance <= 0 and type != "open_kan":
		return {}

	var preview := state.duplicate(true)
	var from_hand := meld_tiles.duplicate()
	from_hand.erase(discard)
	var actual_tiles := _take_from_state_closed(preview, from_hand)
	actual_tiles.append(discard)
	preview.melds.append({"type": type, "tiles": actual_tiles})
	var table := _bot_table_view(seat, preview)
	var rivers: Array = table.discards.duplicate()
	rivers[discarder] = rivers[discarder].slice(0, -1)
	table.discards = rivers
	if type == "open_kan":
		var after: int = bot_strategy.hand_distance(preview.closed, _bot_fixed_sets(preview))
		if after != 0 or after > distance:
			return {}
		# The three held tiles already formed a triplet. Give a level kan
		# credit only for a live tenpai and enough value to justify the reveal.
		var live := _bot_live_winning_tiles(seat, preview, table)
		var context := _bot_future_win_context("ron", seat, -1)
		var fixed_han: int = MahjongRules.fixed_yakuhai_han(preview, context)
		var fourth_is_dora: bool = MahjongRules.RED_TILES.has(discard) or table.dora_indicators.any(
			func(indicator): return MahjongRules.dora_from_indicator(indicator) == MahjongRules.base_tile(discard)
		)
		if live >= 3 and (not MahjongRules.is_menzen(state) or fixed_han >= 2 or fourth_is_dora):
			return {"distance": after}
		return {}

	preview.kuikae_forbidden = _kuikae_forbidden_bases(discard, MahjongRules.sorted_tiles(actual_tiles))
	var choice := _choose_bot_discard(seat, preview, table, true)
	if not choice.is_empty() and choice.distance < distance:
		return choice
	return {}


func _bot_table_view(seat: int, state: Dictionary) -> Dictionary:
	var table := _snapshot_for_seat(_public_state_snapshot(), seat)
	table.player_states[seat] = state
	return table


func _bot_fixed_sets(state: Dictionary) -> int:
	return state.melds.size() + state.concealed_kans.size()


func _choose_bot_discard(seat: int, state: Dictionary, table: Dictionary, require_yaku: bool) -> Dictionary:
	var accept := Callable()
	if require_yaku:
		accept = func(choice: Dictionary) -> bool:
			var waiting := state.duplicate()
			waiting.closed = MahjongRules.state_closed_tiles(state)
			waiting.closed.remove_at(state.closed.size() if choice.index == -1 else int(choice.index))
			waiting.drawn_tile = -1
			return _bot_preserves_yaku(seat, waiting, table, choice.distance, choice.base)
	return bot_strategy.choose_discard(state, table, seat, accept)


func _bot_preserves_yaku(seat: int, waiting: Dictionary, table: Dictionary, distance: int, discard := -1) -> bool:
	if distance > 0:
		# Further out, opening requires a fixed yaku that already meets the configured minimum.
		var context := _bot_future_win_context("ron", seat, -1)
		var han: int = MahjongRules.fixed_yakuhai_han(waiting, context)
		return han > 0 and MahjongRules.score_meets_han_constraint({"yaku": [{"name": "Yakuhai", "han": han}], "fu": 20}, context.rules)
	return _bot_live_winning_tiles(seat, waiting, table, discard) > 0


func _bot_live_winning_tiles(seat: int, waiting: Dictionary, table: Dictionary, discard := -1) -> int:
	var waits: Array = MahjongRules.winning_tiles_for_player_state(waiting)
	var unseen: PackedInt32Array = bot_strategy.unseen_tiles(waiting.closed, table)
	if discard >= 0:
		unseen[discard] -= 1
	var furiten := waits.has(discard)
	for old_discard in table.all_discards[seat]:
		furiten = furiten or waits.has(MahjongRules.base_tile(old_discard))
	var live := 0
	for tile in waits:
		if unseen[tile] <= 0:
			continue
		var complete := _state_with_tile(waiting, tile)
		if MahjongRules.can_win_with_yaku(complete, _bot_future_win_context("tsumo", seat, tile)) \
			or (not furiten and MahjongRules.can_win_with_yaku(complete, _bot_future_win_context("ron", seat, tile))):
			live += unseen[tile]
	return live


func _bot_future_win_context(win_type: String, seat: int, tile: int) -> Dictionary:
	var context := _win_context(win_type, seat, (seat + 1) % MAX_PLAYERS if win_type == "ron" else -1, tile)
	for flag in ["ippatsu", "haitei", "houtei", "rinshan", "chankan", "tenhou", "chiihou"]:
		context[flag] = false
	context.ura_indicators = []
	return context


func _try_bot_turn_kan(seat: int, state: Dictionary, discard_distance: int) -> bool:
	if state.drawn_tile == -1 or state.riichi_pending or not _has_kan_capacity() or _bot_avoids_calls(seat):
		return false
	for tile in MahjongRules.concealed_kan_tiles(MahjongRules.state_closed_tiles(state)):
		if state.riichi and not MahjongRules.same_waits_after_concealed_kan(state, tile):
			continue
		if _bot_turn_kan_preserves_hand(seat, state, tile, discard_distance, true):
			_apply_concealed_kan(seat, tile)
			return true
	if not state.riichi:
		for tile in MahjongRules.added_kan_tiles(state):
			if _bot_turn_kan_preserves_hand(seat, state, tile, discard_distance, false):
				_begin_added_kan(seat, _tile_from_state_closed_by_base(state, tile))
				return true
	return false


func _bot_turn_kan_preserves_hand(seat: int, state: Dictionary, tile: int, discard_distance: int, concealed: bool) -> bool:
	var preview := state.duplicate(true)
	if concealed:
		preview.concealed_kans.append({"type": "concealed_kan", "tiles": _take_from_state_closed(preview, [tile, tile, tile, tile])})
	else:
		for meld in preview.melds:
			if meld.type == "pon" and MahjongRules.base_tile(meld.tiles[0]) == tile:
				meld.type = "added_kan"
				meld.tiles.append_array(_take_from_state_closed(preview, [tile]))
				break
	var distance: int = bot_strategy.hand_distance(preview.closed, _bot_fixed_sets(preview))
	if distance > discard_distance:
		return false
	return MahjongRules.is_menzen(preview) \
		or _bot_preserves_yaku(seat, preview, _bot_table_view(seat, preview), distance)


func _take_bot_turn(seat: int) -> void:
	var state: Dictionary = game_state.player_states[seat]
	if state.get("drawn_tile", -1) != -1:
		var score: Dictionary = MahjongRules.evaluate_win(state, _win_context("tsumo", seat, -1))
		if score.legal and MahjongRules.score_meets_han_constraint(score, current_rules()):
			_settle_tsumo(seat, score)
			return
	var table := _bot_table_view(seat, state)
	if state.get("riichi", false):
		if not _try_bot_turn_kan(seat, state, 0):
			_discard_tile_from_state(seat, -1)
		return
	var choice := _choose_bot_discard(seat, state, table, not MahjongRules.is_menzen(state))
	if choice.is_empty() and not MahjongRules.is_menzen(state):
		choice = _choose_bot_discard(seat, state, table, false)
	if not choice.is_empty() and _try_bot_turn_kan(seat, state, choice.distance):
		return
	if choice.is_empty():
		game_state.turn_seat = -1
		game_state.message = "Bot has no legal tile to discard."
		return
	var double_riichi := bool(game_state.get("first_turn_uninterrupted", false)) and int(state.get("draw_count", 0)) == 1
	state.riichi_pending = _bot_wants_riichi(seat, state, choice, double_riichi)
	state.double_riichi_pending = state.riichi_pending and double_riichi
	_discard_tile_from_state(seat, choice.index)


func _bot_wants_riichi(seat: int, state: Dictionary, choice: Dictionary, double_riichi: bool) -> bool:
	if choice.distance != 0 or choice.ukeire == 0 or choice.danger > 0 or game_state.wall.size() < MAX_PLAYERS \
		or not MahjongRules.is_menzen(state) or state.get("drawn_tile", -1) == -1:
		return false
	if _riichi_requires_1000() and int(game_state.scores[seat]) < 1000:
		return false
	var allowed: Dictionary = current_rules().get("allowed_yaku", {})
	if not allowed.get("Double Riichi" if double_riichi else "Riichi", true):
		return false
	var waiting: Dictionary = state.duplicate()
	waiting.closed = MahjongRules.state_closed_tiles(state)
	waiting.closed.remove_at(state.closed.size() if choice.index == -1 else int(choice.index))
	waiting.drawn_tile = -1
	waiting.riichi = true
	waiting.double_riichi = double_riichi
	var waits: Array = MahjongRules.winning_tiles_for_player_state(waiting)
	if waits.has(choice.base):
		return false
	for tile in game_state.all_discards[seat]:
		if waits.has(MahjongRules.base_tile(tile)):
			return false
	for tile in choice.effective:
		if not waits.has(tile):
			continue
		var completed := _state_with_tile(waiting, tile)
		for win_type in ["ron", "tsumo"]:
			var context := _bot_future_win_context(win_type, seat, tile)
			if MahjongRules.can_win_with_yaku(completed, context):
				return true
	return false


func _is_bot_seat(seat: int) -> bool:
	for id in players:
		if players[id].seat == seat:
			return players[id].get("bot", false)
	return false


func _human_player_count() -> int:
	var count := 0
	for id in players:
		if players[id].seat >= 0 and not players[id].get("bot", false):
			count += 1
	return count


func _mark_current_humans_for_stats() -> void:
	for id in players:
		players[id].human = players[id].seat >= 0 and not bool(players[id].get("bot", false))


func _fill_empty_seats_with_bots() -> void:
	for seat in range(MAX_PLAYERS):
		var occupied := false
		for id in players:
			if int(players[id].seat) == seat:
				occupied = true
				break
		if occupied:
			continue
		var bot_id := -2 - seat
		while players.has(bot_id):
			bot_id -= MAX_PLAYERS
		players[bot_id] = {
			"name": "Bot %s" % MahjongRules.SEAT_NAMES[seat],
			"seat": seat,
			"bot": true,
			"human": false,
			"m_rating": 0
		}


func _remove_from_state_closed(state: Dictionary, tiles: Array) -> void:
	var combined: Array = MahjongRules.state_closed_tiles(state)
	combined = MahjongRules.remove_tiles_once(combined, tiles)
	state.drawn_tile = -1
	state.closed = MahjongRules.sorted_tiles(combined)


func _take_from_state_closed(state: Dictionary, tiles: Array) -> Array:
	var combined: Array = MahjongRules.state_closed_tiles(state)
	var taken: Array = []
	for tile in tiles:
		var index: int = _find_tile_prefer_exact_local(combined, tile)
		if index != -1:
			taken.append(combined[index])
			combined.remove_at(index)
	state.drawn_tile = -1
	state.closed = MahjongRules.sorted_tiles(combined)
	return taken


func _discard_violates_kuikae(state: Dictionary, tile_index: int) -> bool:
	var forbidden: Array = state.get("kuikae_forbidden", [])
	if forbidden.is_empty():
		return false
	var tile: int = -1
	if tile_index == -1:
		tile = int(state.get("drawn_tile", -1))
	else:
		var hand: Array = state.get("closed", [])
		if tile_index < 0 or tile_index >= hand.size():
			return true
		tile = int(hand[tile_index])
	if tile == -1:
		return true
	return forbidden.has(MahjongRules.base_tile(tile))


func _chi_options_with_discard(closed: Array, called_tile: int) -> Array:
	var options: Array = []
	for option in MahjongRules.chi_options(closed, called_tile):
		var from_hand: Array = option.duplicate()
		from_hand.erase(called_tile)
		var remaining: Array = MahjongRules.remove_tiles_once(closed, from_hand)
		var forbidden := _kuikae_forbidden_bases(called_tile, option)
		if remaining.any(func(tile): return not forbidden.has(MahjongRules.base_tile(tile))):
			options.append(option)
	return options


func _can_pon_with_discard(closed: Array, called_tile: int) -> bool:
	var called_base: int = MahjongRules.base_tile(called_tile)
	return MahjongRules.can_pon(closed, called_tile) \
		and closed.any(func(tile): return MahjongRules.base_tile(tile) != called_base)


func _kuikae_forbidden_bases(called_tile: int, meld_tiles: Array) -> Array[int]:
	var called_base: int = MahjongRules.base_tile(called_tile)
	var forbidden: Array[int] = [called_base]
	var first: int = MahjongRules.base_tile(meld_tiles.front())
	var last: int = MahjongRules.base_tile(meld_tiles.back())
	if first != last:
		if called_base == first and last % 9 < 8:
			forbidden.append(last + 1)
		elif called_base == last and first % 9 > 0:
			forbidden.append(first - 1)
	return forbidden


func _tile_from_state_closed_by_base(state: Dictionary, tile: int) -> int:
	var combined: Array = MahjongRules.state_closed_tiles(state)
	var index := _find_tile_prefer_exact_local(combined, tile)
	if index == -1:
		return -1
	return int(combined[index])


func _find_tile_prefer_exact_local(tiles: Array, wanted: int) -> int:
	var exact := tiles.find(wanted)
	if exact != -1:
		return exact
	var wanted_base: int = MahjongRules.base_tile(wanted)
	for i in range(tiles.size()):
		if MahjongRules.base_tile(tiles[i]) == wanted_base:
			return i
	return -1


func _discard_count_total() -> int:
	var total := 0
	for discards in game_state.get("discards", []):
		total += discards.size()
	return total


func _state_with_tile(state: Dictionary, tile: int) -> Dictionary:
	var copy: Dictionary = state.duplicate(true)
	copy.closed = MahjongRules.state_closed_tiles(state)
	copy.drawn_tile = -1
	copy.closed.append(tile)
	copy.closed = MahjongRules.sorted_tiles(copy.closed)
	return copy


func _win_context(win_type: String, winner_seat: int, loser_seat: int, winning_tile_override: int = -999) -> Dictionary:
	var winning_tile := -1
	var ippatsu := false
	if winning_tile_override != -999:
		winning_tile = winning_tile_override
	if win_type == "tsumo" and game_state.has("player_states") and winner_seat >= 0 and winning_tile_override == -999:
		winning_tile = game_state.player_states[winner_seat].get("drawn_tile", -1)
		ippatsu = game_state.player_states[winner_seat].get("ippatsu", false)
	elif win_type == "ron":
		if winning_tile_override == -999:
			winning_tile = game_state.get("last_discard", -1)
		if game_state.has("player_states") and winner_seat >= 0:
			ippatsu = game_state.player_states[winner_seat].get("ippatsu", false)
	return {
		"win_type": win_type,
		"winner_seat": winner_seat,
		"loser_seat": loser_seat,
		"winning_tile": winning_tile,
		"ippatsu": ippatsu,
		"haitei": win_type == "tsumo" and game_state.get("wall", []).is_empty() and not game_state.player_states[winner_seat].get("rinshan_draw", false),
		"houtei": win_type == "ron" and game_state.get("wall", []).is_empty(),
		"rinshan": win_type == "tsumo" and game_state.has("player_states") and winner_seat >= 0 and game_state.player_states[winner_seat].get("rinshan_draw", false),
		"chankan": win_type == "ron" and game_state.get("robbed_kan", false) \
			and loser_seat == game_state.get("last_discard_seat", -1) and winning_tile == game_state.get("last_discard", -1),
		"tenhou": win_type == "tsumo" and winner_seat == int(game_state.get("dealer_seat", 0)) and game_state.has("player_states") and game_state.player_states[winner_seat].get("draw_count", 0) == 1 and _discard_count_total() == 0,
		"chiihou": win_type == "tsumo" and winner_seat != int(game_state.get("dealer_seat", 0)) and game_state.get("first_turn_uninterrupted", false) and game_state.has("player_states") and game_state.player_states[winner_seat].get("draw_count", 0) == 1,
		"dora_indicators": game_state.get("dora_indicators", []).duplicate(),
		"ura_indicators": game_state.get("ura_indicators", []).duplicate(),
		"dealer_seat": int(game_state.get("dealer_seat", 0)),
		"seat_wind": (winner_seat - int(game_state.get("dealer_seat", 0)) + MAX_PLAYERS) % MAX_PLAYERS,
		"round_wind": 1 if int(game_state.get("hand_number", 0)) >= 4 else 0,
		"honba": int(game_state.get("honba", 0)),
		"rules": current_rules()
	}


func _can_act(peer_id: int) -> bool:
	if not game_state.has("started") or game_state.winner_seat != -1:
		return false
	if game_state.get("hand_complete", false):
		return false
	if not players.has(peer_id):
		return false
	var seat: int = players[peer_id].seat
	return seat >= 0 and seat == game_state.turn_seat and not _decision_has_expired(seat, Decision.DISCARD)


func _can_claim(peer_id: int) -> bool:
	if not players.has(peer_id):
		return false
	var seat: int = players[peer_id].seat
	return _can_seat_claim(seat) and not _decision_has_expired(seat, Decision.CLAIM)


func _can_seat_claim(seat: int) -> bool:
	return seat >= 0 \
		and game_state.get("last_discard", -1) != -1 \
		and seat != game_state.get("last_discard_seat", -1) \
		and not game_state.get("hand_complete", false) \
		and not game_state.get("game_over", false) \
		and not game_state.get("claim_passes", []).has(seat) \
		and not game_state.get("ron_claims", []).has(seat)


func _new_player_state() -> Dictionary:
	return {
		"closed": [],
		"drawn_tile": -1,
		"draw_count": 0,
		"melds": [],
		"concealed_kans": [],
		"meld_order_next": 0,
		"riichi": false,
		"riichi_pending": false,
		"riichi_discard_index": -1,
		"double_riichi": false,
		"double_riichi_pending": false,
		"ippatsu": false,
		"temporary_furiten": false,
		"riichi_furiten": false,
		"rinshan_draw": false,
		"kuikae_forbidden": []
	}


func _next_meld_order(state: Dictionary) -> int:
	var order := int(state.get("meld_order_next", 0))
	state.meld_order_next = order + 1
	return order


func _default_rules() -> Dictionary:
	return {
		"initial_points": 25000,
		"decision_seconds": 5,
		"reserve_seconds": 20,
		"game_length": "tonpuu",
		"final_dealer_stop": true,
		"tobi": true,
		"open_tanyao": true,
		"han_constraint": "1",
		"red_five_count": 3,
		"kan_dora_timing": "immediate",
		"nagashi_mangan_mode": "win",
		"head_bump": false,
		"triple_ron_abort": false,
		"abort_kyuushu_kyuuhai": false,
		"abort_suufon_renda": false,
		"abort_suukaikan": false,
		"abort_suucha_riichi": false,
		"nagashi_mangan": false,
		"allowed_yaku": _default_allowed_yaku()
	}


func _default_allowed_yaku() -> Dictionary:
	var allowed := {}
	for yaku_name in SELECTABLE_YAKU_NAMES:
		allowed[yaku_name] = true
	return allowed


func _normalized_rules(rules: Dictionary) -> Dictionary:
	var normalized: Dictionary = _default_rules()
	for key in rules:
		normalized[key] = rules[key]
	normalized.initial_points = max(0, int(normalized.get("initial_points", 25000)))
	normalized.decision_seconds = clampi(int(normalized.decision_seconds), 5, 60)
	normalized.reserve_seconds = clampi(int(normalized.reserve_seconds), 10, 300)
	normalized.game_length = "hanchan" if str(normalized.get("game_length", "tonpuu")) == "hanchan" else "tonpuu"
	normalized.final_dealer_stop = bool(normalized.get("final_dealer_stop", true))
	normalized.tobi = bool(normalized.get("tobi", true))
	normalized.open_tanyao = bool(normalized.get("open_tanyao", true))
	var constraint: String = str(normalized.get("han_constraint", "1"))
	if not ["1", "2", "3", "4", "mangan", "haneman", "baiman", "sanbaiman", "yakuman"].has(constraint):
		constraint = "1"
	normalized.han_constraint = constraint
	var red_count: int = int(normalized.get("red_five_count", 3))
	normalized.red_five_count = 4 if red_count >= 4 else (0 if red_count <= 0 else 3)
	normalized.kan_dora_timing = "after_discard" if str(normalized.get("kan_dora_timing", "immediate")) == "after_discard" else "immediate"
	normalized.nagashi_mangan_mode = "draw" if str(normalized.get("nagashi_mangan_mode", "win")) == "draw" else "win"
	normalized.head_bump = bool(normalized.get("head_bump", false))
	normalized.triple_ron_abort = bool(normalized.get("triple_ron_abort", false))
	normalized.abort_kyuushu_kyuuhai = bool(normalized.get("abort_kyuushu_kyuuhai", false))
	normalized.abort_suufon_renda = bool(normalized.get("abort_suufon_renda", false))
	normalized.abort_suukaikan = bool(normalized.get("abort_suukaikan", false))
	normalized.abort_suucha_riichi = bool(normalized.get("abort_suucha_riichi", false))
	normalized.nagashi_mangan = bool(normalized.get("nagashi_mangan", false))
	var allowed: Dictionary = _default_allowed_yaku()
	var provided_allowed: Dictionary = normalized.get("allowed_yaku", {})
	for yaku_name in SELECTABLE_YAKU_NAMES:
		allowed[yaku_name] = bool(provided_allowed.get(yaku_name, true))
	normalized.allowed_yaku = allowed
	return normalized


func _initial_scores(rules: Dictionary) -> Array:
	var scores: Array[int] = []
	for _seat in range(MAX_PLAYERS):
		scores.append(int(rules.get("initial_points", 25000)))
	return scores


func _match_in_progress() -> bool:
	return game_state.get("started", false) and not game_state.get("game_over", false)


func _remove_bots() -> void:
	for id in players.keys():
		if players[id].get("bot", false):
			players.erase(id)


func _disconnected_player_id_for_device(remote_device_id: String, seat: int) -> int:
	for id in players:
		if bool(players[id].get("disconnected", false)) and str(players[id].get("device_id", "")) == remote_device_id \
				and players[id].seat == seat:
			return int(id)
	return 0


func _match_player_ratings() -> Array:
	var ratings := [0, 0, 0, 0]
	for id in players:
		var seat := int(players[id].get("seat", -1))
		if seat >= 0 and seat < MAX_PLAYERS:
			ratings[seat] = int(players[id].get("m_rating", 0)) if bool(players[id].get("human", false)) else 0
	return ratings


func _match_player_devices() -> Array:
	var devices := ["", "", "", ""]
	for id in players:
		var seat := int(players[id].get("seat", -1))
		if seat >= 0 and seat < MAX_PLAYERS:
			devices[seat] = str(players[id].get("device_id", "")) if bool(players[id].get("human", false)) else "bot-%d" % seat
	return devices


func _broadcast_lobby() -> void:
	client_receive_lobby.rpc(players)


func current_m_rating() -> int:
	return _m_rating_from_stats(_load_stats())


func play_stats_summary_items() -> Array[Dictionary]:
	var stats := _load_stats()
	var matches := int(stats.get("matches", 0))
	var hand_rounds := int(stats.get("hand_rounds", 0))
	var win_hands := int(stats.get("win_hands", 0))
	var deal_in_hands := int(stats.get("deal_in_hands", 0))
	var placement_sum := int(stats.get("placement_sum", 0))
	var win_points_sum := int(stats.get("win_points_sum", 0))
	var win_points_count := int(stats.get("win_points_count", 0))
	var final_points_sum := int(stats.get("final_points_sum", 0))
	return [
		{"label": "M.Rating", "value": "%d" % current_m_rating()},
		{"label": "Matches", "value": "%d" % matches},
		{"label": "Win rate", "value": _format_percent(win_hands, hand_rounds)},
		{"label": "Deal-in rate", "value": _format_percent(deal_in_hands, hand_rounds)},
		{"label": "Average placement", "value": _format_average(placement_sum, matches)},
		{"label": "Average win points", "value": _format_integer_average(win_points_sum, win_points_count)},
		{"label": "Average final points", "value": _format_integer_average(final_points_sum, matches)}
	]


func _m_rating_from_stats(stats: Dictionary) -> int:
	var recent: Array = stats.get("recent_matches", [])
	var placement_part := _m_rating_placement_part(recent, stats)
	var points_part := _m_rating_points_part(recent, stats)
	var efficiency_part := _m_rating_efficiency_part(stats)
	var versus_part := _m_rating_versus_part(recent)
	var reward_part: int = mini(100, int(stats.get("yakuman_count", 0)))
	return placement_part + points_part + efficiency_part + versus_part + reward_part


func _m_rating_decay(stats: Dictionary) -> float:
	return float(mini(100, maxi(0, int(stats.get("matches", 0))))) / 100.0


func _m_rating_placement_part(recent: Array, stats: Dictionary) -> int:
	var sum_recent := 0.0
	for entry in recent:
		var placement := int(entry.get("placement", 4))
		match placement:
			1:
				sum_recent += 15.0
			2:
				sum_recent += 11.25
			3:
				sum_recent += 7.5
			_:
				sum_recent += 3.75
	var cumulative_bonus := 0.0
	var matches := int(stats.get("matches", 0))
	if matches > 0:
		var average_placement := float(int(stats.get("placement_sum", 0))) / float(matches)
		cumulative_bonus = (4375.0 - 875.0 * average_placement) * _m_rating_decay(stats)
	return clampi(int(floor(sum_recent + cumulative_bonus)), 0, 5000)


func _m_rating_points_part(recent: Array, stats: Dictionary) -> int:
	var sum_recent := 0
	for entry in recent:
		sum_recent += maxi(0, int(floor(float(int(entry.get("final_points", 0)) - 25000) / 1600.0)))
	var base := mini(1500, sum_recent)
	var matches := int(stats.get("matches", 0))
	var average_final_points := 0.0
	if matches > 0:
		average_final_points = float(int(stats.get("final_points_sum", 0))) / float(matches)
	var average_bonus: float = clamp((average_final_points - 25000.0) * 35.0 / 125.0, 0.0, 3500.0) * _m_rating_decay(stats)
	return clampi(int(floor(float(base) + average_bonus)), 0, 5000)


func _m_rating_efficiency_part(stats: Dictionary) -> int:
	var hand_rounds := int(stats.get("hand_rounds", 0))
	var win_rate := 0.0
	var deal_in_rate := 0.0
	if hand_rounds > 0:
		win_rate = float(int(stats.get("win_hands", 0))) / float(hand_rounds)
		deal_in_rate = float(int(stats.get("deal_in_hands", 0))) / float(hand_rounds)
	var b: float = min(1000.0, 80.0 * max(0.0, win_rate * 100.0 - 15.0))
	var c: float = min(1000.0, 62.5 * max(0.0, 20.0 - deal_in_rate * 100.0))
	return clampi(int(round((b + c) * 1.5 * _m_rating_decay(stats))), 0, 3000)


func _m_rating_versus_part(recent: Array) -> int:
	var total := 0
	var counts_by_device := {}
	for entry in recent:
		var opponents: Array = entry.get("versus_opponents", [])
		if opponents.is_empty():
			total += int(entry.get("versus_bonus", 0))
			continue
		for opponent in opponents:
			var remote_device_id := str(opponent.get("device_id", ""))
			if remote_device_id.is_empty():
				continue
			var used := int(counts_by_device.get(remote_device_id, 0))
			if used >= 5:
				continue
			counts_by_device[remote_device_id] = used + 1
			total += int(opponent.get("bonus", 0))
	return clampi(total, 0, 6000)


func _maybe_record_stats_from_state() -> void:
	if not multiplayer.is_server():
		return
	if not _stats_match_is_eligible():
		return
	if not game_state.get("hand_complete", false):
		return
	var hand_key := "%s:%d" % [str(game_state.get("stats_match_id", "")), int(game_state.get("hand_serial", 0))]
	if not recorded_stat_hands.has(hand_key):
		_dispatch_stat_deltas("hand")
		recorded_stat_hands[hand_key] = true
	if game_state.get("game_over", false):
		var match_key := str(game_state.get("stats_match_id", ""))
		if not match_key.is_empty() and not recorded_stat_matches.has(match_key):
			_dispatch_stat_deltas("match")
			recorded_stat_matches[match_key] = true


func _stats_match_is_eligible() -> bool:
	return true


func _dispatch_stat_deltas(kind: String) -> void:
	for id in players:
		if not bool(players[id].get("human", false)):
			continue
		var seat := int(players[id].get("seat", -1))
		if seat < 0:
			continue
		var delta := _completed_hand_stat_delta(seat) if kind == "hand" else _completed_match_stat_delta(seat)
		if delta.is_empty():
			continue
		_deliver_or_queue_stat_delta(int(id), delta)


func _completed_hand_stat_delta(seat: int) -> Dictionary:
	if not game_state.has("player_states"):
		return {}
	var state: Dictionary = game_state.player_states[seat]
	var delta := _empty_stat_delta()
	_stats_inc(delta, "hand_rounds")
	if _local_player_chomboed(seat):
		_stats_inc(delta, "chombo_hands")
	if bool(state.get("riichi", false)) or bool(state.get("double_riichi", false)):
		_stats_inc(delta, "riichi_hands")
	var winner_seats: Array = game_state.get("winner_seats", [])
	if winner_seats.has(seat):
		_stats_inc(delta, "win_hands")
		_stats_inc(delta, "legal_win_hands_total")
		var win_type := str(game_state.get("win_type", ""))
		if win_type == "tsumo" or win_type == "nagashi_mangan":
			_stats_inc(delta, "tsumo_win_hands")
		if bool(state.get("riichi", false)) or bool(state.get("double_riichi", false)):
			_stats_inc(delta, "riichi_win_hands")
		elif MahjongRules.is_menzen(state):
			_stats_inc(delta, "damaten_win_hands")
		else:
			_stats_inc(delta, "open_win_hands")
		var score: Dictionary = _score_for_winner(seat)
		_record_win_score_stats(delta, score, state)
	if int(game_state.get("loser_seat", -1)) == seat and str(game_state.get("win_type", "")) == "ron":
		_stats_inc(delta, "deal_in_hands")
	return delta


func _local_player_chomboed(seat: int) -> bool:
	if int(game_state.get("chombo_seat", -1)) == seat:
		return true
	var ron_chombo_claims: Dictionary = game_state.get("ron_chombo_claims", {})
	return ron_chombo_claims.has(seat) or ron_chombo_claims.has(str(seat))


func _score_for_winner(seat: int) -> Dictionary:
	var scores: Dictionary = game_state.get("win_scores", {})
	if scores.has(str(seat)):
		return scores[str(seat)]
	if int(game_state.get("winner_seat", -1)) == seat:
		return game_state.get("score", {})
	return {}


func _record_win_score_stats(stats: Dictionary, score: Dictionary, state: Dictionary) -> void:
	var payments: Array = score.get("payments", [])
	var gained := 0
	for payment in payments:
		gained += int(payment)
	_stats_add(stats, "win_points_sum", gained)
	_stats_inc(stats, "win_points_count")
	_stats_add(stats, "win_turn_sum", int(state.get("draw_count", 0)))
	_stats_inc(stats, "win_turn_count")
	var yaku_counts: Dictionary = stats.get("yaku_counts", {})
	for item in score.get("yaku", []):
		var name := str(item.get("name", ""))
		if name.is_empty() or name == "Dora":
			continue
		yaku_counts[name] = int(yaku_counts.get(name, 0)) + 1
		if int(item.get("yakuman", 0)) > 0:
			_stats_add(stats, "yakuman_count", int(item.get("yakuman", 0)))
	stats.yaku_counts = yaku_counts


func _empty_stat_delta() -> Dictionary:
	var delta := _default_stats()
	for key in delta:
		if key == "yaku_counts":
			delta[key] = {}
		elif key == "recent_matches":
			delta[key] = []
		else:
			delta[key] = 0
	return delta


func _deliver_or_queue_stat_delta(peer_id: int, delta: Dictionary) -> void:
	if peer_id == multiplayer.get_unique_id():
		_apply_stats_delta(delta)
		return
	if peer_id > 0 and players.has(peer_id) and not bool(players[peer_id].get("disconnected", false)):
		client_apply_stat_delta.rpc_id(peer_id, delta)
		return
	var remote_device_id := ""
	if players.has(peer_id):
		remote_device_id = str(players[peer_id].get("device_id", ""))
	if remote_device_id.is_empty():
		return
	if not pending_stat_events.has(remote_device_id):
		pending_stat_events[remote_device_id] = []
	pending_stat_events[remote_device_id].append(delta)


func _flush_pending_stat_events(remote_device_id: String, peer_id: int) -> void:
	if not pending_stat_events.has(remote_device_id):
		return
	for delta in pending_stat_events[remote_device_id]:
		client_apply_stat_delta.rpc_id(peer_id, delta)
	pending_stat_events.erase(remote_device_id)


func _apply_stats_delta(delta: Dictionary) -> void:
	if not local_stats_enabled:
		return
	var stats := _load_stats()
	for key in delta:
		if key == "yaku_counts":
			var yaku_counts: Dictionary = stats.get("yaku_counts", {})
			var delta_yaku: Dictionary = delta.get("yaku_counts", {})
			for yaku_name in delta_yaku:
				yaku_counts[yaku_name] = int(yaku_counts.get(yaku_name, 0)) + int(delta_yaku[yaku_name])
			stats.yaku_counts = yaku_counts
		elif key == "recent_matches":
			var recent: Array = stats.get("recent_matches", [])
			for entry in delta.get("recent_matches", []):
				recent.append(entry)
			while recent.size() > 100:
				recent.pop_front()
			stats.recent_matches = recent
		else:
			_stats_add(stats, str(key), int(delta[key]))
	_save_stats(stats)
	_publish_current_m_rating()
	stats_changed.emit()


func _publish_current_m_rating() -> void:
	if not is_network_active():
		return
	var rating := current_m_rating()
	if multiplayer.is_server():
		var id := multiplayer.get_unique_id()
		if players.has(id):
			players[id].m_rating = rating
			_broadcast_lobby()
	else:
		server_update_m_rating.rpc_id(1, rating)


func _completed_match_stat_delta(seat: int) -> Dictionary:
	var delta := _empty_stat_delta()
	_stats_inc(delta, "matches")
	var scores: Array = game_state.get("scores", [])
	var final_points := 0
	if seat < scores.size():
		final_points = int(scores[seat])
		_stats_add(delta, "final_points_sum", final_points)
	var placement := _placement_for_seat(seat, scores)
	_stats_add(delta, "placement_sum", placement)
	_stats_inc(delta, "placement_%d" % placement)
	var versus_entries := _versus_rating_entries_for_seat(seat, scores)
	delta.recent_matches = [{
		"placement": placement,
		"final_points": final_points,
		"versus_bonus": _sum_versus_entries(versus_entries),
		"versus_opponents": versus_entries
	}]
	return delta


func _placement_for_seat(seat: int, scores: Array) -> int:
	if seat < 0 or seat >= scores.size():
		return 4
	var placement := 1
	for other in range(scores.size()):
		if other == seat:
			continue
		if int(scores[other]) > int(scores[seat]):
			placement += 1
		elif int(scores[other]) == int(scores[seat]) and other < seat:
			placement += 1
	return clampi(placement, 1, 4)


func _versus_rating_entries_for_seat(seat: int, scores: Array) -> Array:
	var ratings: Array = game_state.get("match_player_ratings", [0, 0, 0, 0])
	var devices: Array = game_state.get("match_player_devices", ["", "", "", ""])
	var my_rating := int(ratings[seat]) if seat >= 0 and seat < ratings.size() else 0
	var my_placement := _placement_for_seat(seat, scores)
	var entries := []
	for other in range(MAX_PLAYERS):
		if other == seat:
			continue
		if _placement_for_seat(other, scores) <= my_placement:
			continue
		var other_rating := int(ratings[other]) if other < ratings.size() else 0
		if other_rating > my_rating:
			var other_device := str(devices[other]) if other < devices.size() else ""
			if other_device.is_empty():
				continue
			entries.append({
				"device_id": other_device,
				"bonus": maxi(20, int(abs(other_rating - my_rating) / 5.0))
			})
	return entries


func _sum_versus_entries(entries: Array) -> int:
	var total := 0
	for entry in entries:
		total += int(entry.get("bonus", 0))
	return total


func _load_stats() -> Dictionary:
	var stats := _default_stats()
	if not local_stats_enabled:
		return stats
	var config := ConfigFile.new()
	config.load(STATS_PATH)
	for key in stats:
		if key == "yaku_counts":
			stats[key] = config.get_value("stats", key, {})
		elif key == "recent_matches":
			stats[key] = config.get_value("stats", key, [])
		else:
			stats[key] = int(config.get_value("stats", key, stats[key]))
	return stats


func _save_stats(stats: Dictionary) -> void:
	var config := ConfigFile.new()
	config.load(STATS_PATH)
	for key in _stat_definitions():
		config.set_value("definitions", key, _stat_definitions()[key])
	for key in stats:
		config.set_value("stats", key, stats[key])
	config.save(STATS_PATH)


func _default_stats() -> Dictionary:
	return {
		"matches": 0,
		"hand_rounds": 0,
		"riichi_hands": 0,
		"legal_win_hands_total": 0,
		"riichi_win_hands": 0,
		"damaten_win_hands": 0,
		"open_win_hands": 0,
		"tsumo_win_hands": 0,
		"win_hands": 0,
		"deal_in_hands": 0,
		"chombo_hands": 0,
		"placement_1": 0,
		"placement_2": 0,
		"placement_3": 0,
		"placement_4": 0,
		"placement_sum": 0,
		"win_points_sum": 0,
		"win_points_count": 0,
		"final_points_sum": 0,
		"yakuman_count": 0,
		"win_turn_sum": 0,
		"win_turn_count": 0,
		"yaku_counts": {},
		"recent_matches": []
	}


func _stat_definitions() -> Dictionary:
	return {
		"scope": "All completed matches are counted, including single-player matches with bots. East-only and hanchan matches are combined.",
		"matches": "Completed eligible matches.",
		"hand_rounds": "Completed hands/rounds, including honba repeats.",
		"riichi_rate": "riichi_hands / hand_rounds.",
		"riichi_win_rate": "riichi_win_hands / legal_win_hands_total.",
		"damaten_win_rate": "damaten_win_hands / legal_win_hands_total.",
		"open_win_rate": "open_win_hands / legal_win_hands_total.",
		"tsumo_win_rate": "tsumo_win_hands / legal_win_hands_total.",
		"win_rate": "win_hands / hand_rounds.",
		"deal_in_rate": "deal_in_hands / hand_rounds.",
		"chombo_hands": "False win / chombo count for this player.",
		"placements": "placement_1 through placement_4 count final placement frequency. Ties are broken by lower seat index.",
		"average_placement": "placement_sum / matches.",
		"average_win_points": "win_points_sum / win_points_count. Points gained from opponents, excluding riichi sticks.",
		"average_final_points": "final_points_sum / matches.",
		"yaku_counts": "Win count by non-dora yaku name, including non-counted yakuman names.",
		"yakuman_count": "Total yakuman units won. Double yakuman counts as two; compound yakuman add together.",
		"average_win_turn": "win_turn_sum / win_turn_count. Uses the winner state's draw_count as the hand turn count.",
		"recent_matches": "Most recent 100 match results used by M.Rating. Each entry stores placement, final_points, versus_bonus, and versus_opponents with device_id.",
		"m_rating": "Placement part + point part + efficiency/defense part + versus-rating part + min(100, yakuman_count). Cumulative placement and final-point bonuses use min(100, matches) / 100 decay. Efficiency/defense uses 1.5x weight with the same decay. Bots are treated as 0 rating."
	}


func _stats_inc(stats: Dictionary, key: String) -> void:
	_stats_add(stats, key, 1)


func _stats_add(stats: Dictionary, key: String, amount: int) -> void:
	stats[key] = int(stats.get(key, 0)) + amount


func _format_percent(numerator: int, denominator: int) -> String:
	if denominator <= 0:
		return "0.000%"
	return "%.3f%%" % (float(numerator) * 100.0 / float(denominator))


func _format_average(numerator: int, denominator: int) -> String:
	if denominator <= 0:
		return "0.00"
	return "%.2f" % (float(numerator) / float(denominator))


func _format_integer_average(numerator: int, denominator: int) -> String:
	if denominator <= 0:
		return "0"
	return "%d" % int(round(float(numerator) / float(denominator)))


func _broadcast_chat(peer_id: int, message: String) -> void:
	var name := player_name
	if players.has(peer_id):
		name = str(players[peer_id].get("name", player_name))
	var clean_message := _single_line_message(message)
	if clean_message.is_empty():
		return
	_emit_formatted_log("[%s] : %s" % [name, clean_message])


func _broadcast_state() -> void:
	if not multiplayer.is_server():
		return
	_refresh_decision_clocks()
	_refresh_settlement_timer()
	var snapshots := {}
	if is_spectating():
		spectator_table_state = _public_state_snapshot(false, true)
		snapshots["spectator"] = spectator_table_state
	state_changed.emit()
	_maybe_record_stats_from_state()
	for id in players:
		var peer_id := int(id)
		if peer_id == 1 or peer_id < 0:
			continue
		var player: Dictionary = players[peer_id]
		var watching: bool = player.get("spectating", false)
		if player.seat < 0 and not watching and game_state.has("player_states"):
			continue
		var agent: bool = player.get("agent_client", false)
		var view := "agent" if agent else ("spectator" if watching else "player")
		if not snapshots.has(view):
			snapshots[view] = _public_state_snapshot(agent, view == "spectator")
		var snapshot := _snapshot_for_seat(snapshots[view], player.seat)
		if agent and snapshot.has("decision_clock"):
			snapshot = _mask_agent_claim_clocks(snapshot, player.seat)
		_send_state_update(peer_id, snapshot)


func _mask_agent_claim_clocks(source: Dictionary, viewer_seat: int) -> Dictionary:
	var snapshot := source.duplicate()
	var decision: Dictionary = source.decision_clock.duplicate()
	var clocks: Array = decision.seats.duplicate()
	var turn: int = snapshot.get("turn_seat", -1)
	for seat in range(clocks.size()):
		# Another seat's private call window can signal a concealed hand pattern.
		if seat != viewer_seat and seat != turn:
			clocks[seat] = {"active": false, "free_ms": 0, "reserve_ms": 0}
	decision.seats = clocks
	snapshot.decision_clock = decision
	return snapshot


func _send_state_update(peer_id: int, snapshot: Dictionary) -> void:
	var previous: Dictionary = sent_state_by_peer.get(peer_id, {})
	# The full snapshot and patches share an ordered reliable channel.
	if previous.is_empty() or previous.get("stats_match_id") != snapshot.get("stats_match_id") \
			or previous.get("hand_serial") != snapshot.get("hand_serial") \
			or not previous.has("player_states") or not snapshot.has("player_states") \
			or previous.player_states.size() != snapshot.player_states.size():
		next_snapshot_epoch += 1
		if rpc_id(peer_id, &"client_receive_state", snapshot, next_snapshot_epoch) == OK:
			sent_snapshot_epoch[peer_id] = next_snapshot_epoch
			sent_state_by_peer[peer_id] = snapshot.duplicate(true)
		return

	# Diff the already-masked view for this recipient, including when a hand is revealed.
	var fields := {}
	var removed := []
	var seat_states := {}
	for key in snapshot:
		if key != "player_states" and (not previous.has(key) or previous[key] != snapshot[key]):
			fields[key] = snapshot[key]
	for key in previous:
		if not snapshot.has(key):
			removed.append(key)
	for seat in range(snapshot.player_states.size()):
		if previous.player_states[seat] != snapshot.player_states[seat]:
			seat_states[seat] = snapshot.player_states[seat]
	if fields.is_empty() and removed.is_empty() and seat_states.is_empty():
		return
	if rpc_id(peer_id, &"client_receive_state_patch", fields, removed, seat_states, sent_snapshot_epoch[peer_id]) == OK:
		# Keep the baseline detached from the mutable authoritative state.
		_apply_state_patch(previous, fields.duplicate(true), removed, seat_states.duplicate(true))


func _apply_state_patch(state: Dictionary, fields: Dictionary, removed: Array, seat_states: Dictionary) -> void:
	for key in removed:
		state.erase(key)
	state.merge(fields, true)
	if not seat_states.is_empty():
		var seats: Array = state.player_states.duplicate()
		for seat in seat_states:
			seats[seat] = seat_states[seat]
		state.player_states = seats


func _hidden_state_copy(viewer_seat: int) -> Dictionary:
	return _snapshot_for_seat(_public_state_snapshot(), viewer_seat).duplicate(true)


func _snapshot_for_seat(public_state: Dictionary, seat: int) -> Dictionary:
	if not public_state.has("player_states") or seat < 0 or seat >= public_state.player_states.size():
		return public_state
	var snapshot := public_state.duplicate()
	snapshot.player_states = public_state.player_states.duplicate()
	snapshot.player_states[seat] = game_state.player_states[seat]
	return snapshot


func _public_state_snapshot(agent_view := false, reveal_all_hands := false) -> Dictionary:
	# Only the per-recipient hand differs. RPC serializes this view before it returns.
	var public_state := game_state.duplicate()
	if not agent_view:
		# Desktop clients and bots only need the latest discard event.
		public_state.erase("discard_history")
	if not public_state.has("player_states"):
		return public_state
	var states: Array = []
	for seat in range(game_state.player_states.size()):
		var state: Dictionary = game_state.player_states[seat]
		if not reveal_all_hands:
			state = state.duplicate()
			if agent_view or not _seat_hand_is_public(seat):
				state.closed = _hidden_tiles(state.closed.size())
				state.drawn_tile = -2 if state.drawn_tile != -1 else -1
			state.concealed_kans = state.concealed_kans.map(_public_concealed_kan)
			state.erase("temporary_furiten")
			state.erase("riichi_furiten")
		states.append(state)
	public_state.player_states = states
	if game_state.get("hand_complete", false):
		var winning_tiles := {}
		match game_state.get("win_type", ""):
			"tsumo":
				for seat in game_state.get("winner_seats", []):
					winning_tiles[str(seat)] = game_state.player_states[seat].drawn_tile
			"ron":
				for seat in game_state.get("winner_seats", []):
					winning_tiles[str(seat)] = game_state.last_discard
		if not winning_tiles.is_empty():
			public_state.winning_tiles = winning_tiles
	if not game_state.get("pending_chi", {}).is_empty():
		public_state.pending_chi = {"seat": game_state.pending_chi.seat}
	public_state.wall = _hidden_tiles(game_state.get("wall", []).size())
	public_state.rinshan_tiles = _hidden_tiles(game_state.get("rinshan_tiles", []).size())
	public_state.dead_wall_fill = _hidden_tiles(game_state.get("dead_wall_fill", []).size())
	public_state.dora_indicator_pool = _hidden_tiles(game_state.get("dora_indicator_pool", []).size())
	public_state.ura_indicator_pool = _hidden_tiles(game_state.get("ura_indicator_pool", []).size())
	if not _ura_indicators_are_public():
		public_state.ura_indicators = _hidden_tiles(game_state.get("ura_indicators", []).size())
	return public_state


func _public_concealed_kan(meld: Dictionary) -> Dictionary:
	var visible := meld.duplicate(true)
	visible.tiles[0] = -2
	visible.tiles[-1] = -2
	return visible


func _seat_hand_is_public(seat: int) -> bool:
	if game_state.get("winner_seats", []).has(seat):
		return true
	if game_state.get("ron_display_seats", []).has(seat):
		return true
	if int(game_state.get("winner_seat", -1)) == seat:
		return true
	if int(game_state.get("chombo_seat", -1)) == seat:
		return true
	if game_state.get("draw_tenpai_seats", []).has(seat):
		return true
	if game_state.get("draw_reveal_seats", []).has(seat):
		return true
	if game_state.get("kyuushu_reveal_seats", []).has(seat):
		return true
	return false


func _ura_indicators_are_public() -> bool:
	return bool(game_state.get("show_ura_indicators", false))


func _hidden_tiles(count: int) -> Array:
	var result: Array = []
	result.resize(count)
	result.fill(-2)
	return result


func _reset_lobby() -> void:
	sent_state_by_peer.clear()
	sent_snapshot_epoch.clear()
	players = {}
	last_error = ""


func _on_peer_connected(id: int) -> void:
	if multiplayer.is_server():
		_emit_log("Peer %d connected." % id)


func _on_peer_disconnected(id: int) -> void:
	sent_state_by_peer.erase(id)
	sent_snapshot_epoch.erase(id)
	if multiplayer.is_server() and players.has(id):
		var name: String = players[id].name
		if _match_in_progress() and players[id].seat >= 0:
			var replacement: Dictionary = players[id]
			replacement.bot = true
			replacement.disconnected = true
			players.erase(id)
			var bot_id := -1000 - int(replacement.seat)
			while players.has(bot_id):
				bot_id -= MAX_PLAYERS
			players[bot_id] = replacement
			_notify_peer_departure.call_deferred(multiplayer.multiplayer_peer, "%s disconnected. A bot will play that seat until reconnect." % name, true)
		else:
			if _match_in_progress() and players[id].get("spectating", false):
				disconnected_spectators[players[id].device_id] = players[id].get("agent_client", false)
			players.erase(id)
			_notify_peer_departure.call_deferred(multiplayer.multiplayer_peer, "%s left." % name, false)


func _notify_peer_departure(peer: MultiplayerPeer, message: String, advance_game: bool) -> void:
	# Send updates after ENet finishes processing peer departures for this frame.
	if multiplayer.multiplayer_peer != peer or not is_network_active():
		return
	_emit_log(message)
	if advance_game:
		_advance_bot_play()
		_broadcast_state()
	_broadcast_lobby()


func _on_connected_to_server() -> void:
	var match_id := resume_match_id if reconnecting else ""
	var seat := resume_seat if reconnecting else -1
	server_register_player.rpc_id(1, player_name, current_m_rating(), device_id(), match_id, seat, local_agent_client)
	_emit_log("Connected to host.")


func _on_connection_failed() -> void:
	if reconnecting:
		_retry_reconnect()
	else:
		_report_join_error("Connection failed.")


func _report_join_error(message: String) -> void:
	close_connection()
	last_error = message
	_emit_log(message, false)
	lobby_changed.emit()


func _on_server_disconnected() -> void:
	_emit_log("Disconnected from host.", false)
	if not resume_match_id.is_empty():
		_retry_reconnect()
	else:
		close_connection()


func _emit_log(message: String, forward_to_clients: bool = true) -> void:
	_emit_formatted_log("[System] : %s" % _single_line_message(message), forward_to_clients)


func _emit_formatted_log(message: String, forward_to_clients: bool = true) -> void:
	log_added.emit(message)
	if forward_to_clients and is_network_active() and multiplayer.is_server():
		client_log.rpc(message)


func _single_line_message(message: String) -> String:
	return message.strip_edges().replace("\r", " ").replace("\n", " ")
