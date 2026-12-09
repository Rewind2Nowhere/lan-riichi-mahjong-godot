extends Node3D

const ATLAS_PATH := "res://assets/tile_faces.jpeg"
const ATLAS_TEXTURE: Texture2D = preload("res://assets/tile_faces.jpeg")
const TILE_PIXEL_SIZE := Vector2i(107, 174)
const DISCARD_INDICATOR_RADIUS := 0.145
const DISCARD_INDICATOR_GAP := 0.055
const ACTION_BUTTON_SCALE := 1.2
const ACTION_BUTTON_FONT_SIZE := 36
const SCORE_FONT_SIZE := 44
const TILE_CROP_SIZE := Vector2i(97, 144)
const TILE_CROP_OFFSET := Vector2i(10, 27)
const TILE_BODY_SIZE := Vector3(0.42, 0.30, 0.64)
const TILE_FACE_SIZE := Vector2(0.37, 0.55)
const HAND_TILE_SPACING := 0.44
const WHITE_THICKNESS_RATIO := 3.0 / 4.0
const MELD_TILE_SPACING := 0.46
const MELD_GAP := 0.35
const MELD_EXTRA_OFFSET := 0.12
const ADDED_KAN_INWARD_OFFSET := 0.48
const WIN_TILE_SPACING := 0.46
const RIVER_ROW_SPACING := 0.62
const CAMERA_HEIGHT := 8.5
const CAMERA_DISTANCE := 10.0
const CAMERA_FOV := 44.0
const TOUCH_SELECTION_NONE := -2
const TOUCH_CONTROL_HEIGHT := 72.0
# Give the inward-facing tiles enough clearance behind the two-high wall.
const SPECTATOR_HAND_CLEARANCE := 0.50

var atlas_image: Image
var white_body_material: StandardMaterial3D
var bamboo_body_material: StandardMaterial3D
var riichi_stick_material: StandardMaterial3D
var riichi_dot_material: StandardMaterial3D
var table_material: StandardMaterial3D
var face_texture_cache := {}
var face_material_cache := {}
var marked_body_materials := {}
var tile_face_mesh: PlaneMesh
var white_body_mesh: BoxMesh
var bamboo_body_mesh: BoxMesh
var riichi_stick_mesh: BoxMesh
var riichi_dot_mesh: CylinderMesh
var discard_indicator_mesh: ArrayMesh
var discard_indicator_material: StandardMaterial3D
var tile_root: Node3D
var wind_label_root: Node3D
var wind_status_label: Label3D
var tile_count := 0
var reusable_tiles := {}
var pass_timer_label: Label3D
var pass_display_deadline := 0
var touch_controls := OS.has_feature("android")
var touch_controls_root: Control
var touch_pass_button: Button
var touch_selected_index := TOUCH_SELECTION_NONE
var touch_selection_generation := -1

var table_camera: Camera3D
var spectator_seat := 0
var spectator_all_hands := false


func _ready() -> void:
	atlas_image = _load_atlas_image()
	white_body_material = _make_material(Color(0.785, 0.775, 0.735), null)
	bamboo_body_material = _make_material(Color(0.74, 0.64, 0.38), null)
	riichi_stick_material = _make_material(Color(0.96, 0.96, 0.92), null)
	riichi_dot_material = _make_material(Color(0.78, 0.04, 0.03), null)
	table_material = _make_material(Color(0.08, 0.34, 0.31), null)
	_create_shared_meshes()
	_create_table()
	_create_lights()
	_create_camera()
	_create_wind_disc()
	tile_root = Node3D.new()
	tile_root.name = "Tiles"
	add_child(tile_root)
	if touch_controls:
		var layer := CanvasLayer.new()
		layer.layer = 0
		add_child(layer)
		touch_controls_root = Control.new()
		touch_controls_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
		layer.add_child(touch_controls_root)
		touch_controls_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	NetworkGame.state_changed.connect(_refresh_from_game)
	NetworkGame.lobby_changed.connect(_refresh_from_game)
	get_viewport().size_changed.connect(_refresh_from_game)
	_refresh_from_game()


func _process(_delta: float) -> void:
	if not is_instance_valid(pass_timer_label) and not is_instance_valid(touch_pass_button):
		return
	var now := Time.get_ticks_msec()
	if now >= pass_display_deadline:
		pass_display_deadline = now + 100
		if is_instance_valid(pass_timer_label):
			pass_timer_label.text = _pass_button_text()
		if is_instance_valid(touch_pass_button):
			touch_pass_button.text = _pass_button_text()


func _pass_button_text() -> String:
	var seat := NetworkGame.get_my_seat()
	var times := NetworkGame.visible_decision_times()
	if seat < 0 or seat >= times.size() or not times[seat].active:
		return "Pass"
	var clock: Dictionary = times[seat]
	return "Pass(%d+%d)" % [ceili(clock.free_ms / 1000.0), ceili(clock.reserve_ms / 1000.0)]


func _exit_tree() -> void:
	face_texture_cache.clear()
	face_material_cache.clear()
	atlas_image = null


func _load_atlas_image() -> Image:
	if ATLAS_TEXTURE == null:
		push_error("Could not load tile atlas texture: %s" % ATLAS_PATH)
		return null
	var image := ATLAS_TEXTURE.get_image()
	if image == null or image.is_empty():
		push_error("Could not read tile atlas image: %s" % ATLAS_PATH)
		return null
	return image


func _create_shared_meshes() -> void:
	tile_face_mesh = PlaneMesh.new()
	tile_face_mesh.size = TILE_FACE_SIZE

	white_body_mesh = BoxMesh.new()
	white_body_mesh.size = Vector3(TILE_BODY_SIZE.x, TILE_BODY_SIZE.y * WHITE_THICKNESS_RATIO, TILE_BODY_SIZE.z)

	bamboo_body_mesh = BoxMesh.new()
	bamboo_body_mesh.size = Vector3(TILE_BODY_SIZE.x, TILE_BODY_SIZE.y - TILE_BODY_SIZE.y * WHITE_THICKNESS_RATIO, TILE_BODY_SIZE.z)

	riichi_stick_mesh = BoxMesh.new()
	riichi_stick_mesh.size = Vector3(0.72, 0.045, 0.12)

	riichi_dot_mesh = CylinderMesh.new()
	riichi_dot_mesh.top_radius = 0.045
	riichi_dot_mesh.bottom_radius = 0.045
	riichi_dot_mesh.height = 0.012
	riichi_dot_mesh.radial_segments = 32
	discard_indicator_mesh = _make_discard_indicator()
	discard_indicator_material = _make_material(Color(0.14, 0.82, 0.38), null)
	discard_indicator_material.roughness = 0.32
	discard_indicator_material.emission_enabled = true
	discard_indicator_material.emission = Color(0.08, 0.42, 0.21)
	discard_indicator_material.emission_energy_multiplier = 0.4


func _make_discard_indicator() -> ArrayMesh:
	var ring := [Vector3.RIGHT, Vector3.BACK, Vector3.LEFT, Vector3.FORWARD]
	var mesh := SurfaceTool.new()
	mesh.begin(Mesh.PRIMITIVE_TRIANGLES)
	for index in range(ring.size()):
		var first: Vector3 = ring[index]
		var next: Vector3 = ring[(index + 1) % ring.size()]
		for face in [[Vector3.UP, first, next], [Vector3.DOWN, next, first]]:
			var normal: Vector3 = (face[0] + face[1] + face[2]).normalized()
			for point in face:
				mesh.set_normal(normal)
				mesh.add_vertex(point * DISCARD_INDICATOR_RADIUS)
	return mesh.commit()


