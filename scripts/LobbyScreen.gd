extends Node

const TABLE_SCENE: PackedScene = preload("res://scenes/FullTableDemo.tscn")
const SETTLEMENT_PANEL = preload("res://scripts/SettlementPanel.gd")
const PROFILE_PATH := "user://profile.cfg"

var ui_layer: CanvasLayer
var table_overlay_layer: CanvasLayer
var table_scene: Node
var name_edit: LineEdit
var host_port_edit: LineEdit
var join_host_edit: LineEdit
var join_port_edit: LineEdit
var initial_points_spin: SpinBox
var decision_seconds_spin: SpinBox
var reserve_seconds_spin: SpinBox
var game_length_option: OptionButton
var tobi_check: CheckBox
var open_tanyao_check: CheckBox
var han_constraint_option: OptionButton
var red_five_option: OptionButton
var kan_dora_timing_option: OptionButton
var nagashi_mangan_mode_option: OptionButton
var head_bump_check: CheckBox
var triple_ron_abort_check: CheckBox
var kyuushu_check: CheckBox
var suufon_check: CheckBox
var suukaikan_check: CheckBox
var suucha_riichi_check: CheckBox
var nagashi_mangan_check: CheckBox
var yaku_checks := {}
var host_button: Button
var join_button: Button
var start_game_button: Button
var disconnect_button: Button
var status_label: Label
var table_status_label: Label
var decision_clock_label: Label
var discard_status_label: Label
var clock_display_deadline := 0
var settlement_panel: PanelContainer
var settlement_toggle: Button
var settlement_tray: HBoxContainer
var settlement_key := ""
var settlement_open := false
var dismissed_match_id := ""
var room_label: Label
var play_data_grid: GridContainer
var log_label: RichTextLabel
var chat_edit: LineEdit
var host_only_controls: Array[Control] = []


func _ready() -> void:
	_build_ui()
	NetworkGame.state_changed.connect(_refresh)
	NetworkGame.lobby_changed.connect(_refresh)
	NetworkGame.log_added.connect(_append_log)
	NetworkGame.stats_changed.connect(_refresh_play_data)
	_refresh()


func _process(_delta: float) -> void:
	if not table_overlay_layer.visible:
		return
	if NetworkGame.game_state.has("settlement_ms"):
		settlement_panel.update_next_hand_time(NetworkGame.settlement_seconds_left())
	var now := Time.get_ticks_msec()
	if now < clock_display_deadline:
		return
	clock_display_deadline = now + 100
	if table_status_label.visible:
		_refresh_decision_clock_label()


func _build_ui() -> void:
	ui_layer = CanvasLayer.new()
	add_child(ui_layer)
	_build_table_overlay()

	var background := ColorRect.new()
	background.color = Color(0.045, 0.06, 0.065)
	background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	ui_layer.add_child(background)

	var margin := MarginContainer.new()
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	margin.add_theme_constant_override("margin_left", 24)
	margin.add_theme_constant_override("margin_top", 18)
	margin.add_theme_constant_override("margin_right", 24)
	margin.add_theme_constant_override("margin_bottom", 18)
	ui_layer.add_child(margin)

	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 10)
	margin.add_child(root)

	var header := HBoxContainer.new()
	header.add_theme_constant_override("separation", 10)
	root.add_child(header)

	var title_box := VBoxContainer.new()
	title_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title_box)

	var title := Label.new()
	title.text = "LAN Riichi Mahjong"
	title.add_theme_font_size_override("font_size", 30)
	title_box.add_child(title)

	status_label = Label.new()
	status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status_label.add_theme_color_override("font_color", Color(0.78, 0.84, 0.84))
	title_box.add_child(status_label)

	var quick_actions := HBoxContainer.new()
	quick_actions.alignment = BoxContainer.ALIGNMENT_END
	quick_actions.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	quick_actions.add_theme_constant_override("separation", 6)
	header.add_child(quick_actions)

	var host_port_label := Label.new()
	host_port_label.text = "Host port"
	host_port_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	host_port_label.custom_minimum_size.y = 24
	host_port_label.add_theme_font_size_override("font_size", 13)
	quick_actions.add_child(host_port_label)

	host_port_edit = _make_port_edit()
	quick_actions.add_child(host_port_edit)

	host_button = Button.new()
	host_button.text = "Host"
	_compact_button(host_button)
	host_button.pressed.connect(_on_host_pressed)
	quick_actions.add_child(host_button)

	var join_label := Label.new()
	join_label.text = "Join"
	join_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	join_label.custom_minimum_size.y = 24
	join_label.add_theme_font_size_override("font_size", 13)
	quick_actions.add_child(join_label)

	join_host_edit = _make_join_host_edit()
	quick_actions.add_child(join_host_edit)

	var join_colon_label := Label.new()
	join_colon_label.text = ":"
	join_colon_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	join_colon_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	join_colon_label.custom_minimum_size = Vector2(8, 24)
	join_colon_label.add_theme_font_size_override("font_size", 13)
	quick_actions.add_child(join_colon_label)

	join_port_edit = _make_port_edit()
	quick_actions.add_child(join_port_edit)

	join_button = Button.new()
	join_button.text = "Join"
	_compact_button(join_button)
	join_button.pressed.connect(_on_join_pressed)
	quick_actions.add_child(join_button)

	start_game_button = Button.new()
	start_game_button.text = "Start Game"
	_compact_button(start_game_button)
	start_game_button.pressed.connect(_on_start_game_pressed)
	quick_actions.add_child(start_game_button)

	disconnect_button = Button.new()
	disconnect_button.text = "Disconnect"
	_compact_button(disconnect_button)
	disconnect_button.pressed.connect(NetworkGame.close_connection)
	quick_actions.add_child(disconnect_button)

	var columns := HBoxContainer.new()
	columns.add_theme_constant_override("separation", 10)
	columns.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_child(columns)

	var left := VBoxContainer.new()
	left.custom_minimum_size.x = 370
	left.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left.add_theme_constant_override("separation", 8)
	columns.add_child(left)

	var right := VBoxContainer.new()
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right.add_theme_constant_override("separation", 8)
	columns.add_child(right)

	_build_info_card(left)
	_build_room_card(left)
	_build_log_card(left)
	_build_rules_card(right)


