class_name RtdbStore
extends RoomStore
## Multiplayer room backed by Firebase Realtime Database (rooms/{code}).

const HEARTBEAT_MS := 3000
const QUIET_MS := 15000        # no live event for this long = the stream is dead
const RETRY_MS := 2000
const HOST_LATE_MS := 20000    # a lot this overdue means the host is stuck
const CODE_CHARS := "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"

var _listen_handle := -1
var _last_beat := 0
var _synced := false
var _last_event := 0           # ticks of the last live update
var _last_tick := 0
var _last_clock := 0
var _down_since := 0           # ticks when the link was lost, 0 = fine
var _next_resync := 0
var _resyncing := false
var _names_hash := 0
var _left := false
var _gone := 0                 # checks in a row that found no room
var _missed := 0               # heartbeats in a row that failed


func root() -> String:
	return "rooms/" + room_code


func is_online() -> bool:
	return true


func now_ms() -> int:
	return Firebase.server_now()


static func random_code() -> String:
	var s := ""
	for i in 6:
		s += CODE_CHARS[randi() % CODE_CHARS.length()]
	return s


## Create a new room with this device as host. Returns "" or an error.
func create(player_name: String) -> String:
	if not Firebase.is_signed_in():
		return "Please sign in to play online."
	my_uid = Firebase.uid
	await Firebase.sync_clock()
	for attempt in 5:
		room_code = random_code()
		var existing = await Firebase.get_value(root() + "/meta/host")
		if existing == null:
			break
	var now := now_ms()
	# Listed first, so a room can never exist without its maker seeing it.
	await Firebase.set_value("my_rooms/%s/%s" % [my_uid, room_code], now)
	var room := {
		"meta": {
			"host": my_uid, "creator": my_uid, "status": "lobby", "seed": randi() % 1000000, "created": now, "online": true,
			"settings": {"timer": 10, "win_mode": "season", "ai_fill": true, "difficulty": "medium"},
		},
		"players": {my_uid: {"name": player_name, "team": "", "joined": now, "seen": now}},
		"names": DB.room_names().merged({"by": player_name}),
	}
	if not await Firebase.set_value(root(), room):
		await Firebase.set_value("my_rooms/%s/%s" % [my_uid, room_code], null)
		return "Could not create room (check database rules)."
	# Show the room immediately; the live stream confirms and keeps it updated.
	state = room.duplicate(true)
	_synced = true
	changed.emit()
	_start_listening()
	return ""


func join(code: String, player_name: String) -> String:
	if not Firebase.is_signed_in():
		return "Please sign in to play online."
	my_uid = Firebase.uid
	await Firebase.sync_clock()
	room_code = code.strip_edges().to_upper()
	var meta = await Firebase.get_value(root() + "/meta")
	if meta == null:
		return "Room %s not found" % room_code
	var existing = await Firebase.get_value(root() + "/players/" + my_uid)
	if existing == null:
		if meta.get("status", "lobby") != "lobby":
			return "That auction has already started"
		var n = await Firebase.get_value(root() + "/players")
		if typeof(n) == TYPE_DICTIONARY and n.size() >= 10:
			return "Room is full"
		var now := now_ms()
		await Firebase.set_value(root() + "/players/" + my_uid,
			{"name": player_name, "team": "", "joined": now, "seen": now})
	var full = await Firebase.get_value(root())
	if typeof(full) == TYPE_DICTIONARY:
		state = full
		_use_names()
		_synced = true
		changed.emit()
	_start_listening()
	return ""


## Everyone sees the names of the host who made the room, even if another player
## takes over later. Rooms from older versions have none: then each sees their own.
func _use_names() -> void:
	var d = state.get("names", null)
	if typeof(d) == TYPE_DICTIONARY and not _left and hash(d) != _names_hash:
		_names_hash = hash(d)
		DB.use_room_names(d)


func _start_listening() -> void:
	_last_event = Time.get_ticks_msec()
	_last_tick = _last_event
	_last_clock = _last_event
	_listen_handle = Firebase.listen(root(), _on_event)


func _on_event(kind: String, path: String, data) -> void:
	if path == "/" and kind == "put":
		state = data if typeof(data) == TYPE_DICTIONARY else {}
		_use_names()
	elif kind == "put":
		Auction.put_path(state, path, data)
	elif kind == "patch" and typeof(data) == TYPE_DICTIONARY:
		for k in data:
			Auction.put_path(state, path.trim_suffix("/") + "/" + str(k), data[k])
	# Only a deleted room has no "meta" (a late heartbeat may leave a scrap of it).
	if not state.has("meta"):
		_room_gone()
		return
	_synced = true
	_last_event = Time.get_ticks_msec()
	changed.emit()


## The screen notices "closed", tells the player and goes home.
func _room_gone() -> void:
	if not closed and not _left:
		closed = true
		Game.log_net("%s was deleted" % room_code)


