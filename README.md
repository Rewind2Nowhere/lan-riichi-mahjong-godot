# LAN Riichi Mahjong Prototype

A four-seat LAN riichi mahjong prototype built with Godot 4.6. It supports up to four seated players, with strategy bots in empty seats, and includes a 3D table, customizable rules, and local play statistics.

## Run

1. Open the project with Godot 4.6.x and run the main scene.
2. One player clicks `Host`. Other players enter the host's LAN address and port and click `Join`. Use `localhost` for another instance on the same computer.
3. In the **Room** card, the host assigns seats to the people or Agents who will play. The host sets the rules and clicks `Start Game`. Unseated participants watch, and bots fill empty seats.
4. Click a tile to discard it. Available actions appear below your hand. Riichi and win declarations are still available when a false declaration can be made.
5. Review the hand settlement at the end of each hand. It separates base payments, honba, riichi sticks, and other transfers, and shows what each payer paid for each win. The next hand starts automatically after 10 seconds. The host can advance earlier using `Next Hand`. Countdown and navigation remain visible when the settlement is hidden to view the table. The centered settlement panel includes each winner’s red winning tile. The last hand also shows the final standings, and each player can click `Return to Lobby` when ready.

The default port is UDP `42424`. Use the same project version on the host and clients so they use the same state synchronization protocol and ENet compression settings. New arrivals automatically spectate during an ongoing match, including during hand settlement. The host can assign them a seat for the next match. While a match is in progress, a bot takes over for a disconnected client. After an unexpected disconnection during a match, a client automatically retries the same room. It resumes the same match and role using its local device profile. Press Disconnect to cancel retries. The lobby supports room chat and stores the player name and play statistics locally, and calculates M.Rating from those statistics.

## Android

Install the Android APK and open the app in landscape. The game keeps a 16:9 play area. Tap a tile to select it, then tap the same tile again to discard it. The action buttons and spectator arrows use larger touch targets.

Android and Windows can join the same LAN room with matching versions. On either platform, enter the host device's LAN IP and UDP port. The default room port is 42424.

## Spectating

1. Click **Host** to open a room. Participants with no assigned seat, including the host, enter spectator mode when the host starts the game. Leaving all four seats empty starts a match between four bots.
2. Use the arrows beside the nearest hand to switch seats. **Show All Hands** turns the other three hands toward the center. **Show Viewed Hand Only** restores the single-hand view. Winning hands and hands revealed for tenpai at a draw are face up at settlement in either view.
3. Use **View Table** or **View Results** to switch between the table and settlement. The host can advance with **Next Hand**, whether seated or spectating. The settlement countdown also advances automatically.

Desktop spectators can view all four hands and the concealed-kan tiles that are usually face down. The wall order and unrevealed indicators remain hidden in spectator mode. The Agent API exposes only the caller's own hand and allowed public information. Unseated Agents can follow public play and settlement without an action list.

## Agent API

Start a room normally and let the agent join before the host starts the match if it needs a seat. Agents joining during a match receive the public spectator view. Run the bridge from this project directory using Godot 4.6.x. Start one process per agent with a different local TCP port. Bridge clients use their own session identity and do not read or update the desktop play statistics.

```powershell
$env:MAHJONG_AGENT_TOKEN = python -c "import secrets; print(secrets.token_hex(32))"
& ..\Godot_v4.6.1-stable_win64_console.exe --headless --path . --script res://scripts/AgentBridge.gd -- 47990
```

Give the calling agent the same token. The bridge listens on IPv4 loopback (`127.0.0.1`) and joins the Godot room over ENet using the room's LAN address and UDP port. Each TCP connection carries one UTF-8 JSON request and one JSON response, each terminated by a newline. Requests can contain up to 4,096 bytes before the newline.

```python
import json
import os
import socket

def request(op, **fields):
    message = {"token": os.environ["MAHJONG_AGENT_TOKEN"], "op": op, **fields}
    with socket.create_connection(("127.0.0.1", 47990), timeout=2) as conn:
        conn.sendall((json.dumps(message) + "\n").encode())
        with conn.makefile("r", encoding="utf-8") as reader:
            return json.loads(reader.readline())

request("join", host="127.0.0.1", port=42424, name="Agent")
state = request("observe")["state"]
# Poll observe until the match starts and an action is available.
# After choosing an action from state["actions"], send it with that revision.
# request("act", revision=state["revision"], action=chosen_action["id"])
```