func _create_table() -> void:
	var table := MeshInstance3D.new()
	var mesh := BoxMesh.new()
	mesh.size = Vector3(12.0, 0.12, 12.0)
	table.mesh = mesh
	table.material_override = table_material
	table.position = Vector3(0, -0.08, 0)
	add_child(table)


func _create_lights() -> void:
	var light := DirectionalLight3D.new()
	light.rotation_degrees = Vector3(-55, -25, 0)
	light.light_energy = 1.05
	light.light_specular = 0.2
	add_child(light)

	var ambient := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.04, 0.05, 0.055)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.78, 0.79, 0.80)
	env.ambient_light_energy = 0.62
	ambient.environment = env
	add_child(ambient)


func _create_camera() -> void:
	var camera := Camera3D.new()
	table_camera = camera
	camera.fov = CAMERA_FOV
	add_child(camera)
	camera.current = true


func _refresh_from_game() -> void:
	var generation := _touch_decision_generation()
	if generation != touch_selection_generation or touch_selected_index != TOUCH_SELECTION_NONE and not NetworkGame.can_discard_tile_index(touch_selected_index):
		touch_selected_index = TOUCH_SELECTION_NONE
	_update_camera_for_view()
	_rebuild_wind_disc_labels()
	_render_table_from_game()
	_update_wind_status()


func _view_seat() -> int:
	if NetworkGame.is_spectating():
		return spectator_seat
	return maxi(0, NetworkGame.get_my_seat())


func _update_camera_for_view() -> void:
	if table_camera == null:
		return
	var outward: Vector3 = _hand_layout(_view_seat()).outward
	table_camera.position = outward * CAMERA_DISTANCE + Vector3.UP * CAMERA_HEIGHT
	table_camera.look_at(outward * 0.57, Vector3.UP)


func _shift_spectator_view(offset: int) -> void:
	spectator_seat = posmod(spectator_seat + offset, 4)
	_refresh_from_game()


func _toggle_spectator_hands() -> void:
	spectator_all_hands = not spectator_all_hands
	_refresh_from_game()


func _add_spectator_controls() -> void:
	var layout := _hand_layout(spectator_seat)
	var row_dir: Vector3 = -layout.step.normalized()
	var outward: Vector3 = layout.outward
	var center: Vector3 = layout.start + layout.step * 6.0
	center.y = 0.16
	if touch_controls:
		_add_touch_spectator_controls(center, row_dir)
		return
	var rotation := _flat_rotation_for_outward(outward)
	var arrow_x := 3.8
	var center_screen := table_camera.unproject_position(center)
	var right_screen := table_camera.unproject_position(center + row_dir * arrow_x)
	var width := get_viewport().get_visible_rect().size.x
	var arrow_scale := minf(1.0, (width * 0.5 - 24.0) / maxf(right_screen.x - center_screen.x, 1.0))
	var arrow_center := center
	if arrow_scale < 1.0:
		arrow_center += outward * 0.56
	_add_table_action_label("←", _shift_spectator_view.bind(-1), arrow_center - row_dir * 3.35 * arrow_scale, rotation, 0.70, 1.0)
	_add_table_action_label("→", _shift_spectator_view.bind(1), arrow_center + row_dir * arrow_x * arrow_scale, rotation, 0.70, 1.0)
	var text := "Show Viewed Hand Only" if spectator_all_hands else "Show All Hands"
	_add_table_action_label(text, _toggle_spectator_hands, center + outward * 0.82, rotation, 2.6, 1.0)


func _add_touch_button(parent: Control, label: String, action: Callable) -> Button:
	var button := Button.new()
	button.text = label
	button.custom_minimum_size = Vector2(92.0, TOUCH_CONTROL_HEIGHT)
	button.add_theme_font_size_override("font_size", 26)
	button.action_mode = BaseButton.ACTION_MODE_BUTTON_PRESS
	button.pressed.connect(action)
	parent.add_child(button)
	return button


func _add_touch_spectator_controls(center: Vector3, row_dir: Vector3) -> void:
	var viewport_size := get_viewport().get_visible_rect().size
	var left := _add_touch_button(touch_controls_root, "←", _shift_spectator_view.bind(-1))
	var right := _add_touch_button(touch_controls_root, "→", _shift_spectator_view.bind(1))
	for button in [left, right]:
		button.add_theme_font_size_override("font_size", 38)
		button.reset_size()
	var left_at := table_camera.unproject_position(center - row_dir * 3.42)
	var right_at := table_camera.unproject_position(center + row_dir * 3.9)
	left.position = Vector2(maxf(12.0, left_at.x - left.size.x * 0.5), left_at.y - left.size.y * 0.5)
	right.position = Vector2(minf(viewport_size.x - right.size.x - 12.0, right_at.x - right.size.x * 0.5), right_at.y - right.size.y * 0.5)
	var text := "Show Viewed Hand Only" if spectator_all_hands else "Show All Hands"
	var toggle := _add_touch_button(touch_controls_root, text, _toggle_spectator_hands)
	toggle.reset_size()
	toggle.position = Vector2((viewport_size.x - toggle.size.x) * 0.5, viewport_size.y - toggle.size.y - 8.0)


func _add_touch_table_actions(actions: Array) -> void:
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_theme_constant_override("separation", 10)
	touch_controls_root.add_child(row)
	row.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	row.offset_top = -TOUCH_CONTROL_HEIGHT - 8.0
	row.offset_bottom = -8.0
	for action in actions:
		var button := _add_touch_button(row, action.text, action.callable)
		if action.text.begins_with("Pass"):
			touch_pass_button = button


func _touch_decision_generation() -> int:
	return int(NetworkGame.table_state().get("decision_clock", {}).get("generation", -1))


func _touch_tile_selected(seat: int, index: int) -> bool:
	return touch_controls and seat == NetworkGame.get_my_seat() and touch_selected_index == index


func _spectator_shows_hand(seat: int) -> bool:
	return NetworkGame.is_spectating() and (spectator_all_hands or seat == spectator_seat)


func _spectator_flips_hand(seat: int) -> bool:
	return NetworkGame.is_spectating() and spectator_all_hands and seat != spectator_seat


func _shown_hand_layout(seat: int) -> Dictionary:
	var layout := _hand_layout(seat)
	if _spectator_flips_hand(seat):
		layout.start += layout.outward * SPECTATOR_HAND_CLEARANCE
	return layout


func _has_active_game() -> bool:
	return NetworkGame.table_state().has("player_states")


func _render_table_from_game() -> void:
	pass_timer_label = null
	touch_pass_button = null
	if touch_controls_root != null:
		for child in touch_controls_root.get_children():
			touch_controls_root.remove_child(child)
			child.queue_free()
	_collect_reusable_tiles()
	tile_count = 0
	if not _has_active_game():
		_create_sample_table()
		_release_unused_tiles()
		return

	var states: Array = NetworkGame.table_state().player_states
	for seat in range(4):
		var hand: Dictionary = states[seat]
		var closed_codes := _tile_codes_from_ints(hand.get("closed", []))
		var drawn_code := _tile_code_or_empty(hand.get("drawn_tile", -1))
		if not _shows_hand_faces(seat):
			closed_codes.fill("back")
			if not drawn_code.is_empty():
				drawn_code = "back"
		var layout := _shown_hand_layout(seat)
		_add_hand(seat, closed_codes, drawn_code, hand, layout.start, layout.step, layout.outward)
	_add_discard_slot_indicators()

	_add_dead_wall_from_game()
	_add_win_indicator_display()
	_add_win_tile_display()
	_add_live_wall_from_count(NetworkGame.table_state().get("wall", []).size(), NetworkGame.table_state().get("dead_wall_fill", []).size())
	_add_rivers_from_game()
	_add_center_score_labels()
	_add_riichi_sticks_from_game()
	_add_player_name_labels()
	if NetworkGame.is_spectating():
		_add_spectator_controls()
	else:
		_add_table_action_labels()
	_release_unused_tiles()