func _build_table_overlay() -> void:
	table_overlay_layer = CanvasLayer.new()
	table_overlay_layer.visible = false
	add_child(table_overlay_layer)

	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	margin.add_theme_constant_override("margin_left", 18)
	margin.add_theme_constant_override("margin_top", 14)
	margin.add_theme_constant_override("margin_right", 18)
	margin.add_theme_constant_override("margin_bottom", 14)
	table_overlay_layer.add_child(margin)

	var root := VBoxContainer.new()
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_theme_constant_override("separation", 8)
	margin.add_child(root)

	var row := HBoxContainer.new()
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_theme_constant_override("separation", 8)
	root.add_child(row)

	table_status_label = Label.new()
	table_status_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	table_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	table_status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	table_status_label.add_theme_color_override("font_color", Color.WHITE)
	row.add_child(table_status_label)

	discard_status_label = Label.new()
	discard_status_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(discard_status_label)
	decision_clock_label = Label.new()
	decision_clock_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	decision_clock_label.add_theme_color_override("font_color", Color(0.72, 0.94, 0.90))
	root.add_child(decision_clock_label)


	settlement_panel = SETTLEMENT_PANEL.new()
	table_overlay_layer.add_child(settlement_panel)
	settlement_panel.set_anchor(SIDE_LEFT, 0.12)
	settlement_panel.set_anchor(SIDE_RIGHT, 0.88)
	settlement_panel.set_anchor(SIDE_TOP, 0.015)
	settlement_panel.set_anchor(SIDE_BOTTOM, 0.265)
	settlement_panel.offset_left = 0
	settlement_panel.offset_right = 0
	settlement_panel.offset_top = 0
	settlement_panel.offset_bottom = 0
	settlement_panel.continue_pressed.connect(_continue_after_settlement)
	settlement_panel.hide()

	settlement_toggle = Button.new()
	settlement_toggle.custom_minimum_size = Vector2(128, 32)
	settlement_panel.actions.add_child(settlement_toggle)
	settlement_panel.actions.move_child(settlement_toggle, 0)
	settlement_toggle.pressed.connect(_toggle_settlement)

	settlement_tray = HBoxContainer.new()
	settlement_tray.alignment = BoxContainer.ALIGNMENT_END
	settlement_tray.mouse_filter = Control.MOUSE_FILTER_IGNORE
	table_overlay_layer.add_child(settlement_tray)
	settlement_tray.set_anchor(SIDE_LEFT, 0.88)
	settlement_tray.set_anchor(SIDE_RIGHT, 0.88)
	settlement_tray.set_anchor(SIDE_TOP, 0.015)
	settlement_tray.set_anchor(SIDE_BOTTOM, 0.015)
	settlement_tray.offset_left = -350
	settlement_tray.offset_right = -24
	settlement_tray.offset_top = 12
	settlement_tray.offset_bottom = 45
	settlement_tray.hide()