- `join` starts connecting. Poll `observe` for `joining`, `lobby`, `playing`, `spectating`, `join_failed`, `reconnecting`, `settlement`, or `finished`. A registered agent waiting for the host to assign its seat reports `lobby` with seat `-1`. `leave` disconnects and cancels reconnect attempts.
- `observe` returns your seat and hand, the four rivers, visible dora indicators (including ura once revealed), four scores, round details, and available controls. Seat indices are 0–3. A turn or latest river seat of `-1` means no such seat is indicated. Round details include the hand serial, dealer, turn, honba, and riichi sticks. Completed hands include the settlement and the final hand adds standings. The settlement reports `winning_tiles` and `tenpai_waits` keyed by seat for wins and revealed tenpai at draws, respectively. Opponents' concealed hands, including hands revealed by the desktop UI at settlement, stay outside the API. The wall, hidden indicators, player profiles, chat, and raw snapshots are also excluded.
- `state.discard_history` lists the current hand's discards in order, including tiles later claimed. Each entry has `id`, `seat`, `tile`, and `from_draw` (`true` for tsumogiri and `false` for tedashi). `state.rivers` still represents the tiles currently in each river.
- `state.round.tiles_remaining` is the live-wall tile count shown on the table. It excludes dead-wall tiles. `state.decision_clock` reports the current decision generation, the active discarding player's clock (`turn`), and the caller's own clock (`own`). Each active clock includes `seat`, `free_ms`, and `reserve_ms`, or is `null` when inactive. Poll `observe` for the locally elapsed countdown. Other seats' claim clocks remain private.
- `state.riichi` lists each seat's current riichi status. The declaration tile has `riichi_declaration: true` in the discard history, even if a call removes it from the river. If a ron on the declaration tile cancels riichi, that entry also reports `riichi_cancelled: true`. `hand.riichi_pending` reports the caller's own declaration before discarding.
- `state.melds` lists public melds by seat. `from_seat` is the discarding seat, `called_tile` is the claimed tile, and `discard_id` refers to its discard-history entry. Added kan retains the original pon's source. Concealed kan has no source and uses `null` for its two face-down tiles in the public view. The owner can see all four in `hand.melds`.
- Once a match starts, `observe` includes its public settings under `state.rules`. The fields are `han_constraint` (a string, such as `"2"` or `"mangan"`), `enabled_yaku` and `disabled_yaku` (arrays of the names shown in **Allowed yaku**), `game_length` (`"tonpuu"` or `"hanchan"`), and `final_dealer_stop` (a boolean). The API uses the settings locked in by the host when the match started.
- `act` takes one listed action ID and its observation's `revision`. The host still checks turn, timing, and rule legality. An accepted API response queues the action. The bridge normally waits 450 ms before forwarding and shortens that pause near the decision deadline. If the decision ends during the pause, the queued action expires. Watch subsequent observations for the result. An outdated observation returns `stale_revision`, and a repeat on the same revision returns `action_pending`. Re-observe after either error.
- Actions cover hand discard (`discard:<index>`), drawn tile discard (`discard:drawn`), riichi followed by a discard, tsumo, ron, chi, pon, the three kinds of kan, pass, and the nine-terminals abort. Chi and kan choices include the applicable tile codes. Riichi and win declarations follow the desktop rules for false declarations. The host controls advancement after settlement.
- During an unexpected disconnection, keep the bridge process running. It retries using its existing seat identity and resumes observations after receiving the host's full state.

## Tile Atlas

The current table scene uses `res://assets/tile_faces.jpeg` for tile faces. The atlas mapping is 107x174 pixels per tile:

- Row 1: `0s 1s 2s 3s 4s 5s 6s 7s 8s 9s`
- Row 2: `0m 1m 2m 3m 4m 5m 6m 7m 8m 9m`
- Row 3: `0p 1p 2p 3p 4p 5p 6p 7p 8p 9p`
- Row 4: `1z 2z 3z 4z 5z 6z 7z back`

## Rule Settings

**Final dealer stops in first** is enabled by default. In East 4 of Tonpuu or South 4 of Hanchan, the match ends if the dealer would repeat after a win or draw and ranks first after point transfers. The usual ranking order breaks ties. Remaining riichi sticks are awarded at match end. Switch the option off to keep the usual dealer repeats in the final hand.