func _process(_dt: float) -> void:
	if closed or _left or room_code == "" or not _synced:
		return
	var t := Time.get_ticks_msec()
	# Back from the background (phone locked, tab hidden): what we have is old.
	if t - _last_tick > 5000:
		_link_down("woke up after %d s" % ((t - _last_tick) / 1000))
	# Our own heartbeat comes back on the stream every 3 s, so silence means the
	# stream has died, even if the connection never reported an error.
	elif t - _last_event > QUIET_MS and _down_since == 0:
		_link_down("no live updates for %d s" % ((t - _last_event) / 1000))
	_last_tick = t
	if _down_since > 0 and not _resyncing and t >= _next_resync:
		_resync()
	if t - _last_beat > HEARTBEAT_MS:
		_last_beat = t
		_beat()
	if t - _last_clock > 60000:
		_last_clock = t
		Firebase.sync_clock()


func _beat() -> void:
	if await Firebase.update(root(), {"players/%s/seen" % my_uid: Firebase.TIMESTAMP}):
		_missed = 0
	else:
		_missed += 1
		if _missed >= 2:
			_link_down("heartbeats failing")


func stalled() -> bool:
	return _down_since > 0


func _link_down(why: String) -> void:
	if _down_since == 0:
		_down_since = Time.get_ticks_msec()
		_next_resync = 0
		Game.log_net("%s link down: %s (host: %s, lot: %s)" % [room_code, why, is_host(), lot_key()])


## Fetch the whole room again and reopen the stream; retried until it works.
func _resync() -> void:
	_resyncing = true
	var full = await Firebase.get_value(root())
	# No room, or no network? If the server answers otherwise, count it as gone;
	# three in a row to be sure.
	if typeof(full) == TYPE_DICTIONARY:
		_gone = 0
	elif await Firebase.reachable() and await Firebase.get_value(root() + "/meta/host") == null:
		_gone += 1
	else:
		_gone = 0
	_resyncing = false
	if not is_inside_tree() or _listen_handle < 0:
		return
	if _gone >= 3 or (typeof(full) == TYPE_DICTIONARY and not full.has("meta")):
		_room_gone()
		return
	var t := Time.get_ticks_msec()
	if typeof(full) != TYPE_DICTIONARY:
		_next_resync = t + RETRY_MS
		return
	state = full
	_use_names()
	Firebase.relisten(_listen_handle)
	Game.log_net("%s link back after %.1f s" % [room_code, (t - _down_since) / 1000.0])
	_down_since = 0
	_last_event = t
	changed.emit()


## How long the current lot has been waiting for the host to close it, in ms.
func _overdue() -> int:
	var ends := int(auction().get("ends", 0))
	return now_ms() - ends if status() == "auction" and ends > 0 else 0


func link_message() -> String:
	if _down_since > 0:
		return "Reconnecting…" if Time.get_ticks_msec() - _down_since > 1500 else ""
	if is_host() or not status() in ["auction", "trade", "review"]:
		return ""
	var seen := int(state.get("players", {}).get(meta().get("host", ""), {}).get("seen", 0))
	if now_ms() - seen > 9000 or _overdue() > 6000:
		return "Waiting for the host…"
	return ""


func write(updates: Dictionary) -> bool:
	# Optimistic local apply so the UI responds immediately; the stream confirms.
	Auction.apply_updates(state, updates)
	changed.emit()
	if await Firebase.update(root(), updates):
		return true
	# It may or may not have gone through, so what we show can be wrong. Go back
	# to the server's version; the host then redoes the step if it's still due.
	_link_down("save failed: " + str(updates.keys()[0]).get_slice("/", 0))
	return false


func _transact_auction(fn: Callable) -> bool:
	var r: Dictionary = await Firebase.transaction(root() + "/auction", fn)
	return r.get("ok", false)


## Claim host if the current host has gone silent, or is online but hasn't
## closed a lot that is long overdue. Only the earliest-joined online player tries, and the claim is a transaction on meta/host.
func try_take_over_host() -> void:
	var players: Dictionary = state.get("players", {})
	var host: String = meta().get("host", "")
	var now := now_ms()
	var host_seen := int(players.get(host, {}).get("seen", 0))
	var stuck := _overdue() > HOST_LATE_MS
	if stalled() or (now - host_seen < 10000 and not stuck):
		return
	var candidates := []
	for uid in players:
		if uid != host and now - int(players[uid].get("seen", 0)) < 8000:
			candidates.append([int(players[uid].get("joined", 0)), uid])
	candidates.sort()
	if candidates.is_empty() or candidates[0][1] != my_uid:
		return
	Game.log_net("%s taking over as host (%s)" % [room_code, "lot overdue" if stuck else "host offline"])
	await Firebase.transaction(root() + "/meta/host", func(cur):
		return my_uid if cur == host else null)


func leave() -> void:
	_left = true
	if _listen_handle >= 0:
		Firebase.unlisten(_listen_handle)
		_listen_handle = -1
	if closed:
		# Our last heartbeat may have landed after the room was deleted.
		await get_tree().create_timer(1.0).timeout
	if room_code != "" and (closed or status() == "lobby"):
		await Firebase.set_value(root() + "/players/" + my_uid, null)
	queue_free()
