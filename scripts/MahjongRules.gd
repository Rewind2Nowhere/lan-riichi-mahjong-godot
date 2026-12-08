extends Node

const SEAT_NAMES := ["East", "South", "West", "North"]
const HONOR_CODES := ["1z", "2z", "3z", "4z", "5z", "6z", "7z"]
const KOKUSHI_TILES := [0, 8, 9, 17, 18, 26, 27, 28, 29, 30, 31, 32, 33]
const RED_M := 34
const RED_P := 35
const RED_S := 36
const RED_TILES := [RED_M, RED_P, RED_S]

enum WaitType { UNKNOWN, TANKI, SHANPON, RYANMEN, KANCHAN_OR_PENCHAN }

const SELECTABLE_YAKU := [
	"Riichi",
	"Double Riichi",
	"Ippatsu",
	"Menzen Tsumo",
	"Haitei Raoyue",
	"Houtei Raoyui",
	"Rinshan Kaihou",
	"Chankan",
	"Tanyao",
	"Chiitoitsu",
	"Pinfu",
	"Iipeikou",
	"Ryanpeikou",
	"Yakuhai",
	"Toitoi",
	"Sanankou",
	"Sankantsu",
	"Sanshoku Doukou",
	"Sanshoku Doujun",
	"Ittsu",
	"Chanta",
	"Junchan",
	"Honroutou",
	"Shousangen",
	"Honitsu",
	"Chinitsu",
	"Tenhou",
	"Chiihou",
	"Kokushi Musou",
	"Kokushi Musou 13-sided",
	"Suuankou",
	"Suuankou Tanki",
	"Daisangen",
	"Shousuushi",
	"Daisuushi",
	"Tsuuiisou",
	"Chinroutou",
	"Ryuuiisou",
	"Chuuren Poutou",
	"Junsei Chuuren Poutou",
	"Suukantsu"
]


func selectable_yaku_names() -> Array:
	return SELECTABLE_YAKU.duplicate()