- Decision clock: default 5 seconds per decision plus a 20-second reserve for each player that resets at the start of every hand. The host can set 5–60 seconds per decision and 10–300 seconds of reserve in the lobby. The `Pass` button shows both remaining times after a draw or during a call. On your own draw it discards that tile. Running out of time passes on calls, discards the drawn tile on your turn, or discards the first permitted tile after chi or pon.

The main screen includes host-side rule settings. In a LAN game, the in-hand rule set is copied from the host when the host starts the game and is synchronized to all clients through `game_state.rules`.

- Initial points, default `25000`; current scores are initialized from this value.
- Game length: east-only (`Tonpuu`) or hanchan. Dealer advances through East 1-4, and hanchan continues through South 1-4.
- Tobi on/off. When enabled, any player dropping below 0 points after win payments, chombo, riichi payment, or exhaustive-draw noten payments immediately ends the match.
- Open tanyao on/off. When off, open tanyao does not count as a yaku.
- Han constraint: `1/2/3/4 han`, `Mangan`, `Haneman`, `Baiman`, `Sanbaiman`, or `Yakuman`. Dora and red dora do not satisfy this threshold. `Mangan` is checked by whether hand yaku han plus fu reaches mangan base points; `Yakuman` accepts either yakuman shapes or cumulative-yakuman hand yaku of 13+ han. The other limit names are checked by hand yaku han. The check happens when ron/tsumo is declared; a valid winning shape below the selected constraint is treated as chombo.
- Red five count: `0`, `3`, or `4`. With `0`, all fives are normal tiles. With `4`, one extra normal `5p` is replaced by a second `0p`, while the wall remains 136 tiles.
- Kan dora timing: reveal when a kan completes, or after the caller draws from the rinshan and discards. With delayed reveal, one discard reveals the indicators for all completed kans still waiting to be revealed.
- Multi-ron options: head bump, and triple-ron abortive draw.
- Abortive/nagashi options: kyuushu kyuuhai, four winds in the first row, four kans abortive draw, four players riichi, and nagashi mangan.
- Nagashi mangan mode: count it as a win, or count it as a draw. Draw mode still pays base mangan points, but leaves riichi sticks in the pool, does not charge honba payments, increases honba by 1, and uses dealer tenpai to decide repeat/dealer pass.
- Allowed yaku: the host can toggle any of the 41 supported yaku, including Three Quads (Sankantsu). Dora, red dora, and ura-dora are bonus han. Nagashi mangan has its own rule switch. A declaration without an allowed yaku is treated as chombo.

## Playing with bots

To play solo with three bots, host a room, assign yourself a seat in the Room card, and click `Start Game`. In multiplayer, choosing a seated player in another occupied seat swaps the two players. Assignments carry through the match. Bots use their own hand, public information, and the host's in-hand rules, including the allowed-yaku switches and minimum han.

- Bots compare shanten and live improving tiles, including seven pairs and thirteen orphans. They prefer to retain dora and red fives in otherwise equal hands. When behind against opposing riichi, they prioritize tiles those opponents have discarded.
- Chi and pon must lower shanten. In tenpai, bots check for a live winning tile with an allowed yaku and enough han. Further from tenpai, they require fixed value-honor sets that already meet the minimum. The winning-tile check respects open tanyao settings and excludes dora from the minimum.
- Open kan requires live tenpai and enough value to give up a closed hand, such as double value winds or claiming a visible dora. Bots consider concealed and added kan when the resulting hand keeps its shanten. After their own riichi, they only consider concealed kans that preserve the waits. Against opposing riichi or near the end of the live wall, they pass on calls and kans while still taking legal wins.
- Seats without a wait or a possible meld pass automatically after a short pause, with no call buttons. A matching wait opens the timed Ron and Pass controls even when furiten or a yaku rule would penalize the declaration. A possible meld also opens the timed controls.

The center wind marker shows the remaining live-wall tile count. A completed kan moves one live-wall tile to the dead wall, shown in gray. A floating green octahedron marks the original hand slot of each seat’s latest discard until that player draws or completes a call. The latest discard is green while it remains in the river, and the winning tile is red. Bots wait 0.95 seconds on their own turn before acting.

## Wall And Dora