func _create_sample_table() -> void:
	for seat in range(4):
		var layout := _hand_layout(seat)
		_add_hand(seat, _sample_hand(seat), "", {}, layout.start, layout.step, layout.outward)
	_add_dead_wall_from_game()
	_add_live_wall_from_count(46)
	_add_rivers_from_codes([_sample_hand(1).slice(0, 6), _sample_hand(2).slice(0, 6), _sample_hand(3).slice(0, 6), _sample_hand(4).slice(0, 6)])
	_add_center_score_labels(false)


func _add_hand(seat: int, codes: Array, drawn_code: String, state: Dictionary, start: Vector3, step: Vector3, outward: Vector3) -> void:
	var face_outward := -outward if _spectator_flips_hand(seat) else outward
	if _should_lay_down_hand(seat):
		_add_laid_down_hand(seat, codes, drawn_code, start, step, face_outward, true, _winning_display_type_for_seat(seat) == "tsumo", _winning_display_type_for_seat(seat) == "tsumo" and NetworkGame.table_state().win_type == "tsumo")
		_add_melds(seat, state, start, step, outward)
		return
	if _should_show_draw_hand(seat):
		_add_laid_down_hand(seat, codes, drawn_code, start, step, face_outward, _shows_hand_faces(seat), not drawn_code.is_empty())
		_add_melds(seat, state, start, step, outward)
		return
	for i in range(codes.size()):
		var tile_root_node := _add_standing_tile(_standing_display_code(codes[i]), start + step * (12 - i), face_outward, _touch_tile_selected(seat, i))
		_add_discard_click_target(tile_root_node, seat, i)
	if not drawn_code.is_empty():
		var drawn_root := _add_standing_tile(_standing_display_code(drawn_code), start + step * (12 - codes.size() - 0.65), face_outward, _touch_tile_selected(seat, -1))
		_add_discard_click_target(drawn_root, seat, -1)
	_add_melds(seat, state, start, step, outward)


func _add_discard_click_target(tile_node: Node3D, seat: int, tile_index: int) -> void:
	if seat != NetworkGame.get_my_seat():
		return
	if not NetworkGame.can_discard_tile_index(tile_index):
		return
	var area := Area3D.new()
	area.input_ray_pickable = true
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(HAND_TILE_SPACING - 0.01, 0.56, 0.84) if touch_controls else TILE_BODY_SIZE + Vector3(0.08, 0.08, 0.08)
	shape.shape = box
	area.add_child(shape)
	area.input_event.connect(_on_hand_tile_input.bind(tile_index))
	tile_node.add_child(area)


func _on_hand_tile_input(_camera: Node, event: InputEvent, _position: Vector3, _normal: Vector3, _shape_idx: int, tile_index: int) -> void:
	if event is InputEventMouseButton \
		and event.button_index == MOUSE_BUTTON_LEFT \
		and event.pressed \
		and NetworkGame.can_discard_tile_index(tile_index):
		if touch_controls and touch_selected_index != tile_index:
			touch_selected_index = tile_index
			touch_selection_generation = _touch_decision_generation()
			_render_table_from_game()
			return
		touch_selected_index = TOUCH_SELECTION_NONE
		NetworkGame.request_discard(tile_index)


func _standing_display_code(code) -> String:
	return "hidden" if str(code) == "back" else str(code)


func _shows_hand_faces(seat: int) -> bool:
	return seat == NetworkGame.get_my_seat() or _spectator_shows_hand(seat) \
		or _should_lay_down_hand(seat) or (_should_show_draw_hand(seat) and _is_draw_tenpai(seat))


func _should_lay_down_hand(seat: int) -> bool:
	if not NetworkGame.table_state().has("player_states"):
		return false
	if not NetworkGame.table_state().get("hand_complete", false):
		return false
	var winner_seat := int(NetworkGame.table_state().get("winner_seat", -1))
	if NetworkGame.table_state().get("winner_seats", []).has(seat):
		return true
	if NetworkGame.table_state().get("ron_display_seats", []).has(seat):
		return true
	return winner_seat == -2 \
		and int(NetworkGame.table_state().get("chombo_seat", -1)) == seat \
		and not str(NetworkGame.table_state().get("chombo_win_type", "")).is_empty()


func _should_show_draw_hand(seat: int) -> bool:
	return NetworkGame.table_state().get("hand_complete", false) \
		and int(NetworkGame.table_state().get("winner_seat", -999)) == -1 \
		and (NetworkGame.table_state().has("draw_tenpai_seats") or NetworkGame.table_state().has("draw_reveal_seats")) \
		and seat >= 0


func _is_draw_tenpai(seat: int) -> bool:
	return NetworkGame.table_state().get("draw_tenpai_seats", []).has(seat) \
		or NetworkGame.table_state().get("draw_reveal_seats", []).has(seat)


func _winning_display_type_for_seat(seat: int) -> String:
	if int(NetworkGame.table_state().get("winner_seat", -1)) == -2 and int(NetworkGame.table_state().get("chombo_seat", -1)) == seat:
		return str(NetworkGame.table_state().get("chombo_win_type", ""))
	return str(NetworkGame.table_state().get("win_type", ""))


func _winning_tile_display_seat() -> int:
	var winners: Array = NetworkGame.table_state().get("winner_seats", [])
	var viewer := _view_seat()
	if winners.has(viewer):
		return viewer
	if not winners.is_empty():
		return int(winners[0])
	var ron_display: Array = NetworkGame.table_state().get("ron_display_seats", [])
	if not ron_display.is_empty():
		return int(ron_display[0])
	var winner := int(NetworkGame.table_state().get("winner_seat", -1))
	if winner >= 0:
		return winner
	if winner == -2:
		return int(NetworkGame.table_state().get("chombo_seat", -1))
	return -1


func _add_laid_down_hand(_seat: int, codes: Array, drawn_code: String, start: Vector3, step: Vector3, outward: Vector3, face_up: bool, include_drawn: bool, winning_draw := false) -> void:
	var y_rotation := _flat_rotation_for_outward(outward)
	for i in range(codes.size()):
		var slot_position := start + step * (12 - i)
		var code := str(codes[i]) if face_up else "back"
		_add_tile(code, Vector3(slot_position.x, start.y, slot_position.z), y_rotation)
	if include_drawn and not drawn_code.is_empty():
		var drawn_position := start + step * (12 - codes.size() - 0.65)
		var drawn_display := drawn_code if face_up else "back"
		_add_tile(drawn_display, Vector3(drawn_position.x, start.y, drawn_position.z), y_rotation, "win" if winning_draw else "")


