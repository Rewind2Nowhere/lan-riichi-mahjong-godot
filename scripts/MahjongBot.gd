extends RefCounted

const PLACE_VALUES := [1, 5, 25, 125, 625, 3125, 15625, 78125, 390625]
const HONOR_KEY := 1953125
var suit_shapes: Dictionary = {}


@warning_ignore("integer_division")
func choose_discard(state: Dictionary, table: Dictionary, seat: int, accept: Callable = Callable()) -> Dictionary:
	var tiles: Array = MahjongRules.state_closed_tiles(state)
	var fixed_sets: int = state.melds.size() + state.concealed_kans.size()
	var codes := _tile_codes(tiles)
	var remaining := unseen_tiles(tiles, table)
	var threats: Array = []
	for opponent in range(table.player_states.size()):
		if opponent != seat and table.player_states[opponent].get("riichi", false):
			threats.append(_tile_codes(table.all_discards[opponent]))
	var bonuses := PackedInt32Array()
	bonuses.resize(34)
	for indicator in table.dora_indicators:
		bonuses[MahjongRules.dora_from_indicator(indicator)] += 1

	var candidates: Array[Dictionary] = []
	var tested := {}
	var best_distance := 9
	for index in range(tiles.size()):
		var tile: int = tiles[index]
		var base: int = MahjongRules.base_tile(tile)
		if tested.has(tile) or state.get("kuikae_forbidden", []).has(base):
			continue
		tested[tile] = true
		codes[base / 9] -= PLACE_VALUES[base % 9]
		var distance := shanten(codes, fixed_sets)
		codes[base / 9] += PLACE_VALUES[base % 9]
		best_distance = mini(best_distance, distance)
		var danger := 0
		for river in threats:
			if _copies(river, base) == 0:
				danger += 1
		candidates.append({
			"index": -1 if index == state.closed.size() else index,
			"tile": tile, "base": base, "distance": distance, "danger": danger
		})

	# When behind a riichi, prefer tiles already discarded by the riichi players.
	var defend := not threats.is_empty() and best_distance > 0
	var best_priority := 99
	for candidate in candidates:
		best_priority = mini(best_priority, _priority(candidate, defend))
	var best: Dictionary = {}
	for candidate in candidates:
		if _priority(candidate, defend) != best_priority:
			continue
		var base: int = candidate.base
		codes[base / 9] -= PLACE_VALUES[base % 9]
		var effective: Array[int] = []
		var ukeire := 0
		for next_base in range(34):
			if remaining[next_base] <= 0:
				continue
			codes[next_base / 9] += PLACE_VALUES[next_base % 9]
			if shanten(codes, fixed_sets) < candidate.distance:
				effective.append(next_base)
				ukeire += remaining[next_base]
			codes[next_base / 9] -= PLACE_VALUES[next_base % 9]
		codes[base / 9] += PLACE_VALUES[base % 9]
		candidate.effective = effective
		candidate.ukeire = ukeire
		candidate.bonus = bonuses[base] + int(MahjongRules.RED_TILES.has(candidate.tile))
		if accept.is_valid() and not accept.call(candidate):
			continue
		if best.is_empty() or _better_discard(candidate, best):
			best = candidate
	return best


func hand_distance(tiles: Array, fixed_sets: int) -> int:
	return shanten(_tile_codes(tiles), fixed_sets)


func _priority(candidate: Dictionary, defend: bool) -> int:
	return int(candidate.distance) + 10 * int(candidate.danger) * int(defend)


func _better_discard(candidate: Dictionary, best: Dictionary) -> bool:
	if candidate.ukeire != best.ukeire:
		return candidate.ukeire > best.ukeire
	if candidate.danger != best.danger:
		return candidate.danger < best.danger
	if candidate.bonus != best.bonus:
		return candidate.bonus < best.bonus
	return candidate.index == -1


func unseen_tiles(own_tiles: Array, table: Dictionary) -> PackedInt32Array:
	var remaining := PackedInt32Array()
	remaining.resize(34)
	remaining.fill(4)
	_subtract_tiles(remaining, own_tiles)
	_subtract_tiles(remaining, table.dora_indicators)
	for river in table.discards:
		_subtract_tiles(remaining, river)
	for player in table.player_states:
		for group in player.melds:
			_subtract_tiles(remaining, group.tiles)
		for group in player.concealed_kans:
			# The two visible tiles establish the base tile of all four copies.
			remaining[MahjongRules.base_tile(group.tiles[1])] -= group.tiles.size()
	# During chankan the exposed tile is in neither the river nor a meld.
	if table.get("robbed_kan", false):
		_subtract_tiles(remaining, [table.last_discard])
	return remaining


