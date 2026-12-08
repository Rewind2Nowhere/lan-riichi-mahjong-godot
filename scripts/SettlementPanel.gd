extends PanelContainer

signal continue_pressed

const TEXT := Color(0.91, 0.94, 0.93)
const MUTED := Color(0.68, 0.76, 0.74)
const GAIN := Color(0.54, 0.84, 0.67)
const LOSS := Color(0.99, 0.65, 0.62)
const WIN_TILE := Color(1.0, 0.58, 0.58)

var title: Label
var subtitle: Label
var details: VBoxContainer
var hand_summary: VBoxContainer
var match_summary: VBoxContainer
var header: HBoxContainer
var actions: HBoxContainer
var footer: Button
var waiting: Label
var seat_names: Array = []
var match_finished := false


func _ready() -> void:
	var panel := StyleBoxFlat.new()
	panel.bg_color = Color(0.075, 0.103, 0.105, 0.98)
	panel.border_color = Color(0.23, 0.34, 0.34)
	panel.set_border_width_all(1)
	panel.set_corner_radius_all(12)
	panel.content_margin_left = 24
	panel.content_margin_right = 24
	panel.content_margin_top = 12
	panel.content_margin_bottom = 12
	add_theme_stylebox_override("panel", panel)

	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 8)
	add_child(column)

	header = HBoxContainer.new()
	header.add_theme_constant_override("separation", 12)
	column.add_child(header)
	title = _label(header, "", 26)
	title.autowrap_mode = TextServer.AUTOWRAP_OFF
	subtitle = _label(header, "", 16, MUTED)
	subtitle.autowrap_mode = TextServer.AUTOWRAP_OFF
	subtitle.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	subtitle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	actions = HBoxContainer.new()
	actions.add_theme_constant_override("separation", 10)
	header.add_child(actions)
	waiting = _label(actions, "", 14, MUTED)
	waiting.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	waiting.autowrap_mode = TextServer.AUTOWRAP_OFF
	footer = Button.new()
	footer.custom_minimum_size = Vector2(128, 32)
	footer.pressed.connect(func(): continue_pressed.emit())
	actions.add_child(footer)
	column.add_child(HSeparator.new())

	var body := HBoxContainer.new()
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 16)
	column.add_child(body)
	details = _result_column(body, 1.16)
	hand_summary = _result_column(body, 1.75)
	match_summary = _result_column(body, 0.78)


func _result_column(body: HBoxContainer, weight: float) -> VBoxContainer:
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_stretch_ratio = weight
	body.add_child(scroll)
	var content := VBoxContainer.new()
	content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content.add_theme_constant_override("separation", 5)
	scroll.add_child(content)
	return content


func show_result(state: Dictionary, can_continue: bool, tile_texture: Callable) -> void:
	for column in [details, hand_summary, match_summary]:
		for child in column.get_children():
			column.remove_child(child)
			child.queue_free()

	var scores: Array = state.scores
	var hand_start: Dictionary = state.get("hand_start", {})
	var starting_scores: Array = hand_start.get("scores", scores)
	seat_names = hand_start.get("players", [])
	var finished: bool = state.get("game_over", false)
	match_finished = finished
	subtitle.text = NetworkGame.displayed_round_label()
	title.text = _result_title(state)
	var breakdown: Dictionary = state.get("settlement_breakdown", {})
	_append_outcome(state, tile_texture, breakdown.get("wins", {}))
	_append_riichi_events(breakdown.get("riichi", []))

	hand_summary.get_parent().show()
	match_summary.get_parent().visible = finished
	_label(hand_summary, "Hand settlement", 16)
	var amounts := _settlement_amounts(breakdown)
	var grid := _score_grid(hand_summary, ["Player", "Base", "Honba", "Riichi", "Other", "Change", "Points"])
	for seat in range(4):
		var delta: int = int(scores[seat]) - int(starting_scores[seat])
		var item: Dictionary = amounts[seat]
		var other: int = delta - int(item.base) - int(item.honba) - int(item.riichi)
		_grid_player(grid, seat)
		for value in [item.base, item.honba, item.riichi, other, delta]:
			_grid_value(grid, _signed(value), GAIN if value > 0 else (LOSS if value < 0 else MUTED))
		_grid_value(grid, str(scores[seat]))

	if finished:
		_label(match_summary, "Final standings", 16)
		var standings := _score_grid(match_summary, ["Player", "Rank", "Points"])
		var rank := 1
		for seat in NetworkGame.final_seat_order(scores):
			_grid_player(standings, seat)
			_grid_value(standings, str(rank))
			_grid_value(standings, str(scores[seat]))
			rank += 1
	else:
		var pool: int = int(state.get("riichi_sticks", 0)) * 1000
		if pool > 0:
			_label(details, "Riichi pool carries over · %d points" % pool, 15, MUTED)

	footer.text = "Return to Lobby" if finished else "Next Hand"
	footer.visible = finished or can_continue
	waiting.visible = not footer.visible


func update_next_hand_time(seconds: int) -> void:
	if match_finished:
		return
	var caption := "Next Hand(%d)" % seconds
	if footer.text != caption:
		footer.text = caption
		waiting.text = caption


func _result_title(state: Dictionary) -> String:
	match state.get("win_type", ""):
		"tsumo": return "Tsumo"
		"ron": return "Ron" if not state.get("robbed_kan", false) else "Ron · Chankan"
		"nagashi_mangan": return "Nagashi Mangan"
		"chombo": return "Chombo"
	return "Draw"