func _build_info_card(parent: VBoxContainer) -> void:
	var card := _card(parent, "Info")
	name_edit = LineEdit.new()
	name_edit.text = _load_profile_id()
	name_edit.placeholder_text = "ID"
	name_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_edit.text_submitted.connect(func(_text: String) -> void: _save_profile_id())
	name_edit.focus_exited.connect(_save_profile_id)
	card.add_child(name_edit)

	play_data_grid = GridContainer.new()
	play_data_grid.columns = 2
	play_data_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	play_data_grid.add_theme_constant_override("h_separation", 10)
	play_data_grid.add_theme_constant_override("v_separation", 1)
	card.add_child(play_data_grid)
	_refresh_play_data()


func _build_room_card(parent: VBoxContainer) -> void:
	var card := _card(parent, "Room")
	room_label = Label.new()
	room_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	room_label.add_theme_font_size_override("font_size", 14)
	card.add_child(room_label)


func _build_log_card(parent: VBoxContainer) -> void:
	var card := _card(parent, "Log", true)
	card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	log_label = RichTextLabel.new()
	log_label.fit_content = false
	log_label.scroll_following = true
	log_label.size_flags_vertical = Control.SIZE_EXPAND_FILL
	log_label.custom_minimum_size.y = 115
	card.add_child(log_label)

	chat_edit = LineEdit.new()
	chat_edit.placeholder_text = "Type a message and press Enter"
	chat_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	chat_edit.text_submitted.connect(_on_chat_submitted)
	card.add_child(chat_edit)


func _build_rules_card(parent: VBoxContainer) -> void:
	var card := _card(parent, "Rules", true)
	card.size_flags_vertical = Control.SIZE_EXPAND_FILL

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_child(scroll)

	var rules_root := VBoxContainer.new()
	rules_root.add_theme_constant_override("separation", 7)
	rules_root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(rules_root)

	var basics := GridContainer.new()
	basics.columns = 4
	basics.add_theme_constant_override("h_separation", 8)
	basics.add_theme_constant_override("v_separation", 3)
	rules_root.add_child(basics)

	_add_labeled_control(basics, "Initial points", _make_initial_points())
	_add_labeled_control(basics, "Length", _make_game_length())
	_add_labeled_control(basics, "Han limit", _make_han_constraint())
	_add_labeled_control(basics, "Red fives", _make_red_fives())
	_add_labeled_control(basics, "Kan dora", _make_kan_dora_timing())
	_add_labeled_control(basics, "Nagashi mode", _make_nagashi_mode())
	decision_seconds_spin = _make_time_setting(5, 60, 5)
	reserve_seconds_spin = _make_time_setting(10, 300, 20)
	_add_labeled_control(basics, "Per decision (s)", decision_seconds_spin)
	_add_labeled_control(basics, "Hand reserve (s)", reserve_seconds_spin)

	var toggles := HFlowContainer.new()
	toggles.add_theme_constant_override("separation", 7)
	toggles.add_theme_constant_override("v_separation", 0)
	rules_root.add_child(toggles)

	tobi_check = _check(toggles, "Tobi", true)
	open_tanyao_check = _check(toggles, "Open tanyao", true)
	head_bump_check = _check(toggles, "Head bump", false)
	triple_ron_abort_check = _check(toggles, "Triple ron draw", false)
	kyuushu_check = _check(toggles, "Kyuushu", false)
	suufon_check = _check(toggles, "4 winds draw", false)
	suukaikan_check = _check(toggles, "4 kans draw", false)
	suucha_riichi_check = _check(toggles, "4 riichi draw", false)
	nagashi_mangan_check = _check(toggles, "Nagashi mangan", false)
	nagashi_mangan_check.toggled.connect(_on_nagashi_mangan_toggled)
	_on_nagashi_mangan_toggled(false)

	var yaku_header := HBoxContainer.new()
	yaku_header.add_theme_constant_override("separation", 5)
	rules_root.add_child(yaku_header)

	var yaku_title := Label.new()
	yaku_title.text = "Allowed yaku"
	yaku_title.add_theme_font_size_override("font_size", 16)
	yaku_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	yaku_header.add_child(yaku_title)

	var all_yaku := Button.new()
	all_yaku.text = "All"
	all_yaku.pressed.connect(_set_all_yaku_allowed.bind(true))
	yaku_header.add_child(all_yaku)

	var no_yaku := Button.new()
	no_yaku.text = "None"
	no_yaku.pressed.connect(_set_all_yaku_allowed.bind(false))
	yaku_header.add_child(no_yaku)

	var yaku_groups := GridContainer.new()
	yaku_groups.columns = 2
	yaku_groups.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	yaku_groups.add_theme_constant_override("h_separation", 8)
	yaku_groups.add_theme_constant_override("v_separation", 6)
	rules_root.add_child(yaku_groups)

	for group in _yaku_groups():
		_add_yaku_group(yaku_groups, str(group.title), group.names)

	host_only_controls = [
		initial_points_spin,
		decision_seconds_spin,
		reserve_seconds_spin,
		game_length_option,
		tobi_check,
		open_tanyao_check,
		han_constraint_option,
		red_five_option,
		kan_dora_timing_option,
		nagashi_mangan_mode_option,
		head_bump_check,
		triple_ron_abort_check,
		kyuushu_check,
		suufon_check,
		suukaikan_check,
		suucha_riichi_check,
		nagashi_mangan_check
	]
	for yaku_name in yaku_checks:
		host_only_controls.append(yaku_checks[yaku_name])