func _add_melds(seat: int, state: Dictionary, hand_start: Vector3, hand_step: Vector3, outward: Vector3) -> void:
	var entries := _ordered_meld_entries(state)
	var meld_offset := 0.0
	var first_meld := true
	for entry in entries:
		var meld: Dictionary = entry.meld
		if not first_meld:
			meld_offset += _meld_visual_span(meld) + MELD_GAP + MELD_EXTRA_OFFSET
		_add_meld(seat, meld, bool(entry.concealed), hand_start, hand_step, outward, meld_offset)
		first_meld = false


func _ordered_meld_entries(state: Dictionary) -> Array:
	var entries := []
	var fallback_order := 0
	for meld in state.get("concealed_kans", []):
		entries.append({"meld": meld, "concealed": true, "order": int(meld.get("order", fallback_order))})
		fallback_order += 1
	for meld in state.get("melds", []):
		entries.append({"meld": meld, "concealed": false, "order": int(meld.get("order", fallback_order))})
		fallback_order += 1
	entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a.order) < int(b.order)
	)
	return entries


func _meld_span(tile_count: int) -> float:
	return max(0, tile_count - 1) * MELD_TILE_SPACING


func _meld_visual_span(meld: Dictionary) -> float:
	if str(meld.get("type", "")) == "added_kan":
		return _meld_span(3)
	return _meld_span(meld.get("tiles", []).size())


func _add_meld(seat: int, meld: Dictionary, concealed: bool, hand_start: Vector3, hand_step: Vector3, outward: Vector3, meld_offset: float) -> void:
	var tile_codes := _arranged_meld_codes(seat, meld, concealed)
	if tile_codes.is_empty():
		return
	var rightward := -hand_step.normalized()
	var inward := -outward.normalized()
	var bottom_align_offset := (TILE_BODY_SIZE.z - TILE_BODY_SIZE.x) * 0.5
	var base := hand_start + rightward * (1.25 - meld_offset)
	var base_rotation := _flat_rotation_for_outward(outward)
	var called_index := -1 if concealed else _called_tile_index(seat, int(meld.get("from", -1)), tile_codes.size())
	var is_added_kan := str(meld.get("type", "")) == "added_kan"
	var visible_count := 3 if is_added_kan else tile_codes.size()
	var hide_kan_ends := concealed and not _spectator_shows_hand(seat)
	var called_tile_position := Vector3.ZERO
	var called_tile_rotation := base_rotation
	for i in range(visible_count):
		var code: String = "back" if hide_kan_ends and (i == 0 or i == tile_codes.size() - 1) else str(tile_codes[i])
		var is_called := i == called_index
		var tile_rotation := base_rotation + (90.0 if is_called else 0.0)
		var tile_position := base + rightward * (i * MELD_TILE_SPACING)
		if is_called:
			tile_position += outward.normalized() * bottom_align_offset
			called_tile_position = tile_position
			called_tile_rotation = tile_rotation
		_add_tile(code, tile_position, tile_rotation)
	if is_added_kan and tile_codes.size() >= 4 and called_index >= 0:
		_add_tile(str(tile_codes[3]), called_tile_position + inward * ADDED_KAN_INWARD_OFFSET, called_tile_rotation)


func _arranged_meld_codes(seat: int, meld: Dictionary, concealed: bool) -> Array:
	var tile_codes := _tile_codes_from_ints(meld.get("tiles", []))
	if concealed or not meld.has("called_tile"):
		return tile_codes
	var called_code := _tile_code_or_empty(meld.get("called_tile", -1))
	if called_code.is_empty():
		return tile_codes
	var called_index := _called_tile_index(seat, int(meld.get("from", -1)), tile_codes.size())
	var remaining := tile_codes.duplicate()
	var source_index := remaining.find(called_code)
	if source_index == -1:
		source_index = _find_matching_base_code(remaining, called_code)
	if source_index != -1:
		remaining.remove_at(source_index)
	var arranged := []
	for i in range(tile_codes.size()):
		if i == called_index:
			arranged.append(called_code)
		elif not remaining.is_empty():
			arranged.append(remaining.pop_front())
	return arranged


func _find_matching_base_code(codes: Array, target_code: String) -> int:
	var target_base := _base_code(target_code)
	for i in range(codes.size()):
		if _base_code(str(codes[i])) == target_base:
			return i
	return -1


func _base_code(code: String) -> String:
	if code.begins_with("0"):
		return "5" + code.substr(1)
	return code


func _called_tile_index(seat: int, source_seat: int, tile_count: int) -> int:
	var relative := (source_seat - seat + 4) % 4
	var index := 0
	if relative == 2:
		index = 1
	elif relative == 1:
		index = 2
	return clampi(index, 0, max(0, tile_count - 1))


func _flat_rotation_for_outward(outward: Vector3) -> float:
	if outward == Vector3.RIGHT:
		return 90.0
	if outward == Vector3.FORWARD:
		return 180.0
	if outward == Vector3.LEFT:
		return -90.0
	return 0.0


func _hand_layout(seat: int) -> Dictionary:
	var hand_span := HAND_TILE_SPACING * 6.0
	match seat:
		0:
			return {"start": Vector3(hand_span, 0.30, 5.0), "step": Vector3(-HAND_TILE_SPACING, 0, 0), "outward": Vector3.BACK}
		1:
			return {"start": Vector3(5.0, 0.30, -hand_span), "step": Vector3(0, 0, HAND_TILE_SPACING), "outward": Vector3.RIGHT}
		2:
			return {"start": Vector3(-hand_span, 0.30, -5.0), "step": Vector3(HAND_TILE_SPACING, 0, 0), "outward": Vector3.FORWARD}
	return {"start": Vector3(-5.0, 0.30, hand_span), "step": Vector3(0, 0, -HAND_TILE_SPACING), "outward": Vector3.LEFT}


func _add_dead_wall_from_game() -> void:
	var start := _dead_wall_start()
	var row_dir := _table_rotated_vector(Vector3.RIGHT)
	var y_rotation := _table_rotated_rotation(0.0)
	var top_dora_index := 1
	var drawn_rinshan_count := 0
	if NetworkGame.table_state().has("rinshan_tiles"):
		drawn_rinshan_count = 4 - NetworkGame.table_state().get("rinshan_tiles", []).size()
	var consumed_rinshan_positions: Array = []
	var rinshan_positions := [
		{"layer": 0, "index": 0},
		{"layer": 0, "index": 1},
		{"layer": 1, "index": 0},
		{"layer": 0, "index": 2},
	]
	for i in range(clampi(drawn_rinshan_count, 0, 4)):
		consumed_rinshan_positions.append(rinshan_positions[i])
	if _should_move_win_indicators():
		var moved_dora_count: int = NetworkGame.table_state().get("dora_indicators", []).size()
		var move_ura := _winning_player_has_riichi()
		for i in range(clampi(moved_dora_count, 0, 5)):
			consumed_rinshan_positions.append({"layer": 1, "index": top_dora_index + i})
			if move_ura:
				consumed_rinshan_positions.append({"layer": 0, "index": 3 + i})
	for i in range(8):
		if not _dead_wall_position_consumed(consumed_rinshan_positions, 0, i):
			_add_tile("back", start + row_dir * (i * 0.46), y_rotation)

	var visible_dora := _tile_codes_from_ints(NetworkGame.table_state().get("dora_indicators", []))
	if visible_dora.is_empty():
		visible_dora = ["3m"]
	for i in range(6):
		if _dead_wall_position_consumed(consumed_rinshan_positions, 1, i):
			continue
		var code := "back"
		var dora_offset := i - top_dora_index
		if dora_offset >= 0 and dora_offset < visible_dora.size():
			code = visible_dora[dora_offset]
		_add_tile(code, start + row_dir * ((i + 2) * 0.46) + Vector3(0, TILE_BODY_SIZE.y, 0), y_rotation)

	for i in range(NetworkGame.table_state().get("dead_wall_fill", []).size()):
		var stack_offset := (8 + i / 2) * 0.46
		var layer_height := float(i % 2) * TILE_BODY_SIZE.y
		_add_tile("back", start + row_dir * stack_offset + Vector3(0, layer_height, 0), y_rotation)