func make_wall(seed_value: int = 0, red_five_count: int = 3) -> Array:
	var wall: Array[int] = []
	for tile in range(34):
		var copies: int = 4
		if red_five_count > 0 and (tile == 4 or tile == 13 or tile == 22):
			copies = 3
		if red_five_count >= 4 and tile == 13:
			copies = 2
		for _copy in range(copies):
			wall.append(tile)
	if red_five_count > 0:
		wall.append(RED_M)
		wall.append(RED_P)
		wall.append(RED_S)
	if red_five_count >= 4:
		wall.append(RED_P)

	var rng := RandomNumberGenerator.new()
	if seed_value == 0:
		rng.randomize()
	else:
		rng.seed = seed_value

	for i in range(wall.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var tmp: int = wall[i]
		wall[i] = wall[j]
		wall[j] = tmp
	return wall


func sorted_tiles(tiles: Array) -> Array:
	var copy: Array = tiles.duplicate()
	copy.sort_custom(func(a: int, b: int) -> bool:
		var av: int = base_tile(a) * 10 + (1 if is_red_tile(a) else 0)
		var bv: int = base_tile(b) * 10 + (1 if is_red_tile(b) else 0)
		return av < bv
	)
	return copy


func tile_name(tile: int) -> String:
	if tile == RED_M:
		return "0m"
	if tile == RED_P:
		return "0p"
	if tile == RED_S:
		return "0s"
	if tile < 0 or tile >= 34:
		return "?"
	if tile < 9:
		return "%dm" % (tile + 1)
	if tile < 18:
		return "%dp" % (tile - 8)
	if tile < 27:
		return "%ds" % (tile - 17)
	return HONOR_CODES[tile - 27]


func base_tile(tile: int) -> int:
	match tile:
		RED_M:
			return 4
		RED_P:
			return 13
		RED_S:
			return 22
	return tile


func is_red_tile(tile: int) -> bool:
	return RED_TILES.has(tile)


func parse_tile_code(code: String) -> int:
	var normalized: String = code.strip_edges().to_lower()
	if normalized.length() != 2:
		return -1
	var rank: int = normalized.substr(0, 1).to_int()
	var suit: String = normalized.substr(1, 1)
	if rank < 0 or rank > 9:
		return -1
	match suit:
		"m":
			if rank == 0:
				return RED_M
			return rank - 1
		"p":
			if rank == 0:
				return RED_P
			return 9 + rank - 1
		"s":
			if rank == 0:
				return RED_S
			return 18 + rank - 1
		"z":
			if rank == 0:
				return -1
			if rank > 7:
				return -1
			return 27 + rank - 1
	return -1


func parse_tile_codes(text: String) -> Array:
	var tiles: Array[int] = []
	var normalized: String = text.replace(",", " ").replace(";", " ").strip_edges()
	var parts: Array = normalized.split(" ", false)
	if parts.size() == 1 and normalized.length() > 2 and normalized.length() % 2 == 0:
		parts = []
		for i in range(0, normalized.length(), 2):
			parts.append(normalized.substr(i, 2))
	for code in parts:
		var tile: int = parse_tile_code(code)
		if tile == -1:
			return []
		tiles.append(tile)
	return tiles


func tiles_to_text(tiles: Array) -> String:
	var names: Array[String] = []
	for tile in sorted_tiles(tiles):
		names.append(tile_name(tile))
	return " ".join(names)


func tiles_to_text_in_order(tiles: Array) -> String:
	var names: Array[String] = []
	for tile in tiles:
		names.append(tile_name(tile))
	return " ".join(names)


func discards_to_text(discards: Array, riichi_index: int = -1) -> String:
	var names: Array[String] = []
	for i in range(discards.size()):
		var name := tile_name(discards[i])
		if i == riichi_index:
			name += "(riichi)"
		names.append(name)
	return " ".join(names)


func meld_to_text(meld: Dictionary) -> String:
	var label: String = str(meld.get("type", "meld"))
	return "%s[%s]" % [label, tiles_to_text(meld.get("tiles", []))]


func melds_to_text(melds: Array) -> String:
	var parts: Array[String] = []
	for meld in melds:
		parts.append(meld_to_text(meld))
	return " ".join(parts)


func is_menzen(player_state: Dictionary) -> bool:
	return player_state.get("melds", []).is_empty()


func is_winning_closed_tiles(tiles: Array) -> bool:
	if tiles.size() % 3 != 2:
		return false
	var counts: Array[int] = _counts_for(tiles)
	if counts.any(func(count): return count > 4):
		return false
	return _is_kokushi(counts) or _is_seven_pairs(counts) or _can_form_standard_hand(counts)


func is_winning_player_state(player_state: Dictionary) -> bool:
	var closed: Array = state_closed_tiles(player_state)
	var meld_count: int = player_state.get("melds", []).size() + player_state.get("concealed_kans", []).size()
	var counts: Array[int] = _counts_for(closed)
	var all_counts := counts if meld_count == 0 else _counts_for(_all_base_tiles(player_state))
	if all_counts.any(func(count): return count > 4):
		return false
	if meld_count == 0 and (_is_kokushi(counts) or _is_seven_pairs(counts)):
		return true
	var needed_sets: int = 4 - meld_count
	if needed_sets < 0:
		return false
	return _can_form_standard_hand_with_set_count(counts, needed_sets)


func winning_tiles_for_player_state(player_state: Dictionary) -> Array:
	var closed: Array = state_closed_tiles(player_state)
	if closed.size() % 3 == 2:
		return _winning_tiles_after_any_discard(player_state)
	return _winning_tiles_for_waiting_state(player_state)


func is_tenpai(player_state: Dictionary) -> bool:
	return not winning_tiles_for_player_state(player_state).is_empty()


func same_waits_after_concealed_kan(player_state: Dictionary, tile: int) -> bool:
	var base := base_tile(tile)
	if base_tile(player_state.get("drawn_tile", -1)) != base or _tile_count(state_closed_tiles(player_state), base) != 4:
		return false
	var waiting_state := _copy_player_state(player_state)
	waiting_state.drawn_tile = -1
	var before := _winning_tiles_for_waiting_state(waiting_state)
	if before.is_empty():
		return false
	waiting_state.closed = remove_tiles_once(waiting_state.closed, [base, base, base])
	waiting_state.concealed_kans.append({"type": "concealed_kan", "tiles": [base, base, base, base], "from": -1})
	return _same_tile_set(before, _winning_tiles_for_waiting_state(waiting_state))


func _winning_tiles_for_waiting_state(player_state: Dictionary) -> Array:
	var waits: Array[int] = []
	var closed: Array = state_closed_tiles(player_state)
	for tile in range(34):
		var test_state: Dictionary = _copy_player_state(player_state)
		test_state.closed = closed.duplicate()
		test_state.drawn_tile = -1
		test_state.closed.append(tile)
		test_state.closed = sorted_tiles(test_state.closed)
		if is_winning_player_state(test_state):
			waits.append(tile)
	return waits


func _winning_tiles_after_any_discard(player_state: Dictionary) -> Array:
	var waits: Array[int] = []
	var closed: Array = state_closed_tiles(player_state)
	for discard_index in range(closed.size()):
		var reduced_state: Dictionary = _copy_player_state(player_state)
		reduced_state.closed = closed.duplicate()
		reduced_state.drawn_tile = -1
		reduced_state.closed.remove_at(discard_index)
		for wait in _winning_tiles_for_waiting_state(reduced_state):
			if not waits.has(wait):
				waits.append(wait)
	return sorted_tiles(waits)


func can_ron(player_state: Dictionary, discard_tile: int) -> bool:
	if base_tile(discard_tile) < 0 or base_tile(discard_tile) >= 34:
		return false
	var test_state: Dictionary = _copy_player_state(player_state)
	test_state.closed = state_closed_tiles(player_state)
	test_state.drawn_tile = -1
	test_state.closed.append(discard_tile)
	test_state.closed = sorted_tiles(test_state.closed)
	return is_winning_player_state(test_state)


func can_win_with_yaku(player_state: Dictionary, context: Dictionary) -> bool:
	var score: Dictionary = evaluate_win(player_state, context)
	return score.get("legal", false) and score_meets_han_constraint(score, context.get("rules", {}))


func evaluate_win(player_state: Dictionary, context: Dictionary) -> Dictionary:
	var result := {
		"legal": false,
		"han": 0,
		"fu": 0,
		"yakuman": 0,
		"yaku": [],
		"dora_han": 0,
		"payments": [0, 0, 0, 0],
		"summary": "No win"
	}
	if not is_winning_player_state(player_state):
		return result

	var seat: int = context.get("winner_seat", 0)
	var dealer_seat: int = context.get("dealer_seat", 0)
	var honba: int = int(context.get("honba", 0))
	var win_type: String = context.get("win_type", "tsumo")
	var is_tsumo := win_type == "tsumo"
	var closed: Array = state_closed_tiles(player_state)
	var counts: Array[int] = _counts_for(closed)
	var yaku: Array = []
	var fu := 0
	var dora_han := 0
	var all_tiles := _all_tiles(player_state)
	var divisions := _standard_divisions(player_state, counts)
	var all_base_tiles := all_tiles.map(base_tile)
	var yakuman := _filter_allowed_yaku(_yakuman_for(player_state, context, counts, all_base_tiles, divisions), context)
	var yakuman_count := _sum_yakuman(yakuman)
	var base_points := 8000 * yakuman_count
	var non_dora_han := 0
	if yakuman_count == 0:
		dora_han = _count_all_dora(player_state, context, all_tiles)
		var normal_score := _normal_hand_score(player_state, context, counts, all_base_tiles, divisions, dora_han)
		non_dora_han = normal_score.han
		if non_dora_han == 0:
			return result
		yaku = normal_score.yaku
		fu = normal_score.fu
		base_points = normal_score.base_points
		if dora_han > 0:
			yaku.append({"name": "Dora", "han": dora_han})

	var payments := payments_for_base(base_points, seat, context.get("loser_seat", -1), is_tsumo, dealer_seat, honba)

	result.legal = true
	result.han = non_dora_han + dora_han
	result.fu = fu
	result.yakuman = yakuman_count
	result.yaku = yakuman if yakuman_count > 0 else yaku
	result.dora_han = dora_han
	result.payments = payments
	result.base_payments = payments_for_base(base_points, seat, context.get("loser_seat", -1), is_tsumo, dealer_seat, 0)
	result.summary = _score_summary(result)
	return result


func dora_from_indicator(indicator: int) -> int:
	var tile: int = base_tile(indicator)
	if tile < 0 or tile >= 34:
		return -1
	if tile < 27:
		var suit_start: int = int(tile / 9) * 9
		return suit_start + ((tile - suit_start + 1) % 9)
	if tile <= 30:
		return 27 + ((tile - 27 + 1) % 4)
	return 31 + ((tile - 31 + 1) % 3)


func _normal_hand_score(player_state: Dictionary, context: Dictionary, counts: Array[int], all_tiles: Array, divisions: Array, dora_han: int) -> Dictionary:
	var base_yaku: Array = []
	var menzen: bool = is_menzen(player_state)
	var is_tsumo: bool = context.get("win_type", "tsumo") == "tsumo"
	var rules: Dictionary = context.get("rules", {})
	var is_riichi := _is_riichi(player_state)
	if player_state.get("double_riichi", false):
		base_yaku.append({"name": "Double Riichi", "han": 2})
	elif is_riichi:
		base_yaku.append({"name": "Riichi", "han": 1})
	if is_riichi and context.get("ippatsu", false):
		base_yaku.append({"name": "Ippatsu", "han": 1})
	if menzen and is_tsumo:
		base_yaku.append({"name": "Menzen Tsumo", "han": 1})
	if context.get("haitei", false):
		base_yaku.append({"name": "Haitei Raoyue", "han": 1})
	if context.get("houtei", false):
		base_yaku.append({"name": "Houtei Raoyui", "han": 1})
	if context.get("rinshan", false):
		base_yaku.append({"name": "Rinshan Kaihou", "han": 1})
	if context.get("chankan", false):
		base_yaku.append({"name": "Chankan", "han": 1})
	if _is_tanyao(_counts_for(all_tiles)) and (menzen or rules.get("open_tanyao", true)):
		base_yaku.append({"name": "Tanyao", "han": 1})
	if _is_honitsu(all_tiles):
		base_yaku.append({"name": "Honitsu", "han": 3 if menzen else 2})
	elif _is_chinitsu(all_tiles):
		base_yaku.append({"name": "Chinitsu", "han": 6 if menzen else 5})

	if _is_honroutou(all_tiles):
		base_yaku.append({"name": "Honroutou", "han": 2})

	var best := {"han": 0, "fu": 0, "base_points": 0, "meets_constraint": false, "yaku": []}
	if _is_seven_pairs(counts):
		var pairs_yaku := base_yaku.duplicate()
		pairs_yaku.append({"name": "Chiitoitsu", "han": 2})
		best = _best_normal_score(best, _filter_allowed_yaku(pairs_yaku, context), 25, dora_han, rules)

	var allowed: Dictionary = rules.get("allowed_yaku", {})
	var can_score_pinfu: bool = menzen and allowed.get("Pinfu", true)
	var can_score_sanankou: bool = allowed.get("Sanankou", true)
	var winning_base := _winning_tile_base(context)
	for division in divisions:
		var division_yaku := _filter_allowed_yaku(base_yaku + _division_yaku(context, division, menzen, all_tiles), context)
		for placement in _winning_tile_placements(division, winning_base, is_tsumo):
			var yaku := division_yaku.duplicate()
			var has_pinfu := can_score_pinfu and _is_pinfu(division, context, placement.wait)
			if has_pinfu:
				yaku.append({"name": "Pinfu", "han": 1})
			if can_score_sanankou and _is_sanankou(division.sets, placement.ron_triplet_index):
				yaku.append({"name": "Sanankou", "han": 2})
			var fu := _calculate_division_fu(division, placement, context, menzen, is_tsumo, has_pinfu)
			best = _best_normal_score(best, yaku, fu, dora_han, rules)
	return best


func _best_normal_score(best: Dictionary, yaku: Array, fu: int, dora_han: int, rules: Dictionary) -> Dictionary:
	var han := _sum_han(yaku)
	if han <= 0:
		return best
	var base_points := _base_points_for_han_fu(han + dora_han, fu)
	var meets_constraint := _passes_han_constraint(han, fu, 0, rules)
	if best.meets_constraint and not meets_constraint:
		return best
	if best.meets_constraint == meets_constraint:
		if base_points < best.base_points:
			return best
		if base_points == best.base_points and (han < best.han or (han == best.han and fu <= best.fu)):
			return best
	return {"han": han, "fu": fu, "base_points": base_points, "meets_constraint": meets_constraint, "yaku": yaku}


func _division_yaku(context: Dictionary, division: Dictionary, menzen: bool, all_tiles: Array) -> Array:
	var yaku: Array = []
	var sets: Array = division.sets
	var pair: int = division.pair
	var iipeikou_count: int = _ipeikou_count(sets)
	if menzen and iipeikou_count >= 2:
		yaku.append({"name": "Ryanpeikou", "han": 3})
	elif menzen and iipeikou_count >= 1:
		yaku.append({"name": "Iipeikou", "han": 1})
	var yakuhai: int = _yakuhai_count(sets, context)
	if yakuhai > 0:
		yaku.append({"name": "Yakuhai", "han": yakuhai})
	if _all_triplets(sets):
		yaku.append({"name": "Toitoi", "han": 2})
	if sets.filter(func(set): return set.type == "kan").size() >= 3:
		yaku.append({"name": "Sankantsu", "han": 2})
	if _same_triplet_three_suits(sets):
		yaku.append({"name": "Sanshoku Doukou", "han": 2})
	if _sequence_three_suits(sets):
		yaku.append({"name": "Sanshoku Doujun", "han": 2 if menzen else 1})
	if _is_ittsu(sets):
		yaku.append({"name": "Ittsu", "han": 2 if menzen else 1})
	if _is_outside_hand(sets, pair):
		if all_tiles.any(func(tile): return tile >= 27):
			yaku.append({"name": "Chanta", "han": 2 if menzen else 1})
		else:
			yaku.append({"name": "Junchan", "han": 3 if menzen else 2})
	if _is_shousangen(sets, pair):
		yaku.append({"name": "Shousangen", "han": 2})
	return yaku


func _yakuman_for(player_state: Dictionary, context: Dictionary, counts: Array[int], tiles: Array, divisions: Array) -> Array:
	var yakuman: Array = []
	if context.get("tenhou", false):
		yakuman.append({"name": "Tenhou", "yakuman": 1})
	if context.get("chiihou", false):
		yakuman.append({"name": "Chiihou", "yakuman": 1})
	if _is_kokushi(counts):
		var thirteen_sided := _is_kokushi_13_sided(counts, context)
		yakuman.append({"name": "Kokushi Musou 13-sided" if thirteen_sided else "Kokushi Musou", "yakuman": 2 if thirteen_sided else 1})
	var suuankou_value: int = _suuankou_yakuman_value(context, divisions)
	if suuankou_value > 0:
		yakuman.append({"name": "Suuankou Tanki" if suuankou_value == 2 else "Suuankou", "yakuman": suuankou_value})
	if _has_big_three_dragons(divisions):
		yakuman.append({"name": "Daisangen", "yakuman": 1})
	if _has_little_four_winds(divisions):
		yakuman.append({"name": "Shousuushi", "yakuman": 1})
	if _has_big_four_winds(divisions):
		yakuman.append({"name": "Daisuushi", "yakuman": 2})
	if _all_honors(tiles):
		yakuman.append({"name": "Tsuuiisou", "yakuman": 1})
	if _all_terminals(tiles):
		yakuman.append({"name": "Chinroutou", "yakuman": 1})
	if _all_green(tiles):
		yakuman.append({"name": "Ryuuiisou", "yakuman": 1})
	if _nine_gates(counts) and is_menzen(player_state):
		var pure_nine_gates := _is_pure_nine_gates(counts, context)
		yakuman.append({"name": "Junsei Chuuren Poutou" if pure_nine_gates else "Chuuren Poutou", "yakuman": 2 if pure_nine_gates else 1})
	if player_state.get("melds", []).size() + player_state.get("concealed_kans", []).size() >= 4:
		var kans := 0
		for meld in player_state.get("melds", []):
			if str(meld.get("type", "")).contains("kan"):
				kans += 1
		kans += player_state.get("concealed_kans", []).size()
		if kans >= 4:
			yakuman.append({"name": "Suukantsu", "yakuman": 1})
	return yakuman



func is_kokushi_tiles(tiles: Array) -> bool:
	return _is_kokushi(_counts_for(tiles))


func chi_options(closed: Array, discard_tile: int) -> Array:
	var options: Array = []
	var discard_base := base_tile(discard_tile)
	if discard_base < 0 or discard_base >= 27:
		return options
	var suit_start: int = int(discard_base / 9) * 9
	for offset in [-2, -1, 0]:
		var first: int = discard_base + offset
		if first < suit_start or first + 2 >= suit_start + 9:
			continue
		var sequence: Array = [first, first + 1, first + 2]
		var needed := _without_one(sequence, discard_base)
		for exact_needed in _exact_tile_combinations_for_bases(closed, needed):
			var option := sequence.duplicate()
			var needed_index := 0
			for i in range(option.size()):
				if option[i] == discard_base:
					option[i] = discard_tile
				else:
					option[i] = exact_needed[needed_index]
					needed_index += 1
			options.append(option)
	return options


func _exact_tile_combinations_for_bases(closed: Array, bases: Array) -> Array:
	var combinations: Array = [[]]
	for base in bases:
		var choices := _exact_tiles_for_base(closed, int(base))
		if choices.is_empty():
			return []
		var next_combinations: Array = []
		for existing in combinations:
			for choice in choices:
				var copy: Array = existing.duplicate()
				copy.append(choice)
				next_combinations.append(copy)
		combinations = next_combinations
	return combinations


func _exact_tiles_for_base(closed: Array, wanted_base: int) -> Array:
	var choices: Array = []
	for tile in closed:
		if base_tile(tile) == wanted_base and not choices.has(tile):
			choices.append(tile)
	choices.sort_custom(func(a: int, b: int) -> bool:
		return (1 if is_red_tile(a) else 0) < (1 if is_red_tile(b) else 0)
	)
	return choices


func can_pon(closed: Array, discard_tile: int) -> bool:
	return _tile_count(closed, base_tile(discard_tile)) >= 2


func can_open_kan(closed: Array, discard_tile: int) -> bool:
	return _tile_count(closed, base_tile(discard_tile)) >= 3


func added_kan_tiles(player_state: Dictionary) -> Array:
	var result: Array[int] = []
	var closed: Array = state_closed_tiles(player_state)
	for meld in player_state.get("melds", []):
		if str(meld.get("type", "")) != "pon":
			continue
		var meld_tiles: Array = meld.get("tiles", [])
		if meld_tiles.is_empty():
			continue
		var base: int = base_tile(meld_tiles[0])
		if _tile_count(closed, base) >= 1 and not result.has(base):
			result.append(base)
	return sorted_tiles(result)


func concealed_kan_tiles(closed: Array) -> Array:
	var result: Array[int] = []
	var counts: Array[int] = _counts_for(closed)
	for tile in range(34):
		if counts[tile] == 4:
			result.append(tile)
	return result


func remove_tiles_once(tiles: Array, to_remove: Array) -> Array:
	var result: Array = tiles.duplicate()
	for tile in to_remove:
		var index: int = _find_tile_prefer_exact(result, tile)
		if index != -1:
			result.remove_at(index)
	return sorted_tiles(result)


func remove_tiles_once_keep_order(tiles: Array, to_remove: Array) -> Array:
	var result: Array = tiles.duplicate()
	for tile in to_remove:
		var index: int = _find_tile_prefer_exact(result, tile)
		if index != -1:
			result.remove_at(index)
	return result


func state_closed_tiles(player_state: Dictionary) -> Array:
	var tiles: Array = player_state.get("closed", []).duplicate()
	var drawn: int = player_state.get("drawn_tile", -1)
	if drawn != -1:
		tiles.append(drawn)
	return tiles


func _standard_divisions(player_state: Dictionary, counts: Array[int]) -> Array:
	var meld_count: int = player_state.get("melds", []).size() + player_state.get("concealed_kans", []).size()
	var needed_sets: int = 4 - meld_count
	var fixed_sets: Array = []
	for meld in player_state.get("melds", []):
		fixed_sets.append(_meld_as_set(meld, true))
	for meld in player_state.get("concealed_kans", []):
		fixed_sets.append(_meld_as_set(meld, false))
	var divisions: Array = []
	for pair_tile in range(34):
		if counts[pair_tile] >= 2:
			var remaining: Array[int] = counts.duplicate()
			remaining[pair_tile] -= 2
			for sets in _closed_set_divisions(remaining, needed_sets):
				var all_sets: Array = fixed_sets.duplicate(true)
				for set in sets:
					all_sets.append(set)
				divisions.append({"pair": pair_tile, "sets": all_sets})
	return divisions


func _closed_set_divisions(counts: Array[int], remaining_sets: int) -> Array:
	var first := -1
	for i in range(34):
		if counts[i] > 0:
			first = i
			break
	if first == -1:
		return [[]] if remaining_sets == 0 else []
	if remaining_sets <= 0:
		return []
	var result: Array = []
	if counts[first] >= 3:
		counts[first] -= 3
		for rest in _closed_set_divisions(counts, remaining_sets - 1):
			var sets: Array = [{"type": "triplet", "tiles": [first, first, first], "open": false}]
			sets.append_array(rest)
			result.append(sets)
		counts[first] += 3
	if first < 27:
		var suit_start := int(first / 9) * 9
		var pos := first - suit_start
		if pos <= 6 and counts[first + 1] > 0 and counts[first + 2] > 0:
			counts[first] -= 1
			counts[first + 1] -= 1
			counts[first + 2] -= 1
			for rest in _closed_set_divisions(counts, remaining_sets - 1):
				var sets: Array = [{"type": "sequence", "tiles": [first, first + 1, first + 2], "open": false}]
				sets.append_array(rest)
				result.append(sets)
			counts[first] += 1
			counts[first + 1] += 1
			counts[first + 2] += 1
	return result


func _meld_as_set(meld: Dictionary, is_open: bool) -> Dictionary:
	var tiles: Array = []
	for tile in meld.get("tiles", []):
		tiles.append(base_tile(tile))
	tiles.sort()
	var type: String = "triplet"
	if tiles.size() >= 3 and tiles[0] + 1 == tiles[1] and tiles[1] + 1 == tiles[2]:
		type = "sequence"
	elif tiles.size() == 4:
		type = "kan"
	return {"type": type, "tiles": tiles, "open": is_open}


func available_red_five(tile: int, player_state: Dictionary, red_five_count: int) -> int:
	if red_five_count <= 0 or tile < 0 or tile >= 27 or tile % 9 != 4:
		return -1
	var red: int = RED_TILES[tile / 9]
	var copies := 2 if red == RED_P and red_five_count == 4 else 1
	return red if _all_tiles(player_state).count(red) < copies else -1


func _all_tiles(player_state: Dictionary) -> Array:
	var tiles := state_closed_tiles(player_state)
	for meld in player_state.get("melds", []):
		tiles.append_array(meld.get("tiles", []))
	for meld in player_state.get("concealed_kans", []):
		tiles.append_array(meld.get("tiles", []))
	return tiles


func _all_base_tiles(player_state: Dictionary) -> Array:
	return _all_tiles(player_state).map(base_tile)


func _is_tanyao(counts: Array[int]) -> bool:
	for tile in range(34):
		if counts[tile] > 0 and _is_terminal_or_honor(tile):
			return false
	return true


func _is_terminal_or_honor(tile: int) -> bool:
	return tile >= 27 or tile % 9 == 0 or tile % 9 == 8


func _is_pinfu(division: Dictionary, context: Dictionary, wait: WaitType) -> bool:
	return wait == WaitType.RYANMEN \
		and _value_pair_fu(division.pair, context) == 0 \
		and division.sets.all(func(set): return set.type == "sequence")


func _ipeikou_count(sets: Array) -> int:
	var seqs: Array = []
	for set in sets:
		if set.type == "sequence" and not set.open:
			seqs.append("%d-%d-%d" % [set.tiles[0], set.tiles[1], set.tiles[2]])
	var pairs := 0
	var used: Array = []
	for key in seqs:
		if used.has(key):
			continue
		if seqs.count(key) >= 2:
			pairs += 1
			used.append(key)
	return pairs


func fixed_yakuhai_han(state: Dictionary, context: Dictionary) -> int:
	var sets: Array = []
	for meld in state.get("melds", []) + state.get("concealed_kans", []):
		sets.append(_meld_as_set(meld, true))
	var yakuhai := _yakuhai_count(sets, context)
	var allowed := _filter_allowed_yaku([{"name": "Yakuhai", "han": yakuhai}], context)
	return _sum_han(allowed)


func _yakuhai_count(sets: Array, context: Dictionary) -> int:
	var count := 0
	var seat_wind: int = 27 + int(context.get("seat_wind", 0))
	var round_wind: int = 27 + int(context.get("round_wind", 0))
	for set in sets:
		if not (set.type == "triplet" or set.type == "kan"):
			continue
		var tile: int = int(set.tiles[0])
		if tile >= 31:
			count += 1
		if tile == seat_wind:
			count += 1
		if tile == round_wind:
			count += 1
	return count


func _all_triplets(sets: Array) -> bool:
	for set in sets:
		if set.type == "sequence":
			return false
	return true


func _is_sanankou(sets: Array, ron_triplet_index: int) -> bool:
	var count := 0
	for index in range(sets.size()):
		var set: Dictionary = sets[index]
		if index != ron_triplet_index and not set.open and (set.type == "triplet" or set.type == "kan"):
			count += 1
	return count >= 3


func _same_triplet_three_suits(sets: Array) -> bool:
	for rank in range(9):
		var hits := [false, false, false]
		for set in sets:
			if set.type == "triplet" or set.type == "kan":
				var tile: int = set.tiles[0]
				if tile < 27 and tile % 9 == rank:
					hits[int(tile / 9)] = true
		if hits[0] and hits[1] and hits[2]:
			return true
	return false


func _sequence_three_suits(sets: Array) -> bool:
	for start in range(7):
		var hits := [false, false, false]
		for set in sets:
			if set.type == "sequence" and set.tiles[0] % 9 == start:
				hits[int(set.tiles[0] / 9)] = true
		if hits[0] and hits[1] and hits[2]:
			return true
	return false


func _is_ittsu(sets: Array) -> bool:
	for suit in range(3):
		var base := suit * 9
		var has_123 := false
		var has_456 := false
		var has_789 := false
		for set in sets:
			if set.type == "sequence":
				if set.tiles == [base, base + 1, base + 2]:
					has_123 = true
				if set.tiles == [base + 3, base + 4, base + 5]:
					has_456 = true
				if set.tiles == [base + 6, base + 7, base + 8]:
					has_789 = true
		if has_123 and has_456 and has_789:
			return true
	return false


func _is_outside_hand(sets: Array, pair: int) -> bool:
	if not _is_terminal_or_honor(pair) or not sets.any(func(set): return set.type == "sequence"):
		return false
	for set in sets:
		if not set.tiles.any(_is_terminal_or_honor):
			return false
	return true


func _is_honroutou(tiles: Array) -> bool:
	var has_terminal := false
	var has_honor := false
	for tile in tiles:
		if not _is_terminal_or_honor(tile):
			return false
		if tile >= 27:
			has_honor = true
		else:
			has_terminal = true
	return has_terminal and has_honor


func _is_shousangen(sets: Array, pair: int) -> bool:
	if pair < 31:
		return false
	var dragon_triplets := 0
	for set in sets:
		if (set.type == "triplet" or set.type == "kan") and set.tiles[0] >= 31:
			dragon_triplets += 1
	return dragon_triplets == 2


func _is_honitsu(tiles: Array) -> bool:
	var suit := -1
	var has_honor := false
	for tile in tiles:
		if tile >= 27:
			has_honor = true
		else:
			var tile_suit := int(tile / 9)
			if suit == -1:
				suit = tile_suit
			elif suit != tile_suit:
				return false
	return suit != -1 and has_honor


func _is_chinitsu(tiles: Array) -> bool:
	var suit := -1
	for tile in tiles:
		if tile >= 27:
			return false
		var tile_suit := int(tile / 9)
		if suit == -1:
			suit = tile_suit
		elif suit != tile_suit:
			return false
	return suit != -1


func _all_honors(tiles: Array) -> bool:
	for tile in tiles:
		if tile < 27:
			return false
	return true


func _all_terminals(tiles: Array) -> bool:
	for tile in tiles:
		if tile >= 27 or not _is_terminal_or_honor(tile):
			return false
	return true


func _all_green(tiles: Array) -> bool:
	for tile in tiles:
		if not [19, 20, 21, 23, 25, 32].has(tile):
			return false
	return true


func _nine_gates(counts: Array[int]) -> bool:
	for suit in range(3):
		var base := suit * 9
		var ok := counts[base] >= 3 and counts[base + 8] >= 3
		for i in range(1, 8):
			ok = ok and counts[base + i] >= 1
		var total := 0
		for i in range(9):
			total += counts[base + i]
		if ok and total == 14:
			return true
	return false


func _is_pure_nine_gates(counts: Array[int], context: Dictionary) -> bool:
	var winning_base := _winning_tile_base(context)
	if winning_base < 0 or winning_base >= 27:
		return false
	var before_counts: Array[int] = counts.duplicate()
	before_counts[winning_base] -= 1
	if before_counts[winning_base] < 0:
		return false
	var suit_start := int(winning_base / 9) * 9
	for tile in range(34):
		var expected := 0
		if tile >= suit_start and tile < suit_start + 9:
			if tile == suit_start or tile == suit_start + 8:
				expected = 3
			else:
				expected = 1
		if before_counts[tile] != expected:
			return false
	return true


func _has_big_three_dragons(divisions: Array) -> bool:
	for division in divisions:
		var dragons := 0
		for set in division.sets:
			if (set.type == "triplet" or set.type == "kan") and set.tiles[0] >= 31:
				dragons += 1
		if dragons == 3:
			return true
	return false


func _has_little_four_winds(divisions: Array) -> bool:
	for division in divisions:
		if division.pair < 27 or division.pair > 30:
			continue
		var winds := 0
		for set in division.sets:
			if (set.type == "triplet" or set.type == "kan") and set.tiles[0] >= 27 and set.tiles[0] <= 30:
				winds += 1
		if winds == 3:
			return true
	return false


func _has_big_four_winds(divisions: Array) -> bool:
	for division in divisions:
		var winds := 0
		for set in division.sets:
			if (set.type == "triplet" or set.type == "kan") and set.tiles[0] >= 27 and set.tiles[0] <= 30:
				winds += 1
		if winds == 4:
			return true
	return false


func _suuankou_yakuman_value(context: Dictionary, divisions: Array) -> int:
	var winning_base := _winning_tile_base(context)
	for division in divisions:
		var closed_triplets := 0
		for set in division.sets:
			if (set.type == "triplet" or set.type == "kan") and not set.open:
				closed_triplets += 1
		if closed_triplets >= 4:
			var tanki: bool = winning_base != -1 and division.pair == winning_base
			if tanki:
				return 2
			if context.get("win_type", "tsumo") == "tsumo":
				return 1
	return 0


func _is_kokushi_13_sided(counts: Array[int], context: Dictionary) -> bool:
	var winning_base := _winning_tile_base(context)
	if not KOKUSHI_TILES.has(winning_base):
		return false
	var pair_tile := -1
	for tile in KOKUSHI_TILES:
		if counts[tile] == 2:
			pair_tile = tile
		elif counts[tile] != 1:
			return false
	for tile in range(34):
		if not KOKUSHI_TILES.has(tile) and counts[tile] > 0:
			return false
	return pair_tile == winning_base


func _winning_tile_base(context: Dictionary) -> int:
	var tile: int = context.get("winning_tile", -1)
	var base := base_tile(tile)
	if base < 0 or base >= 34:
		return -1
	return base


func _is_riichi(player_state: Dictionary) -> bool:
	return player_state.get("riichi", false) or player_state.get("double_riichi", false)


func _count_all_dora(player_state: Dictionary, context: Dictionary, tiles: Array) -> int:
	var dora: int = 0
	for tile in tiles:
		if is_red_tile(tile):
			dora += 1
	var indicators: Array = context.get("dora_indicators", []).duplicate()
	if _is_riichi(player_state):
		indicators.append_array(context.get("ura_indicators", []))
	var counts := _counts_for(tiles)
	for indicator in indicators:
		var dora_tile := dora_from_indicator(indicator)
		if dora_tile >= 0:
			dora += counts[dora_tile]
	return dora


func _calculate_division_fu(division: Dictionary, placement: Dictionary, context: Dictionary, menzen: bool, is_tsumo: bool, has_pinfu: bool) -> int:
	var fu := 20
	if is_tsumo:
		if not has_pinfu:
			fu += 2
	elif menzen:
		fu += 10
	fu += _value_pair_fu(division.pair, context)
	if placement.wait == WaitType.TANKI or placement.wait == WaitType.KANCHAN_OR_PENCHAN:
		fu += 2
	for index in range(division.sets.size()):
		var set: Dictionary = division.sets[index]
		if set.type == "triplet" or set.type == "kan":
			var terminal := _is_terminal_or_honor(set.tiles[0])
			var base_fu := 8 if terminal else 4
			if set.open or index == placement.ron_triplet_index:
				base_fu = base_fu / 2
			if set.type == "kan":
				base_fu *= 4
			fu += base_fu
	if fu == 20 and not is_tsumo:
		fu = 30
	return int(ceil(float(fu) / 10.0)) * 10


func _value_pair_fu(pair: int, context: Dictionary) -> int:
	var fu := 0
	if pair >= 31:
		fu += 2
	if pair == 27 + int(context.get("seat_wind", 0)):
		fu += 2
	if pair == 27 + int(context.get("round_wind", 0)):
		fu += 2
	return fu


func _winning_tile_placements(division: Dictionary, winning_base: int, is_tsumo: bool) -> Array[Dictionary]:
	var placements: Array[Dictionary] = []
	if winning_base >= 0:
		if division.pair == winning_base:
			placements.append({"wait": WaitType.TANKI, "ron_triplet_index": -1})
		for index in range(division.sets.size()):
			var set: Dictionary = division.sets[index]
			# Called melds and completed concealed kans cannot receive the winning tile.
			if set.open or set.type == "kan" or not set.tiles.has(winning_base):
				continue
			if set.type == "triplet":
				placements.append({"wait": WaitType.SHANPON, "ron_triplet_index": -1 if is_tsumo else index})
			else:
				placements.append({"wait": _sequence_wait_type(set.tiles, winning_base), "ron_triplet_index": -1})
	if placements.is_empty():
		placements.append({"wait": WaitType.UNKNOWN, "ron_triplet_index": -1})
	return placements


func _sequence_wait_type(tiles: Array, winning_base: int) -> WaitType:
	var first: int = tiles[0]
	var position := winning_base - first
	var first_rank := first % 9
	if (position == 0 and first_rank <= 5) or (position == 2 and first_rank >= 1):
		return WaitType.RYANMEN
	return WaitType.KANCHAN_OR_PENCHAN


func payments_for_base(base_points: int, winner_seat: int, loser_seat: int, is_tsumo: bool, dealer_seat: int, honba: int) -> Array:
	var payments := [0, 0, 0, 0]
	if is_tsumo:
		for seat in range(4):
			if seat == winner_seat:
				continue
			var multiplier := 2 if winner_seat == dealer_seat or seat == dealer_seat else 1
			payments[seat] = _round_100(base_points * multiplier) + honba * 100
	elif loser_seat >= 0:
		payments[loser_seat] = _round_100(base_points * (6 if winner_seat == dealer_seat else 4)) + honba * 300
	return payments


func score_meets_han_constraint(score: Dictionary, rules: Dictionary) -> bool:
	var non_dora_han: int = _non_dora_han_from_score(score)
	return _passes_han_constraint(non_dora_han, int(score.get("fu", 0)), int(score.get("yakuman", 0)), rules)


func _passes_han_constraint(non_dora_han: int, fu: int, yakuman_count: int, rules: Dictionary) -> bool:
	var limit: String = str(rules.get("han_constraint", "1"))
	if yakuman_count > 0:
		return true
	if limit == "yakuman":
		return non_dora_han >= 13
	if limit == "mangan":
		return _base_points_for_han_fu(non_dora_han, fu) >= 2000
	var minimums := {
		"1": 1,
		"2": 2,
		"3": 3,
		"4": 4,
		"haneman": 6,
		"baiman": 8,
		"sanbaiman": 11
	}
	return non_dora_han >= int(minimums.get(limit, 1))


func _base_points_for_han_fu(han: int, fu: int) -> int:
	if han <= 0:
		return 0
	if han >= 13:
		return 8000
	if han >= 11:
		return 6000
	if han >= 8:
		return 4000
	if han >= 6:
		return 3000
	var base_points := fu * int(pow(2, han + 2))
	if han >= 5 or base_points >= 2000:
		return 2000
	return base_points


func _non_dora_han_from_score(score: Dictionary) -> int:
	if int(score.get("yakuman", 0)) > 0:
		return 0
	var total := 0
	for item in score.get("yaku", []):
		if str(item.get("name", "")) == "Dora":
			continue
		total += int(item.get("han", 0))
	return total


func _filter_allowed_yaku(items: Array, context: Dictionary) -> Array:
	var rules: Dictionary = context.get("rules", {})
	var allowed: Dictionary = rules.get("allowed_yaku", {})
	if allowed.is_empty():
		return items
	var filtered: Array = []
	for item in items:
		var name: String = str(item.get("name", ""))
		if bool(allowed.get(name, true)):
			filtered.append(item)
	return filtered


func _round_100(value: int) -> int:
	return int(ceil(float(value) / 100.0)) * 100


func _sum_han(items: Array) -> int:
	var total := 0
	for item in items:
		total += int(item.get("han", 0))
	return total


func _sum_yakuman(items: Array) -> int:
	var total := 0
	for item in items:
		total += int(item.get("yakuman", 0))
	return total


func _score_summary(score: Dictionary) -> String:
	var names: Array[String] = []
	for item in score.get("yaku", []):
		names.append(display_yaku_name(item))
	if score.get("yakuman", 0) > 0:
		return "%dx yakuman: %s payments=%s" % [score.yakuman, ", ".join(names), str(score.payments)]
	return "%d han %d fu: %s payments=%s" % [score.han, score.fu, ", ".join(names), str(score.payments)]


func display_yaku_name(item: Dictionary) -> String:
	var name: String = str(item.get("name", "?"))
	if name == "Dora" or (name == "Yakuhai" and int(item.get("han", 0)) > 1):
		return "%s(%d)" % [name, int(item.get("han", 0))]
	return name


func _copy_player_state(player_state: Dictionary) -> Dictionary:
	return {
		"closed": player_state.get("closed", []).duplicate(),
		"drawn_tile": player_state.get("drawn_tile", -1),
		"melds": player_state.get("melds", []).duplicate(true),
		"concealed_kans": player_state.get("concealed_kans", []).duplicate(true),
		"riichi": player_state.get("riichi", false),
		"riichi_pending": player_state.get("riichi_pending", false),
		"riichi_discard_index": player_state.get("riichi_discard_index", -1),
		"double_riichi": player_state.get("double_riichi", false),
		"double_riichi_pending": player_state.get("double_riichi_pending", false),
		"ippatsu": player_state.get("ippatsu", false),
		"draw_count": player_state.get("draw_count", 0),
		"temporary_furiten": player_state.get("temporary_furiten", false),
		"riichi_furiten": player_state.get("riichi_furiten", false),
		"rinshan_draw": player_state.get("rinshan_draw", false)
	}


func _counts_for(tiles: Array) -> Array[int]:
	var counts: Array[int] = []
	counts.resize(34)
	for i in range(34):
		counts[i] = 0
	for tile in tiles:
		var base := base_tile(tile)
		if typeof(tile) == TYPE_INT and base >= 0 and base < 34:
			counts[base] += 1
	return counts


func _is_kokushi(counts: Array[int]) -> bool:
	var pair_found := false
	for tile in KOKUSHI_TILES:
		if counts[tile] == 0:
			return false
		if counts[tile] >= 2:
			pair_found = true
	for tile in range(34):
		if not KOKUSHI_TILES.has(tile) and counts[tile] > 0:
			return false
	return pair_found


func _is_seven_pairs(counts: Array[int]) -> bool:
	var pairs := 0
	for count in counts:
		if count == 2:
			pairs += 1
		elif count != 0:
			return false
	return pairs == 7


func _can_form_standard_hand(counts: Array[int]) -> bool:
	return _can_form_standard_hand_with_set_count(counts, 4)


func _can_form_standard_hand_with_set_count(counts: Array[int], set_count: int) -> bool:
	for pair_tile in range(34):
		if counts[pair_tile] >= 2:
			var remaining: Array[int] = counts.duplicate()
			remaining[pair_tile] -= 2
			if _can_form_exact_sets(remaining, set_count):
				return true
	return false


func _can_form_exact_sets(counts: Array[int], remaining_sets: int) -> bool:
	var first: int = -1
	for i in range(34):
		if counts[i] > 0:
			first = i
			break
	if first == -1:
		return remaining_sets == 0
	if remaining_sets <= 0:
		return false

	if counts[first] >= 3:
		counts[first] -= 3
		if _can_form_exact_sets(counts, remaining_sets - 1):
			counts[first] += 3
			return true
		counts[first] += 3

	if first < 27:
		var suit_start: int = int(first / 9) * 9
		var pos: int = first - suit_start
		if pos <= 6 and counts[first + 1] > 0 and counts[first + 2] > 0:
			counts[first] -= 1
			counts[first + 1] -= 1
			counts[first + 2] -= 1
			if _can_form_exact_sets(counts, remaining_sets - 1):
				counts[first] += 1
				counts[first + 1] += 1
				counts[first + 2] += 1
				return true
			counts[first] += 1
			counts[first + 1] += 1
			counts[first + 2] += 1

	return false


func _tile_count(tiles: Array, wanted: int) -> int:
	var count := 0
	for tile in tiles:
		if base_tile(tile) == base_tile(wanted):
			count += 1
	return count


func _find_tile_by_base(tiles: Array, wanted_base: int) -> int:
	for i in range(tiles.size()):
		if base_tile(tiles[i]) == wanted_base:
			return i
	return -1


func _find_tile_prefer_exact(tiles: Array, wanted: int) -> int:
	var exact := tiles.find(wanted)
	if exact != -1:
		return exact
	return _find_tile_by_base(tiles, base_tile(wanted))


func _same_tile_set(a: Array, b: Array) -> bool:
	var left: Array = []
	var right: Array = []
	for tile in a:
		if not left.has(base_tile(tile)):
			left.append(base_tile(tile))
	for tile in b:
		if not right.has(base_tile(tile)):
			right.append(base_tile(tile))
	left.sort()
	right.sort()
	return left == right


func _without_one(tiles: Array, tile_to_remove: int) -> Array:
	var result: Array = tiles.duplicate()
	var index: int = result.find(tile_to_remove)
	if index != -1:
		result.remove_at(index)
	return result