func _yaku_groups() -> Array:
	var groups := [
		{
			"title": "1 Han",
			"names": [
				"Riichi",
				"Ippatsu",
				"Menzen Tsumo",
				"Haitei Raoyue",
				"Houtei Raoyui",
				"Rinshan Kaihou",
				"Chankan",
				"Tanyao",
				"Pinfu",
				"Iipeikou",
				"Yakuhai"
			]
		},
		{
			"title": "2 Han",
			"names": [
				"Double Riichi",
				"Chiitoitsu",
				"Toitoi",
				"Sanankou",
				"Sankantsu",
				"Sanshoku Doukou",
				"Sanshoku Doujun",
				"Ittsu",
				"Chanta",
				"Honroutou",
				"Shousangen"
			]
		},
		{
			"title": "3 Han",
			"names": [
				"Ryanpeikou",
				"Junchan",
				"Honitsu"
			]
		},
		{
			"title": "6 Han",
			"names": [
				"Chinitsu"
			]
		},
		{
			"title": "Yakuman",
			"names": [
				"Tenhou",
				"Chiihou",
				"Kokushi Musou",
				"Suuankou",
				"Daisangen",
				"Shousuushi",
				"Tsuuiisou",
				"Chinroutou",
				"Ryuuiisou",
				"Chuuren Poutou",
				"Suukantsu"
			]
		},
		{
			"title": "Double Yakuman",
			"names": [
				"Kokushi Musou 13-sided",
				"Suuankou Tanki",
				"Daisuushi",
				"Junsei Chuuren Poutou"
			]
		}
	]
	var assigned := {}
	for group in groups:
		for yaku_name in group.names:
			assigned[yaku_name] = true
	var uncategorized := []
	for yaku_name in MahjongRules.selectable_yaku_names():
		if not assigned.has(yaku_name):
			uncategorized.append(yaku_name)
	if not uncategorized.is_empty():
		groups.append({"title": "Other", "names": uncategorized})
	return groups


func _add_yaku_group(parent: Control, title_text: String, yaku_names: Array) -> void:
	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(panel)

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 7)
	margin.add_theme_constant_override("margin_top", 5)
	margin.add_theme_constant_override("margin_right", 7)
	margin.add_theme_constant_override("margin_bottom", 5)
	panel.add_child(margin)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 2)
	margin.add_child(box)

	var title := Label.new()
	title.text = title_text
	title.add_theme_font_size_override("font_size", 13)
	title.add_theme_color_override("font_color", Color(0.86, 0.91, 0.90))
	box.add_child(title)

	var flow := HFlowContainer.new()
	flow.add_theme_constant_override("separation", 5)
	flow.add_theme_constant_override("v_separation", 0)
	box.add_child(flow)

	for yaku_name in yaku_names:
		var check := CheckBox.new()
		check.text = str(yaku_name)
		check.button_pressed = true
		_compact_check(check)
		yaku_checks[yaku_name] = check
		flow.add_child(check)