- The shuffled 136-tile wall first reserves a 14-tile dead wall.
- Dead wall layout: 4 rinshan tiles, 5 dora indicators, 5 ura-dora indicators.
- One dora indicator is visible at hand start.
- The 3D table shows the dora indicators and reveals ura-dora indicators when a player in riichi wins by tsumo or ron.
- Each completed kan draws one rinshan tile and moves the last live-wall tile into the dead wall to keep it at 14 tiles. At most four kans can complete in a hand. An added kan can be robbed before it completes, so the robbed kan consumes no replacement tile and reveals no extra indicator.
- Ura-dora indicators are counted only for riichi wins, and only for the same number of visible dora indicators.
- Yakuman wins ignore dora and ura-dora.
- Kokushi musou 13-sided wait, suuankou tanki, and pure nine gates count as double yakuman.
- For an ambiguous hand, the game scores each interpretation after applying the allowed-yaku settings. It chooses the highest payment, including dora, among interpretations that meet the han constraint. The constraint itself is evaluated before dora. Each interpretation uses its own fu. Chiitoitsu and sequence-based interpretations are evaluated separately. Chiitoitsu can combine with Honroutou, Honitsu, or Chinitsu when the tiles qualify. Junchan replaces Chanta.
- Double riichi, ippatsu, haitei raoyue, and houtei raoyui are included.
- Rinshan kaihou and chankan are included.
- Tenhou and chiihou are included as yakuman.

## Round Progression

- The current dealer and honba are stored in `game_state.dealer_seat` and `game_state.honba`.
- Each seat's current wind is derived from `dealer_seat`; the table panel displays both the fixed seat label and the current wind.
- Seat wind and round wind are passed into scoring. A wind triplet/kan can count as self wind, round wind, or both; for example, East wind in East 1 as dealer is worth 2 yakuhai han. South round uses South as the round wind automatically.
- The dealer repeats if the dealer wins the hand, or if the wall exhausts and the dealer is tenpai.
- Tenpai checks are shape-based, including dealer-repeat checks, noten payments, false-riichi checks, and the local preview when declaring riichi. A tile already held in all four copies cannot be a wait. Zero-yaku hands and waits below the selected han constraint can still count as tenpai.
- On dealer repeat, honba increases by 1 and the dealer stays.
- If the dealer does not repeat, dealership moves to the next seat. A non-dealer win resets honba to 0. A draw adds one honba even when the dealer changes.
- Winning payments include honba. On tsumo, each non-winner pays `honba * 100` extra; on ron, the discarder pays `honba * 300` extra.
- Current points are stored in `game_state.scores` and updated after each legal win.
- A riichi declaration reserves a 1000-point stick when the player discards. If someone wins by ron on that declaration discard, the declaring player gets that stick back and the declaration is canceled. With tobi enabled, players below 1000 points cannot declare riichi.
- A legal winner receives the pooled riichi sticks. When a draw or chombo ends the match, including bankruptcy, remaining sticks go to the current leader. Otherwise the sticks carry to the next hand.
- Exhaustive draw applies noten payments: tenpai players split 3000 points, paid equally by noten players.
- With tobi enabled, any negative score after win payments, chombo, riichi payment, or exhaustive draw payment immediately ends the match.

## Tile Notation

Tiles are shown with standard compact notation:

- `1m` to `9m`: manzu
- `1p` to `9p`: pinzu
- `1s` to `9s`: souzu
- `1z` to `7z`: East, South, West, North, White, Green, Red
- `0m`, `0p`, `0s`: red fives. They sort as fives in hand order.

## Hand Layout

- The closed hand keeps 13 tiles on the left, sorted by `m`, `p`, `s`, `z`, then rank.
- Red fives sort with normal fives.
- The tile drawn each turn is stored separately as `drawn_tile` and shown on the far right with a small gap.
- If you discard a tile from the sorted 13-tile hand, the drawn tile joins the closed hand and the hand is sorted again.
- If you discard the drawn tile, the left 13-tile hand remains unchanged.

## Implemented