func _should_move_win_indicators() -> bool:
	return bool(NetworkGame.table_state().get("show_win_indicators", false)) and _winning_tile_display_seat() != -1


func _winning_player_has_riichi() -> bool:
	return bool(NetworkGame.table_state().get("show_ura_indicators", false))


func _add_win_indicator_display() -> void:
	if not _should_move_win_indicators():
		return
	var dora_codes := _tile_codes_from_ints(NetworkGame.table_state().get("dora_indicators", []))
	if dora_codes.is_empty():
		return
	var row_dir := _table_rotated_vector(Vector3.RIGHT)
	var outward := _table_rotated_vector(Vector3.BACK)
	var row_rotation := _table_rotated_rotation(0.0)
	var center_pos := _dead_wall_left_indicator_center(dora_codes.size())
	if _winning_player_has_riichi():
		var ura_codes := _tile_codes_from_ints(NetworkGame.table_state().get("ura_indicators", []))
		ura_codes = ura_codes.slice(0, dora_codes.size())
		_add_indicator_row_at(dora_codes, center_pos - outward * 0.27, row_dir, row_rotation)
		_add_indicator_row_at(ura_codes, center_pos + outward * 0.27, row_dir, row_rotation)
	else:
		_add_indicator_row_at(dora_codes, center_pos, row_dir, row_rotation)


func _dead_wall_left_indicator_center(tile_count: int) -> Vector3:
	var dead_wall_start := _dead_wall_start()
	var row_dir := _table_rotated_vector(Vector3.RIGHT)
	return dead_wall_start - row_dir * (0.72 + _centered_span_start(tile_count, WIN_TILE_SPACING))


func _add_win_tile_display() -> void:
	if not _should_move_ron_tile():
		return
	var seat := _winning_tile_display_seat()
	if seat < 0:
		return
	var tile_code := _tile_code_or_empty(NetworkGame.table_state().get("last_discard", -1))
	if tile_code.is_empty():
		return
	var layout := _shown_hand_layout(seat)
	var closed_size: int = NetworkGame.table_state().player_states[seat].get("closed", []).size()
	var drawn_position: Vector3 = layout.start + layout.step * (12 - closed_size - 0.65)
	_add_tile(tile_code, Vector3(drawn_position.x, layout.start.y, drawn_position.z), _flat_rotation_for_outward(layout.outward) + 90.0, "win" if NetworkGame.table_state().win_type == "ron" else "")


func _should_move_ron_tile() -> bool:
	if int(NetworkGame.table_state().get("winner_seat", -1)) == -2:
		return str(NetworkGame.table_state().get("chombo_win_type", "")) == "ron"
	return str(NetworkGame.table_state().get("win_type", "")) == "ron" \
		and bool(NetworkGame.table_state().get("show_win_indicators", false))


func _add_indicator_row_at(codes: Array, center_pos: Vector3, row_dir: Vector3, y_rotation: float) -> void:
	if codes.is_empty():
		return
	var left_pos := center_pos - row_dir * _centered_span_start(codes.size(), WIN_TILE_SPACING)
	for i in range(codes.size()):
		var pos := left_pos + row_dir * (i * WIN_TILE_SPACING)
		_add_tile(str(codes[i]), Vector3(pos.x, 0.14, pos.z), y_rotation)


func _dead_wall_position_consumed(positions: Array, layer: int, index: int) -> bool:
	for position in positions:
		if int(position.layer) == layer and int(position.index) == index:
			return true
	return false


func _add_live_wall_from_count(tile_total: int, blocked_tiles := 0) -> void:
	var remaining_tiles := tile_total + blocked_tiles
	var side_limits := [12, 12, 11]
	var starts := [
		_table_rotated_position(Vector3(3.9, 0.14, _centered_span_start(side_limits[0], 0.46))),
		_table_rotated_position(Vector3(_centered_span_start(side_limits[1], 0.46), 0.14, -3.9)),
		_table_rotated_position(Vector3(-3.9, 0.14, -_centered_span_start(side_limits[2], 0.46))),
	]
	var steps := [
		_table_rotated_vector(Vector3(0, 0, -0.46)),
		_table_rotated_vector(Vector3(-0.46, 0, 0)),
		_table_rotated_vector(Vector3(0, 0, 0.46)),
	]
	var rotations := [
		_table_rotated_rotation(90.0),
		_table_rotated_rotation(180.0),
		_table_rotated_rotation(-90.0)
	]
	for side in range(3):
		for i in range(side_limits[side]):
			if remaining_tiles <= 0:
				return
			var stack_tiles := mini(2, remaining_tiles)
			for layer in range(stack_tiles):
				var position: Vector3 = starts[side] + steps[side] * i + Vector3.UP * layer * TILE_BODY_SIZE.y
				var mark := "blocked" if blocked_tiles > 0 else ""
				_add_tile("back", position, rotations[side], mark)
				blocked_tiles -= 1
			remaining_tiles -= stack_tiles


func _add_rivers_from_game() -> void:
	var highlight_seat: int = NetworkGame.table_state().get("river_highlight_seat", -1)
	var rivers: Array = [[], [], [], []]
	var riichi_indexes: Array = [-1, -1, -1, -1]
	if NetworkGame.table_state().has("discards"):
		for seat in range(4):
			rivers[seat] = _tile_codes_from_ints(NetworkGame.table_state().discards[seat])
			if _should_move_ron_tile() and not NetworkGame.table_state().get("robbed_kan", false) and seat == int(NetworkGame.table_state().get("last_discard_seat", -1)) and not rivers[seat].is_empty():
				rivers[seat].pop_back()
				if highlight_seat == seat:
					highlight_seat = -1
			if NetworkGame.table_state().has("player_states"):
				riichi_indexes[seat] = int(NetworkGame.table_state().player_states[seat].get("riichi_discard_index", -1))
	_add_rivers_from_codes(rivers, riichi_indexes, highlight_seat)


func _add_rivers_from_codes(rivers: Array, riichi_indexes: Array = [-1, -1, -1, -1], highlight_seat := -1) -> void:
	_add_river(rivers[0], Vector3(-_centered_span_start(6, 0.46), 0.14, 1.75), Vector3(0.46, 0, 0), Vector3(0, 0, RIVER_ROW_SPACING), 0.0, int(riichi_indexes[0]), highlight_seat == 0)
	_add_river(rivers[1], Vector3(1.75, 0.14, _centered_span_start(6, 0.46)), Vector3(0, 0, -0.46), Vector3(RIVER_ROW_SPACING, 0, 0), 90.0, int(riichi_indexes[1]), highlight_seat == 1)
	_add_river(rivers[2], Vector3(_centered_span_start(6, 0.46), 0.14, -1.75), Vector3(-0.46, 0, 0), Vector3(0, 0, -RIVER_ROW_SPACING), 180.0, int(riichi_indexes[2]), highlight_seat == 2)
	_add_river(rivers[3], Vector3(-1.75, 0.14, -_centered_span_start(6, 0.46)), Vector3(0, 0, 0.46), Vector3(-RIVER_ROW_SPACING, 0, 0), -90.0, int(riichi_indexes[3]), highlight_seat == 3)