func _card(parent: VBoxContainer, title_text: String, expand_vertical: bool = false) -> VBoxContainer:
	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if expand_vertical:
		panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	parent.add_child(panel)
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 10)
	margin.add_theme_constant_override("margin_top", 8)
	margin.add_theme_constant_override("margin_right", 10)
	margin.add_theme_constant_override("margin_bottom", 8)
	panel.add_child(margin)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	if expand_vertical:
		box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	margin.add_child(box)
	var title := Label.new()
	title.text = title_text
	title.add_theme_font_size_override("font_size", 17)
	box.add_child(title)
	return box


func _make_time_setting(minimum: int, maximum: int, seconds: int) -> SpinBox:
	var control := SpinBox.new()
	control.min_value = minimum
	control.max_value = maximum
	control.step = 1
	control.value = seconds
	control.custom_minimum_size.x = 105
	return control


func _make_initial_points() -> SpinBox:
	initial_points_spin = SpinBox.new()
	initial_points_spin.min_value = 0
	initial_points_spin.max_value = 100000
	initial_points_spin.step = 1000
	initial_points_spin.value = 25000
	initial_points_spin.custom_minimum_size = Vector2(105, 24)
	initial_points_spin.add_theme_font_size_override("font_size", 13)
	return initial_points_spin


func _make_port_edit() -> LineEdit:
	var edit := LineEdit.new()
	edit.text = str(NetworkGame.DEFAULT_PORT)
	edit.placeholder_text = "Port"
	edit.custom_minimum_size = Vector2(74, 24)
	edit.max_length = 5
	edit.alignment = HORIZONTAL_ALIGNMENT_CENTER
	edit.add_theme_font_size_override("font_size", 13)
	edit.text_changed.connect(_filter_port_edit.bind(edit))
	edit.focus_exited.connect(func() -> void: _normalize_port_edit(edit))
	return edit


func _make_join_host_edit() -> LineEdit:
	var edit := LineEdit.new()
	edit.text = "localhost"
	edit.placeholder_text = "Domain or IP"
	edit.custom_minimum_size = Vector2(120, 24)
	edit.add_theme_font_size_override("font_size", 13)
	edit.text_changed.connect(func(text: String) -> void:
		if text.contains(":"):
			var parts := text.split(":", false, 1)
			edit.text = parts[0]
			edit.caret_column = edit.text.length()
			if parts.size() > 1 and join_port_edit != null:
				join_port_edit.text = parts[1]
				_filter_port_edit(join_port_edit.text, join_port_edit)
	)
	edit.focus_exited.connect(func() -> void:
		if edit.text.strip_edges().is_empty():
			edit.text = "localhost"
		else:
			edit.text = edit.text.strip_edges()
	)
	return edit


func _compact_button(button: Button) -> void:
	button.custom_minimum_size.y = 24
	button.add_theme_font_size_override("font_size", 13)
	button.add_theme_constant_override("h_separation", 2)
	button.add_theme_constant_override("icon_max_width", 0)


func _compact_control(control: Control) -> void:
	control.custom_minimum_size.y = 24
	if control is OptionButton:
		(control as OptionButton).add_theme_font_size_override("font_size", 13)
	elif control is SpinBox:
		(control as SpinBox).add_theme_font_size_override("font_size", 13)
	elif control is LineEdit:
		(control as LineEdit).add_theme_font_size_override("font_size", 13)


func _compact_check(check: CheckBox) -> void:
	check.custom_minimum_size.y = 22
	check.add_theme_font_size_override("font_size", 12)
	check.add_theme_constant_override("h_separation", 2)


func _filter_port_edit(text: String, edit: LineEdit) -> void:
	var digits := ""
	for i in range(text.length()):
		var ch := text.substr(i, 1)
		if ch >= "0" and ch <= "9":
			digits += ch
	if digits != text:
		edit.text = digits
		edit.caret_column = edit.text.length()


func _normalize_port_edit(edit: LineEdit) -> void:
	edit.text = str(_port_from_edit(edit))


func _port_from_edit(edit: LineEdit) -> int:
	var value := edit.text.to_int()
	if value == 0:
		value = NetworkGame.DEFAULT_PORT
	return value


func _make_game_length() -> OptionButton:
	game_length_option = OptionButton.new()
	_add_option(game_length_option, "Tonpuu", "tonpuu")
	_add_option(game_length_option, "Hanchan", "hanchan")
	game_length_option.select(0)
	return game_length_option


func _make_han_constraint() -> OptionButton:
	han_constraint_option = OptionButton.new()
	for item in [
		["1 han", "1"],
		["2 han", "2"],
		["3 han", "3"],
		["4 han", "4"],
		["Mangan", "mangan"],
		["Haneman", "haneman"],
		["Baiman", "baiman"],
		["Sanbaiman", "sanbaiman"],
		["Yakuman", "yakuman"]
	]:
		_add_option(han_constraint_option, item[0], item[1])
	han_constraint_option.select(0)
	return han_constraint_option