- ENet LAN host/join for seated players and spectators, with room chat, bot seat filling, and client reconnection.
- Seat assignment.
- 136-tile wall, shuffle, deal, draw, discard.
- Hand state split into sorted `closed`, separate `drawn_tile`, `melds`, and `concealed_kans`.
- Menzen detection: open melds break menzen; concealed kans do not.
- The discard claim window collects responses before resolving the discard. Ron takes priority over meld calls, and pon or open kan take priority over chi.
- Chi, pon, open kan, concealed kan, added kan, robbing added kan, ron. The final discard allows ron and pass. Concealed and added kans require a draw on the current turn.
- Kuikae prevents discarding the called tile immediately after chi or pon. For chi it also prevents discarding a tile that would complete the same two hand tiles from the other end. The game offers only calls that leave a permitted discard.
- Multiple ron declarations are collected before settlement. Riichi sticks go to the first legal ron winner in draw order. With head bump, only that legal winner collects a win payment. An invalid declaration can incur chombo. The triple-ron abort option requires three legal declarations and preserves the stick pool with no point exchange. The dealer repeats on triple-ron abort only when the dealer discarded the tile.
- Furiten is enforced for ron declarations: discard furiten, temporary same-turn furiten after passing a winning discard, and riichi furiten after passing a winning discard while in riichi. Declaring ron while furiten is treated as chombo.
- Riichi declaration while menzen. The prototype intentionally allows riichi even when not tenpai.
- Players can declare tsumo on their own draw or ron while their claim window is open. An illegal declaration can incur chombo.
- If the hand has a valid winning shape and yaku but fails the selected han constraint, the declaration is also treated as chombo.
- Chombo uses mangan-tsumo penalty payments as the base. If any other player is tenpai, the offender additionally pays each tenpai player that player's maximum possible ron payment over all current waits, including red fives allowed by the wall settings.
- False riichi is checked only at exhaustive draw, and only then causes chombo if the riichi player is not tenpai.
- After riichi, chi, pon, and open kan are blocked. Concealed kan must use the tile just drawn and preserve the locked hand's wait set.
- After riichi, every draw still gives the player a chance to declare tsumo. Declaring tsumo on an invalid shape, no-yaku hand, or hand below the han constraint causes chombo. If not declaring tsumo, only the drawn tile can be discarded.
- A riichi declaration is locked in when the player discards.
- Red fives: `0m`, `0p`, `0s`, replacing one normal five in each suit. The 0-red setting uses only normal fives; the 4-red setting replaces one extra `5p` with a second `0p`.
- Host-configured rule settings for initial points, length, tobi, open tanyao, han constraint, red-five count, and kan dora timing.
- Dealer repeat, honba, riichi sticks, noten payments, tobi ending, point settlement, and host-controlled next-hand dealing until east-only or hanchan completion.
- Dead wall, rinshan draw, dora and ura-dora indicator pools.
- Optional abortive draws for kyuushu kyuuhai, four winds in the first row, four kans, and four players riichi. These abortive draws do not move the dealer, increase honba by 1, and leave riichi sticks in the pool.
- Optional nagashi mangan at exhaustive draw, with win/draw settlement mode.
- Yaku-gated win checks: dora and red dora add han but do not count as yaku by themselves.
- Host-configured allowed-yaku checks filter non-dora yaku before dora is counted. Disabling a yaku removes its han/yakuman value from scoring; if no allowed yaku remains, the win is illegal.
- Yaku, fu, stacked yakuman, selected double yakuman, and per-seat payments. On ordinary self-draw, a dealer winner collects twice the base value from each opponent. A non-dealer winner collects twice the base value from the dealer and once the base value from each other opponent, before rounding and honba.
- Sanankou respects the winning method: a ron-completed triplet is not counted as concealed.
- Tsumo shape checks for standard hand, seven pairs, and kokushi musou.

## Scope

- The lobby starts from a random wall. It has no custom starting-hand editor.
- Tsumo and ron are scored for the implemented yaku and rule options. The project does not aim to cover every ruleset or tournament settlement.
- Seated clients receive their own concealed hand plus public table information. Desktop clients receive the hands shown at settlement. Desktop spectators can view all four hands. The remaining wall tiles and unrevealed indicators are masked for all remote clients. The host holds the full state and manages settlement and reconnects on the LAN. Each client receives a full snapshot for its role on entry, reconnect, and at the start of a hand. Later updates send changes to that visible state on the same reliable, ordered channel. Each full snapshot starts a new synchronization epoch. The client ignores updates from older epochs and waits for a fresh full snapshot after reconnecting.
- The built-in export presets target Windows Desktop and macOS.