func _add_river(codes: Array, start: Vector3, column_step: Vector3, row_step: Vector3, y_rotation: float, riichi_index: int, highlight_latest: bool) -> void:
	for i in range(codes.size()):
		var row := int(i / 6)
		var col := i % 6
		var tile_rotation := y_rotation + (90.0 if i == riichi_index else 0.0)
		var mark := "latest" if highlight_latest and i == codes.size() - 1 else ""
		_add_tile(codes[i], start + column_step * col + row_step * row, tile_rotation, mark)


func _add_discard_slot_indicators() -> void:
	var slots: Array = NetworkGame.table_state().get("discard_slots", [])
	for seat in range(slots.size()):
		var slot: float = slots[seat]
		if slot < 0.0:
			continue
		var layout := _shown_hand_layout(seat)
		var position: Vector3 = layout.start + layout.step * (12.0 - slot)
		position.y += TILE_BODY_SIZE.z * 0.5 + DISCARD_INDICATOR_RADIUS + DISCARD_INDICATOR_GAP
		var marker := MeshInstance3D.new()
		marker.name = "DiscardSlot%d" % seat
		marker.set_meta("discard_seat", seat)
		marker.mesh = discard_indicator_mesh
		marker.material_override = discard_indicator_material
		marker.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		marker.position = position
		marker.rotation_degrees.y = 22.5
		tile_root.add_child(marker)


func _add_table_action_labels() -> void:
	if not _has_active_game() or NetworkGame.table_state().get("hand_complete", false):
		return
	var actions := _table_action_items()
	if actions.is_empty():
		return
	if touch_controls:
		_add_touch_table_actions(actions)
		return
	var seat := NetworkGame.get_my_seat()
	if seat == -1:
		seat = 0
	var layout := _hand_layout(seat)
	var row_dir: Vector3 = -layout.step.normalized()
	var outward: Vector3 = layout.outward.normalized()
	var center: Vector3 = layout.start + layout.step * 6.0 + outward * 0.72
	center.y = 0.16
	var widths: Array[float] = []
	var total_width := 0.0
	for action in actions:
		var width: float = maxf(0.62, float(str(action.text).length()) * 0.085) * ACTION_BUTTON_SCALE
		widths.append(width)
		total_width += width
	total_width += max(0, actions.size() - 1) * 0.16
	var projected_center := table_camera.unproject_position(center)
	var projected_edge := table_camera.unproject_position(center + row_dir * total_width * 0.5)
	var viewport_width := get_viewport().get_visible_rect().size.x
	var projected_width := absf(projected_edge.x - projected_center.x) * 2.0
	var row_scale := minf(1.0, (viewport_width - 32.0) / maxf(projected_width, 1.0))
	var cursor := -total_width * 0.5
	var y_rotation := _flat_rotation_for_outward(outward)
	for i in range(actions.size()):
		var action: Dictionary = actions[i]
		var width: float = widths[i]
		var pos: Vector3 = center + row_dir * (cursor + width * 0.5) * row_scale
		_add_table_action_label(str(action.text), action.callable, pos, y_rotation, width, row_scale)
		cursor += width + 0.16


func _table_action_items() -> Array:
	var game_started := _has_active_game()
	var claims: Dictionary = NetworkGame.claim_context_for_me() if game_started else {"chi": [], "pon": false, "kan": false, "ron": false, "available": false}
	var items: Array = [
		{"text": "Tsumo", "enabled": game_started and NetworkGame.can_tsumo(), "callable": NetworkGame.request_tsumo},
		{"text": "Riichi", "enabled": game_started and NetworkGame.can_riichi(), "callable": NetworkGame.request_riichi},
		{"text": "Kyuushu", "enabled": game_started and NetworkGame.can_kyuushu_kyuuhai(), "callable": NetworkGame.request_kyuushu_kyuuhai},
		{"text": "Ron", "enabled": game_started and bool(claims.ron), "callable": NetworkGame.request_ron}
	]
	var chi_options: Array = claims.get("chi", [])
	if chi_options.is_empty():
		items.append({"text": "Chi", "enabled": false, "callable": Callable()})
	else:
		for i in range(chi_options.size()):
			items.append({"text": "Chi " + MahjongRules.tiles_to_text_in_order(chi_options[i]), "enabled": true, "callable": NetworkGame.request_chi.bind(i)})
	var pon_text := "Pon"
	if game_started and bool(claims.get("pon", false)) and NetworkGame.table_state().get("last_discard", -1) != -1:
		pon_text += " " + MahjongRules.tile_name(NetworkGame.table_state().last_discard)
	items.append({"text": pon_text, "enabled": game_started and bool(claims.get("pon", false)), "callable": NetworkGame.request_pon})
	var open_kan_text := "Open Kan"
	if game_started and bool(claims.get("kan", false)) and NetworkGame.table_state().get("last_discard", -1) != -1:
		open_kan_text += " " + MahjongRules.tile_name(NetworkGame.table_state().last_discard)
	items.append({"text": open_kan_text, "enabled": game_started and bool(claims.get("kan", false)), "callable": NetworkGame.request_open_kan})
	if game_started and NetworkGame.can_tsumo() and NetworkGame.can_discard_tile_index(-1):
		items.append({"text": _pass_button_text(), "enabled": true, "callable": NetworkGame.request_discard.bind(-1)})
	elif claims.available:
		items.append({"text": _pass_button_text(), "enabled": true, "callable": NetworkGame.request_pass_claim})
	if game_started:
		for tile in NetworkGame.my_concealed_kan_tiles():
			items.append({"text": "Concealed Kan " + MahjongRules.tile_name(tile), "enabled": true, "callable": NetworkGame.request_concealed_kan.bind(tile)})
		for tile in NetworkGame.my_added_kan_tiles():
			items.append({"text": "Added Kan " + MahjongRules.tile_name(tile), "enabled": true, "callable": NetworkGame.request_added_kan.bind(tile)})
	return items.filter(func(item): return item.enabled)


func _add_table_action_label(text: String, action: Callable, position: Vector3, y_rotation: float, width: float, row_scale: float) -> void:
	var root := Node3D.new()
	root.position = position
	root.rotation_degrees.y = y_rotation
	root.scale = Vector3.ONE * row_scale
	tile_root.add_child(root)

	var label := Label3D.new()
	label.text = text
	label.font_size = ACTION_BUTTON_FONT_SIZE
	label.outline_size = 5
	label.outline_modulate = Color(0.02, 0.025, 0.03)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.rotation_degrees.x = -90
	root.add_child(label)
	if text.begins_with("Pass"):
		pass_timer_label = label

	var area := Area3D.new()
	area.input_ray_pickable = true
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(width, 0.08, 0.28 * ACTION_BUTTON_SCALE)
	shape.shape = box
	area.add_child(shape)
	area.input_event.connect(_on_table_action_input.bind(action))
	root.add_child(area)


func _on_table_action_input(_camera: Node, event: InputEvent, _position: Vector3, _normal: Vector3, _shape_idx: int, action: Callable) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed and action.is_valid():
		action.call()