func _append_outcome(state: Dictionary, tile_texture: Callable, payouts: Dictionary) -> void:
	var reason: String = state.get("hand_result_reason", "")
	if not reason.is_empty():
		_label(details, reason.capitalize() if state.get("win_type", "") == "chombo" else reason, 16, MUTED)
	var tenpai: Array = state.get("draw_tenpai_seats", [])
	if state.has("draw_tenpai_seats"):
		var names := PackedStringArray()
		for seat in tenpai:
			names.append(_player_name(seat))
		_label(details, "Tenpai · %s" % ("None" if names.is_empty() else ", ".join(names)), 16)
	var winning_scores: Dictionary = state.get("win_scores", {})
	for seat in range(4):
		var score: Dictionary = winning_scores.get(str(seat), {})
		if score.is_empty():
			continue
		var tile: int = -1
		if state.get("win_type") == "tsumo":
			tile = state.player_states[seat].get("drawn_tile", -1)
		elif state.get("win_type") == "ron":
			tile = state.get("last_discard", -1)
		var value := "%d han · %d fu" % [score.han, score.fu]
		if int(score.get("yakuman", 0)) > 0:
			value = "Yakuman ×%d" % score.yakuman
		elif score.fu == 0:
			value = "%d han" % score.han
		var winner_row := HBoxContainer.new()
		winner_row.add_theme_constant_override("separation", 8)
		details.add_child(winner_row)
		if tile >= 0 and tile_texture.is_valid():
			var thumbnail := TextureRect.new()
			thumbnail.texture = tile_texture.call(tile)
			thumbnail.modulate = WIN_TILE
			thumbnail.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			thumbnail.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			thumbnail.custom_minimum_size = Vector2(28, 40)
			thumbnail.tooltip_text = MahjongRules.tile_name(tile)
			thumbnail.set_meta("winning_seat", seat)
			winner_row.add_child(thumbnail)
		var winner_text := VBoxContainer.new()
		winner_text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		winner_text.add_theme_constant_override("separation", 0)
		winner_row.add_child(winner_text)
		_label(winner_text, "%s · %s" % [_player_name(seat), value], 15, GAIN)
		var yaku := PackedStringArray()
		for item in score.get("yaku", []):
			yaku.append(MahjongRules.display_yaku_name(item) if item.name == "Dora" else str(item.name))
		if not yaku.is_empty():
			_label(winner_text, ", ".join(yaku), 13, MUTED)
		var amounts := PackedStringArray()
		for payer in payouts.get(str(seat), []):
			amounts.append("%s %d (%d+%d)" % [
				MahjongRules.SEAT_NAMES[payer.seat], payer.base + payer.honba, payer.base, payer.honba
			])
		if not amounts.is_empty():
			_label(winner_text, "Paid · " + "  /  ".join(amounts), 13)
	var penalties: Dictionary = state.get("ron_chombo_claims", {})
	for seat in range(4):
		if penalties.has(seat):
			_label(details, "%s · %s" % [_player_name(seat), penalties[seat]], 15, LOSS)
	if state.get("win_type", "") == "chombo" and penalties.is_empty():
		var offender: int = state.get("chombo_seat", -1)
		if offender >= 0:
			_label(details, _player_name(offender), 16, LOSS)


func _settlement_amounts(breakdown: Dictionary) -> Array:
	var amounts: Array = []
	for seat in range(4):
		amounts.append({"base": 0, "honba": 0, "riichi": 0})
	var wins: Dictionary = breakdown.get("wins", {})
	for winner in wins:
		for payer in wins[winner]:
			amounts[int(winner)].base += payer.base
			amounts[int(winner)].honba += payer.honba
			amounts[payer.seat].base -= payer.base
			amounts[payer.seat].honba -= payer.honba
	for entry in breakdown.get("riichi", []):
		amounts[entry.seat].riichi += entry.amount
	return amounts


func _append_riichi_events(events: Array) -> void:
	for entry in events:
		match entry.kind:
			"win":
				_label(details, "Riichi pool → %s · %d" % [_player_name(entry.seat), entry.amount], 13, GAIN)
			"match_end":
				_label(details, "Final riichi pool → %s · %d" % [_player_name(entry.seat), entry.amount], 13, GAIN)
			"refund":
				_label(details, "Riichi stick refunded to %s · %d" % [_player_name(entry.seat), entry.amount], 13, MUTED)


func _signed(value: int) -> String:
	return ("+" if value > 0 else "") + str(value)


func _score_grid(section: VBoxContainer, headers: Array) -> GridContainer:
	var grid := GridContainer.new()
	grid.columns = headers.size()
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", 10)
	grid.add_theme_constant_override("v_separation", 1)
	section.add_child(grid)
	var first := _label(grid, headers[0], 14, MUTED)
	first.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for index in range(1, headers.size()):
		var label := _label(grid, headers[index], 14, MUTED)
		label.custom_minimum_size.x = 49
		label.autowrap_mode = TextServer.AUTOWRAP_OFF
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	return grid


func _grid_player(grid: GridContainer, seat: int) -> void:
	var label := _label(grid, _player_name(seat), 14)
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.autowrap_mode = TextServer.AUTOWRAP_OFF


func _grid_value(grid: GridContainer, value: String, color := TEXT) -> void:
	var label := _label(grid, value, 15, color)
	label.autowrap_mode = TextServer.AUTOWRAP_OFF
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT


func _player_name(seat: int) -> String:
	var name_text: String = seat_names[seat] if seat < seat_names.size() else NetworkGame.get_seat_display_name(seat)
	return "%s · %s" % [MahjongRules.SEAT_NAMES[seat], name_text] if not name_text.is_empty() else MahjongRules.SEAT_NAMES[seat]


func _label(parent: Control, text: String, size: int, color := TEXT) -> Label:
	var label := Label.new()
	label.text = text
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	parent.add_child(label)
	return label