func _make_red_fives() -> OptionButton:
	red_five_option = OptionButton.new()
	_add_option(red_five_option, "0 red", 0)
	_add_option(red_five_option, "3 red", 3)
	_add_option(red_five_option, "4 red", 4)
	red_five_option.select(1)
	return red_five_option


func _make_kan_dora_timing() -> OptionButton:
	kan_dora_timing_option = OptionButton.new()
	_add_option(kan_dora_timing_option, "Immediate", "immediate")
	_add_option(kan_dora_timing_option, "After discard", "after_discard")
	kan_dora_timing_option.select(0)
	return kan_dora_timing_option


func _make_nagashi_mode() -> OptionButton:
	nagashi_mangan_mode_option = OptionButton.new()
	_add_option(nagashi_mangan_mode_option, "As win", "win")
	_add_option(nagashi_mangan_mode_option, "As draw", "draw")
	nagashi_mangan_mode_option.select(0)
	return nagashi_mangan_mode_option


func _add_labeled_control(parent: GridContainer, label_text: String, control: Control) -> void:
	var label := Label.new()
	label.text = label_text
	label.add_theme_color_override("font_color", Color(0.72, 0.78, 0.78))
	label.add_theme_font_size_override("font_size", 13)
	_compact_control(control)
	parent.add_child(label)
	parent.add_child(control)


func _check(parent: Control, text: String, pressed: bool) -> CheckBox:
	var check := CheckBox.new()
	check.text = text
	check.button_pressed = pressed
	_compact_check(check)
	parent.add_child(check)
	return check


func _load_profile_id() -> String:
	var config := ConfigFile.new()
	if config.load(PROFILE_PATH) == OK:
		var saved_id := str(config.get_value("profile", "id", "Player")).strip_edges()
		if not saved_id.is_empty():
			return saved_id
	return "Player"


func _save_profile_id() -> void:
	if name_edit == null:
		return
	var player_id := name_edit.text.strip_edges()
	if player_id.is_empty():
		player_id = "Player"
		name_edit.text = player_id
	var config := ConfigFile.new()
	config.load(PROFILE_PATH)
	config.set_value("profile", "id", player_id)
	config.save(PROFILE_PATH)
	NetworkGame.update_player_name(player_id)


func _refresh_play_data() -> void:
	if play_data_grid == null:
		return
	for child in play_data_grid.get_children():
		child.queue_free()
	for item in NetworkGame.play_stats_summary_items():
		_add_play_data_row(str(item.label), str(item.value))


func _add_play_data_row(label_text: String, value_text: String) -> void:
	var label := Label.new()
	label.text = label_text
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.add_theme_font_size_override("font_size", 13)
	label.add_theme_color_override("font_color", Color(0.76, 0.82, 0.82))
	play_data_grid.add_child(label)

	var value := Label.new()
	value.text = value_text
	value.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	value.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	value.add_theme_font_size_override("font_size", 13)
	value.add_theme_color_override("font_color", Color(0.86, 0.92, 0.92))
	play_data_grid.add_child(value)


func _refresh() -> void:
	var in_table := _should_show_table()
	ui_layer.visible = not in_table
	table_overlay_layer.visible = in_table
	_update_table_scene(in_table)
	if in_table:
		_refresh_table_overlay()
		return
	_refresh_lobby_ui()


func _should_show_table() -> bool:
	var state: Dictionary = NetworkGame.game_state
	if not state.has("player_states"):
		return false
	return not state.get("game_over", false) or str(state.get("stats_match_id", "finished")) != dismissed_match_id


func _update_table_scene(show_table: bool) -> void:
	if show_table:
		if table_scene == null:
			table_scene = TABLE_SCENE.instantiate()
			add_child(table_scene)
	else:
		if table_scene != null:
			table_scene.queue_free()
			table_scene = null