func _subtract_tiles(remaining: PackedInt32Array, tiles: Array) -> void:
	for tile in tiles:
		remaining[MahjongRules.base_tile(tile)] -= 1


@warning_ignore("integer_division")
func _tile_codes(tiles: Array) -> PackedInt32Array:
	var codes := PackedInt32Array([0, 0, 0, 0])
	for tile in tiles:
		var base: int = MahjongRules.base_tile(tile)
		codes[base / 9] += PLACE_VALUES[base % 9]
	return codes


@warning_ignore("integer_division")
func _copies(codes: PackedInt32Array, base: int) -> int:
	# Rivers can contain at most four copies of any base tile, just like a hand.
	return (codes[base / 9] / PLACE_VALUES[base % 9]) % 5


@warning_ignore("integer_division")
func shanten(codes: PackedInt32Array, fixed_sets: int) -> int:
	var profiles: Array[PackedInt32Array] = [
		_shapes(codes[0], true), _shapes(codes[1], true),
		_shapes(codes[2], true), _shapes(codes[3], false)
	]
	var best := 8
	for a in profiles[0]:
		for b in profiles[1]:
			for c in profiles[2]:
				for d in profiles[3]:
					var melds := fixed_sets + (a >> 4) + (b >> 4) + (c >> 4) + (d >> 4)
					var heads := (a & 1) + (b & 1) + (c & 1) + (d & 1)
					if melds <= 4 and heads <= 1:
						var partials := ((a >> 1) & 7) + ((b >> 1) & 7) + ((c >> 1) & 7) + ((d >> 1) & 7)
						best = mini(best, 8 - 2 * melds - mini(partials, 4 - melds) - heads)
	if fixed_sets != 0 or best == -1:
		return best
	var distinct := 0
	var pairs := 0
	var orphans := 0
	var orphan_pair := false
	for base in range(34):
		var copies := _copies(codes, base)
		distinct += int(copies > 0)
		pairs += int(copies >= 2)
		if base >= 27 or base % 9 == 0 or base % 9 == 8:
			orphans += int(copies > 0)
			orphan_pair = orphan_pair or copies >= 2
	return mini(best, mini(6 - pairs + maxi(0, 7 - distinct), 13 - orphans - int(orphan_pair)))


@warning_ignore("integer_division")
func _shapes(code: int, suited: bool) -> PackedInt32Array:
	if code == 0:
		return PackedInt32Array([0])
	var key := code if suited else code + HONOR_KEY
	if suit_shapes.has(key):
		return suit_shapes[key]
	var first := 0
	while (code / PLACE_VALUES[first]) % 5 == 0:
		first += 1
	var one: int = PLACE_VALUES[first]
	var count := (code / one) % 5
	var best_partials := PackedInt32Array()
	best_partials.resize(10)
	best_partials.fill(-1)
	_merge_shapes(best_partials, _shapes(code - one, suited), 0, 0, 0)
	if count >= 2:
		var pair := _shapes(code - 2 * one, suited)
		_merge_shapes(best_partials, pair, 0, 1, 0)
		_merge_shapes(best_partials, pair, 0, 0, 1)
	if count >= 3:
		_merge_shapes(best_partials, _shapes(code - 3 * one, suited), 1, 0, 0)
	if suited:
		var adjacent := first <= 7 and (code / (5 * one)) % 5 > 0
		var gapped := first <= 6 and (code / (25 * one)) % 5 > 0
		if adjacent:
			_merge_shapes(best_partials, _shapes(code - 6 * one, true), 0, 1, 0)
		if gapped:
			_merge_shapes(best_partials, _shapes(code - 26 * one, true), 0, 1, 0)
		if adjacent and gapped:
			_merge_shapes(best_partials, _shapes(code - 31 * one, true), 1, 0, 0)

	# For an equal meld and head count, only the largest partial count matters.
	var profiles := PackedInt32Array()
	for slot in range(best_partials.size()):
		if best_partials[slot] >= 0:
			profiles.append(((slot / 2) << 4) | (best_partials[slot] << 1) | (slot % 2))
	suit_shapes[key] = profiles
	return profiles


func _merge_shapes(target: PackedInt32Array, source: PackedInt32Array, meld: int, partial: int, head: int) -> void:
	for profile in source:
		var melds := (profile >> 4) + meld
		var heads := (profile & 1) + head
		if melds <= 4 and heads <= 1:
			var slot := melds * 2 + heads
			target[slot] = maxi(target[slot], mini(4, ((profile >> 1) & 7) + partial))