func _add_center_score_labels(use_game_scores: bool = true) -> void:
	var initial_score := int(NetworkGame.current_rules().get("initial_points", 25000))
	var scores: Array = NetworkGame.table_state().get("scores", [initial_score, initial_score, initial_score, initial_score]) if use_game_scores else [initial_score, initial_score, initial_score, initial_score]
	for seat in range(4):
		var score_text := str(int(scores[seat])) if seat < scores.size() else "25000"
		var info := _wind_side_info(seat)
		var label: Label3D = _add_wind_label(tile_root, score_text, info.score_pos, info.rotation, Color(1.0, 0.92, 0.62), SCORE_FONT_SIZE)
		label.outline_size = 6


func _add_player_name_labels() -> void:
	for seat in range(4):
		if seat == _view_seat():
			continue
		var display_name := NetworkGame.get_seat_display_name(seat)
		if display_name.is_empty():
			continue
		var layout := _hand_layout(seat)
		var position: Vector3 = layout.start + layout.step * 6.0 + layout.outward.normalized() * 0.86
		position.y = 1.12
		_add_player_name_label(display_name, position)


func _add_player_name_label(text: String, position: Vector3) -> void:
	var label := Label3D.new()
	label.text = text
	label.font_size = 58
	label.modulate = Color(0.92, 0.97, 1.0)
	label.outline_size = 10
	label.outline_modulate = Color(0.02, 0.025, 0.03)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.position = position
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.no_depth_test = true
	tile_root.add_child(label)


func _add_riichi_sticks_from_game() -> void:
	if NetworkGame.table_state().get("hand_complete", false):
		return
	if not NetworkGame.table_state().has("player_states"):
		return
	var states: Array = NetworkGame.table_state().player_states
	for seat in range(min(4, states.size())):
		var state: Dictionary = states[seat]
		if state.get("riichi", false) or state.get("double_riichi", false):
			var info := _wind_side_info(seat)
			_add_riichi_stick(info.stick_pos, info.rotation)


func _wind_side_info(seat: int) -> Dictionary:
	match seat:
		0:
			return {"score_pos": Vector3(0, 0.13, 1.15), "stick_pos": Vector3(0, 0.16, 0.94), "rotation": 0.0}
		1:
			return {"score_pos": Vector3(1.15, 0.13, 0), "stick_pos": Vector3(0.94, 0.16, 0), "rotation": 90.0}
		2:
			return {"score_pos": Vector3(0, 0.13, -1.15), "stick_pos": Vector3(0, 0.16, -0.94), "rotation": 180.0}
	return {"score_pos": Vector3(-1.15, 0.13, 0), "stick_pos": Vector3(-0.94, 0.16, 0), "rotation": -90.0}


func _dealer_table_rotation_degrees() -> float:
	if not NetworkGame.table_state().has("dealer_seat"):
		return 0.0
	return float(NetworkGame.displayed_dealer_seat() * 90)


func _table_rotated_rotation(base_y_rotation: float) -> float:
	return base_y_rotation + _dealer_table_rotation_degrees()


func _table_rotated_position(position: Vector3) -> Vector3:
	var radians := deg_to_rad(_dealer_table_rotation_degrees())
	var cosine := cos(radians)
	var sine := sin(radians)
	return Vector3(
		position.x * cosine + position.z * sine,
		position.y,
		-position.x * sine + position.z * cosine
	)


func _table_rotated_vector(vector: Vector3) -> Vector3:
	return _table_rotated_position(vector)


func _dead_wall_start() -> Vector3:
	return _table_rotated_position(Vector3(-0.5, 0.14, 3.9))


func _add_riichi_stick(position: Vector3, y_rotation: float) -> void:
	var root := Node3D.new()
	root.position = position
	root.rotation_degrees.y = y_rotation
	tile_root.add_child(root)

	var body := MeshInstance3D.new()
	body.mesh = riichi_stick_mesh
	body.material_override = riichi_stick_material
	root.add_child(body)

	var dot := MeshInstance3D.new()
	dot.mesh = riichi_dot_mesh
	dot.position.y = 0.03
	dot.material_override = riichi_dot_material
	root.add_child(dot)


func _centered_span_start(slot_count: int, spacing: float) -> float:
	return (slot_count - 1) * spacing * 0.5


func _tile_codes_from_ints(tiles: Array) -> Array:
	var codes := []
	for tile in tiles:
		var code := _tile_code_or_empty(tile)
		if not code.is_empty():
			codes.append(code)
	return codes


func _tile_code_or_empty(tile) -> String:
	if int(tile) == -1:
		return ""
	if int(tile) == -2:
		return "back"
	return MahjongRules.tile_name(int(tile))


func _sample_hand(offset: int) -> Array:
	var all_codes := [
		"1m", "2m", "3m", "4m", "5m", "6m", "7m", "8m", "9m",
		"1p", "2p", "3p", "4p", "5p", "6p", "7p", "8p", "9p",
		"1s", "2s", "3s", "4s", "5s", "6s", "7s", "8s", "9s",
		"1z", "2z", "3z", "4z", "5z", "6z", "7z",
	]
	var result := []
	for i in range(13):
		result.append(all_codes[(i + offset * 5) % all_codes.size()])
	return result


func _create_wind_disc() -> void:
	var root := Node3D.new()
	root.name = "WindDisc"
	root.position = Vector3(0, 0.01, 0)
	add_child(root)

	var base_material := _make_material(Color(0.20, 0.22, 0.24), null)
	var trim_material := _make_material(Color(0.58, 0.50, 0.36), null)

	_add_disc_box(root, Vector3(1.7, 0.08, 1.7), Vector3.ZERO, base_material)
	_add_disc_box(root, Vector3(1.45, 0.02, 1.45), Vector3(0, 0.055, 0), trim_material)
	_add_disc_box(root, Vector3(0.95, 0.025, 0.95), Vector3(0, 0.075, 0), base_material)

	wind_label_root = Node3D.new()
	wind_label_root.name = "WindLabels"
	root.add_child(wind_label_root)
	_rebuild_wind_disc_labels()


func _rebuild_wind_disc_labels() -> void:
	if wind_label_root == null:
		return
	_clear_children(wind_label_root)
	var dealer_material_color := Color(0.60, 0.08, 0.08)
	var other_color := Color(0.88, 0.90, 0.92)
	var labels := [
		{"text": "E", "position": Vector3(0, 0.10, 0.58), "rotation": 0.0, "color": dealer_material_color},
		{"text": "S", "position": Vector3(0.58, 0.10, 0), "rotation": 90.0, "color": other_color},
		{"text": "W", "position": Vector3(0, 0.10, -0.58), "rotation": 180.0, "color": other_color},
		{"text": "N", "position": Vector3(-0.58, 0.10, 0), "rotation": -90.0, "color": other_color},
	]
	for info in labels:
		_add_wind_label(
			wind_label_root,
			str(info.text),
			_table_rotated_position(info.position),
			_table_rotated_rotation(float(info.rotation)),
			info.color
		)
	wind_status_label = _add_wind_label(wind_label_root, "", Vector3(0, 0.11, 0), 0.0, Color(0.45, 0.95, 1.0), 29)


func _update_wind_status() -> void:
	if wind_status_label == null:
		return
	var round_text := "East 1"
	if NetworkGame.table_state().has("hand_number"):
		round_text = NetworkGame.displayed_round_label()
	wind_status_label.text = "%s\nHonba %d\nRiichi %d\nTiles %d" % [
		round_text,
		int(NetworkGame.table_state().get("hand_start", {}).get("honba", NetworkGame.table_state().get("honba", 0))),
		int(NetworkGame.table_state().get("riichi_sticks", 0)),
		NetworkGame.table_state().get("wall", []).size() if _has_active_game() else 46
	]
	wind_status_label.rotation_degrees = Vector3(-90, _my_view_y_rotation(), 0)