func _refresh_lobby_ui() -> void:
	var connected := NetworkGame.is_network_active()
	var reconnecting := NetworkGame.is_reconnecting()
	var busy := connected or reconnecting
	var seat := NetworkGame.get_my_seat()
	var seat_text := "Not seated" if seat == -1 else "%s seat" % MahjongRules.SEAT_NAMES[seat]
	status_label.text = "%s. Your seat: %s. %s" % [
		"Reconnecting" if reconnecting else ("Connected" if connected else "Offline"),
		seat_text,
		NetworkGame.game_state.get("message", NetworkGame.last_error if not NetworkGame.last_error.is_empty() else "Host or join a LAN room.")
	]

	var rows: Array[String] = []
	for i in range(4):
		rows.append("%s: %s" % [MahjongRules.SEAT_NAMES[i], NetworkGame.get_seat_name(i)])
	rows.append("")
	rows.append("Empty seats will be filled by strategy bots when the game starts.")
	room_label.text = "\n".join(rows)

	host_button.disabled = busy
	join_button.disabled = busy
	disconnect_button.disabled = not busy
	host_port_edit.editable = not busy
	join_host_edit.editable = not busy
	join_port_edit.editable = not busy
	start_game_button.disabled = not NetworkGame.can_start_game()
	if chat_edit != null:
		chat_edit.editable = connected and not reconnecting
	var is_host := connected and multiplayer.is_server()
	var settings_editable := (not connected and not NetworkGame.is_reconnecting()) or (is_host and NetworkGame.can_start_game())
	_set_host_settings_enabled(settings_editable)


func _refresh_table_overlay() -> void:
	var game: Dictionary = NetworkGame.game_state
	var finished: bool = game.get("hand_complete", false)
	var new_key := "%s/%d" % [str(game.get("stats_match_id", "")), int(game.get("hand_serial", 0))]
	if new_key != settlement_key:
		settlement_key = new_key
		settlement_open = true
	settlement_toggle.text = "View Table" if settlement_open else "View Results"
	settlement_panel.visible = finished and settlement_open
	settlement_tray.visible = finished and not settlement_open
	var controls_parent: Control = settlement_tray if settlement_tray.visible else settlement_panel.header
	if settlement_panel.actions.get_parent() != controls_parent:
		settlement_panel.actions.reparent(controls_parent, false)
	if settlement_panel.visible:
		settlement_panel.show_result(game, NetworkGame.can_start_next_hand(), table_scene.result_tile_texture)
	if finished:
		settlement_panel.update_next_hand_time(NetworkGame.settlement_seconds_left())

	table_status_label.visible = not settlement_panel.visible
	var prompt := ""
	if not finished:
		if NetworkGame.is_my_turn():
			prompt = "Your turn"
			var hand := NetworkGame.my_state()
			if hand.get("riichi_pending", false):
				var waits: Array = MahjongRules.winning_tiles_for_player_state(hand)
				prompt = "Riichi · no waits yet" if waits.is_empty() else "Riichi · Waits: %s" % MahjongRules.tiles_to_text(waits)
		elif NetworkGame.can_pass_claim():
			prompt = "Call or pass"
		elif int(game.get("turn_seat", -1)) >= 0:
			prompt = "%s to play" % NetworkGame.get_seat_display_name(game.turn_seat)
	table_status_label.text = "%s  ·  %s" % [NetworkGame.displayed_round_label(), prompt] if not prompt.is_empty() else NetworkGame.displayed_round_label()

	var discard: Dictionary = game.get("discard_event", {})
	discard_status_label.visible = not finished and not discard.is_empty()
	if discard_status_label.visible:
		var kind := "Tsumogiri" if discard.from_draw else "Tedashi"
		discard_status_label.text = "%s · %s · %s" % [
			MahjongRules.SEAT_NAMES[discard.seat], MahjongRules.tile_name(discard.tile), kind
		]
	_refresh_decision_clock_label()


func _refresh_decision_clock_label() -> void:
	var times := NetworkGame.visible_decision_times()
	var active := PackedStringArray()
	var mine := NetworkGame.get_my_seat()
	for seat in range(times.size()):
		var clock: Dictionary = times[seat]
		if clock.active:
			var name_text: String = "You" if seat == mine else MahjongRules.SEAT_NAMES[seat]
			active.append("%s %d + %d s" % [name_text, ceili(clock.free_ms / 1000.0), ceili(clock.reserve_ms / 1000.0)])
	decision_clock_label.visible = not active.is_empty() and table_status_label.visible
	if decision_clock_label.visible:
		decision_clock_label.text = "Time · " + "    ".join(active)


func _toggle_settlement() -> void:
	settlement_open = not settlement_open
	_refresh_table_overlay()


func _continue_after_settlement() -> void:
	if NetworkGame.game_state.get("game_over", false):
		dismissed_match_id = str(NetworkGame.game_state.get("stats_match_id", "finished"))
		_refresh()
	elif NetworkGame.can_start_next_hand():
		NetworkGame.start_next_hand()