func _my_view_y_rotation() -> float:
	match _view_seat():
		1:
			return 90.0
		2:
			return 180.0
		3:
			return -90.0
	return 0.0


func _add_disc_box(root: Node3D, size: Vector3, position: Vector3, material: Material) -> void:
	var box := MeshInstance3D.new()
	var mesh := BoxMesh.new()
	mesh.size = size
	box.mesh = mesh
	box.position = position
	box.material_override = material
	root.add_child(box)


func _add_wind_label(root: Node3D, text: String, position: Vector3, y_rotation: float, color: Color, font_size: int = 52) -> Label3D:
	var label := Label3D.new()
	label.text = text
	label.font_size = font_size
	label.modulate = color
	label.outline_size = 8
	label.outline_modulate = Color(0.02, 0.025, 0.03)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.position = position
	label.rotation_degrees = Vector3(-90, y_rotation, 0)
	root.add_child(label)
	return label


func _collect_reusable_tiles() -> void:
	for child in tile_root.get_children():
		if child.is_queued_for_deletion():
			continue
		# Input targets are rebuilt with the current hand index and available actions.
		for part in child.get_children():
			if part is Area3D and not part.is_queued_for_deletion():
				part.input_ray_pickable = false
				part.queue_free()
		if not child.has_meta("tile_code"):
			child.hide()
			child.queue_free()
			continue
		var code: String = _tile_pool_key(child.get_meta("tile_code"), child.get_meta("tile_mark"))
		if not reusable_tiles.has(code):
			reusable_tiles[code] = []
		reusable_tiles[code].append(child)


func _release_unused_tiles() -> void:
	for tiles in reusable_tiles.values():
		for tile in tiles:
			tile.hide()
			tile.queue_free()
	reusable_tiles.clear()


func _tile_pool_key(code: String, mark: String) -> String:
	return "%s/%s" % [code, mark]


func _take_tile(code: String, mark := "") -> Node3D:
	tile_count += 1
	var tiles: Array = reusable_tiles.get(_tile_pool_key(code, mark), [])
	if not tiles.is_empty():
		return tiles.pop_back()
	var tile := Node3D.new()
	tile.set_meta("tile_code", code)
	tile.set_meta("tile_mark", mark)
	_build_tile_body(tile, code, mark)
	tile_root.add_child(tile)
	return tile


func _add_tile(code: String, position: Vector3, y_rotation: float, mark := "") -> Node3D:
	var tile := _take_tile(code, mark)
	tile.position = position
	tile.rotation_degrees = Vector3(0.0, y_rotation, 0.0)
	return tile


func _add_standing_tile(code: String, position: Vector3, outward: Vector3, selected := false) -> Node3D:
	var tile := _take_tile(code, "selected" if selected else "")
	tile.position = position + (Vector3.UP * 0.14 if selected else Vector3.ZERO)
	tile.basis = _standing_basis(outward)
	return tile


func _standing_basis(outward: Vector3) -> Basis:
	var face_axis := outward.normalized()
	var up_axis := Vector3.DOWN
	var width_axis := face_axis.cross(up_axis).normalized()
	var basis := Basis.IDENTITY
	basis.x = width_axis
	basis.y = face_axis
	basis.z = up_axis
	return basis


func _build_tile_body(root: Node3D, code: String, mark: String) -> void:
	var face_down := code == "back"
	var hidden_face := code == "hidden"
	var white_thickness := TILE_BODY_SIZE.y * WHITE_THICKNESS_RATIO
	var bamboo_thickness := TILE_BODY_SIZE.y - white_thickness
	if face_down:
		_add_body_layer(root, white_thickness, -TILE_BODY_SIZE.y * 0.5 + white_thickness * 0.5, white_body_material, mark)
		_add_body_layer(root, bamboo_thickness, TILE_BODY_SIZE.y * 0.5 - bamboo_thickness * 0.5, bamboo_body_material, mark)
		return

	_add_body_layer(root, bamboo_thickness, -TILE_BODY_SIZE.y * 0.5 + bamboo_thickness * 0.5, bamboo_body_material, mark)
	_add_body_layer(root, white_thickness, TILE_BODY_SIZE.y * 0.5 - white_thickness * 0.5, white_body_material, mark)
	if hidden_face:
		return

	var face := MeshInstance3D.new()
	face.mesh = tile_face_mesh
	face.position.y = TILE_BODY_SIZE.y * 0.5 + 0.001
	face.material_override = _face_material_for_code(code, mark)
	root.add_child(face)


func _add_body_layer(root: Node3D, thickness: float, center_y: float, material: StandardMaterial3D, mark: String) -> void:
	var body := MeshInstance3D.new()
	body.mesh = white_body_mesh if material == white_body_material else bamboo_body_mesh
	body.position.y = center_y
	if mark.is_empty():
		body.material_override = material
	else:
		var key := "%s/%s" % [material == white_body_material, mark]
		if not marked_body_materials.has(key):
			marked_body_materials[key] = _make_material(_tile_mark_color(mark), null)
		body.material_override = marked_body_materials[key]
	root.add_child(body)


func result_tile_texture(tile: int) -> Texture2D:
	return _cropped_texture_for_code(MahjongRules.tile_name(tile))


func _cropped_texture_for_code(code: String) -> Texture2D:
	if face_texture_cache.has(code):
		return face_texture_cache[code]
	if atlas_image == null:
		return null
	var cell := _atlas_cell_for_code(code)
	var cell_origin := Vector2i(cell.x * TILE_PIXEL_SIZE.x, cell.y * TILE_PIXEL_SIZE.y)
	var region := Rect2i(cell_origin + TILE_CROP_OFFSET, TILE_CROP_SIZE)
	var cropped := atlas_image.get_region(region)
	var texture := ImageTexture.create_from_image(cropped)
	face_texture_cache[code] = texture
	return texture


func _tile_mark_color(mark: String) -> Color:
	match mark:
		"latest": return Color(0.53, 0.88, 0.62)
		"selected": return Color(0.99, 0.90, 0.61)
		"win": return Color(0.98, 0.50, 0.50)
		"blocked": return Color(0.39, 0.42, 0.44)
	return Color(0.93, 0.92, 0.89)


func _face_material_for_code(code: String, mark: String) -> StandardMaterial3D:
	var key := _tile_pool_key(code, mark)
	if face_material_cache.has(key):
		return face_material_cache[key]
	var material := _make_material(_tile_mark_color(mark), _cropped_texture_for_code(code))
	face_material_cache[key] = material
	return material


func _atlas_cell_for_code(code: String) -> Vector2i:
	var suit := code.substr(code.length() - 1, 1)
	var rank := int(code.substr(0, code.length() - 1))
	match suit:
		"s":
			return Vector2i(rank, 0)
		"m":
			return Vector2i(rank, 1)
		"p":
			return Vector2i(rank, 2)
		"z":
			return Vector2i(rank - 1, 3)
	return Vector2i(7, 3)


func _make_material(color: Color, texture: Texture2D) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.albedo_texture = texture
	material.roughness = 0.65
	return material


func _clear_children(node: Node) -> void:
	for child in node.get_children():
		child.queue_free()