func _set_host_settings_enabled(enabled: bool) -> void:
	for control in host_only_controls:
		_set_control_enabled(control, enabled)
	if nagashi_mangan_mode_option != null:
		nagashi_mangan_mode_option.disabled = not enabled or not nagashi_mangan_check.button_pressed


func _set_control_enabled(control: Control, enabled: bool) -> void:
	if control is SpinBox:
		(control as SpinBox).editable = enabled
	elif control is LineEdit:
		(control as LineEdit).editable = enabled
	elif control is BaseButton:
		(control as BaseButton).disabled = not enabled
	elif control is OptionButton:
		(control as OptionButton).disabled = not enabled


func _on_host_pressed() -> void:
	_save_profile_id()
	NetworkGame.set_pending_rules(_rules_from_ui())
	_normalize_port_edit(host_port_edit)
	if not NetworkGame.host_game(name_edit.text, _port_from_edit(host_port_edit)):
		_append_log(NetworkGame.last_error)
	_refresh()


func _on_join_pressed() -> void:
	_save_profile_id()
	_normalize_port_edit(join_port_edit)
	if join_host_edit.text.strip_edges().is_empty():
		join_host_edit.text = "localhost"
	if not NetworkGame.join_game(join_host_edit.text.strip_edges(), _port_from_edit(join_port_edit), name_edit.text):
		_append_log(NetworkGame.last_error)
	_refresh()


func _on_start_game_pressed() -> void:
	_save_profile_id()
	NetworkGame.set_pending_rules(_rules_from_ui())
	NetworkGame.start_game()


func _append_log(message: String) -> void:
	if log_label == null:
		return
	var line := message
	if not line.begins_with("["):
		line = "[System] : %s" % line
	log_label.append_text("%s\n" % line)


func _on_chat_submitted(text: String) -> void:
	var message := text.strip_edges()
	if message.is_empty():
		return
	chat_edit.clear()
	NetworkGame.send_chat(message)


func _add_option(option: OptionButton, label: String, metadata) -> void:
	var index := option.item_count
	option.add_item(label, index)
	option.set_item_metadata(index, metadata)


func _selected_metadata(option: OptionButton):
	return option.get_item_metadata(option.selected)


func _on_nagashi_mangan_toggled(enabled: bool) -> void:
	if nagashi_mangan_mode_option != null:
		var connected := NetworkGame.is_network_active()
		var is_host := connected and multiplayer.is_server()
		var settings_editable := (not connected and not NetworkGame.is_reconnecting()) or (is_host and NetworkGame.can_start_game())
		nagashi_mangan_mode_option.disabled = not enabled or not settings_editable


func _set_all_yaku_allowed(allowed: bool) -> void:
	for yaku_name in yaku_checks:
		yaku_checks[yaku_name].button_pressed = allowed


func _allowed_yaku_from_ui() -> Dictionary:
	var allowed := {}
	for yaku_name in MahjongRules.selectable_yaku_names():
		allowed[yaku_name] = yaku_checks[yaku_name].button_pressed if yaku_checks.has(yaku_name) else true
	return allowed


func _rules_from_ui() -> Dictionary:
	return {
		"initial_points": int(initial_points_spin.value),
		"decision_seconds": int(decision_seconds_spin.value),
		"reserve_seconds": int(reserve_seconds_spin.value),
		"game_length": str(_selected_metadata(game_length_option)),
		"tobi": tobi_check.button_pressed,
		"open_tanyao": open_tanyao_check.button_pressed,
		"han_constraint": str(_selected_metadata(han_constraint_option)),
		"red_five_count": int(_selected_metadata(red_five_option)),
		"kan_dora_timing": str(_selected_metadata(kan_dora_timing_option)),
		"nagashi_mangan_mode": str(_selected_metadata(nagashi_mangan_mode_option)),
		"head_bump": head_bump_check.button_pressed,
		"triple_ron_abort": triple_ron_abort_check.button_pressed,
		"abort_kyuushu_kyuuhai": kyuushu_check.button_pressed,
		"abort_suufon_renda": suufon_check.button_pressed,
		"abort_suukaikan": suukaikan_check.button_pressed,
		"abort_suucha_riichi": suucha_riichi_check.button_pressed,
		"nagashi_mangan": nagashi_mangan_check.button_pressed,
		"allowed_yaku": _allowed_yaku_from_ui()
	}
