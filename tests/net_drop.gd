extends SceneTree
## Two players in an online room on a fake in-memory server that misbehaves:
## saves fail, live updates go silent, the host freezes or vanishes. The room
## must get going again by itself every time. No network needed (about 60 s).
##   godot --headless --path . -s res://tests/net_drop.gd


class FakeServer extends Node:
	var data := {}
	var subs := {}
	var n := 0
	var fail_writes := {}    # uid -> true: this player's saves time out
	var silent := {}         # handle -> true: stream is dead until reopened
	var who := ""            # player the next call belongs to

	func _norm(v):
		return JSON.parse_string(JSON.stringify(_ts(v)))

	func _ts(v):
		if typeof(v) == TYPE_DICTIONARY:
			if v.has(".sv"):
				return now()
			var o := {}
			for k in v:
				o[k] = _ts(v[k])
			return o
		return v

	func now() -> int:
		return int(Time.get_unix_time_from_system() * 1000.0)

	var lists := {}          # my_rooms

	func _rel(path: String) -> String:
		return "/".join(path.split("/").slice(2))

	func _push(kind: String, path: String, v) -> void:
		for h in subs:
			if not silent.has(h):
				subs[h].call(kind, "/" + path, v)

	func server_offset():
		return 0

	func get_value(path: String):
		await get_tree().create_timer(0.03).timeout
		if path.begins_with("my_rooms/"):
			return Auction.read_path(lists, path.trim_prefix("my_rooms/"))
		if data.is_empty():
			return null
		return data.duplicate(true) if _rel(path) == "" else Auction.read_path(data, _rel(path))

	func update(_path: String, up: Dictionary) -> bool:
		for uid in fail_writes:
			if who == uid or up.has("players/%s/seen" % uid):
				await get_tree().create_timer(0.5).timeout
				return false
		await get_tree().create_timer(0.03).timeout
		var u = _norm(up)
		Auction.apply_updates(data, u)
		_push("patch", "", u)
		return true

	func set_value(path: String, v) -> bool:
		if path.begins_with("my_rooms/"):
			Auction.put_path(lists, path.trim_prefix("my_rooms/"), _norm(v))
			return true
		if _rel(path) == "":
			data = _norm(v) if v != null else {}
			_push("put", "", _norm(v))
			return true
		Auction.put_path(data, _rel(path), _norm(v))
		_push("put", _rel(path), _norm(v))
		return true

	func transaction(path: String, fn: Callable, _tries: int) -> Dictionary:
		await get_tree().create_timer(0.05).timeout
		var cur = Auction.read_path(data, _rel(path))
		var nv = fn.call(cur.duplicate(true) if typeof(cur) == TYPE_DICTIONARY else cur)
		if nv == null:
			return {"ok": false, "value": cur}
		await set_value(path, nv)
		return {"ok": true, "value": nv}

	func listen(_path: String, cb: Callable) -> int:
		n += 1
		subs[n] = cb
		return n

	func relisten(h: int) -> void:
		silent.erase(h)

	func unlisten(h: int) -> void:
		subs.erase(h)


var fb
var srv: FakeServer
var stores := {}
var fails := 0


func _initialize() -> void:
	_run()


func _check(okay: bool, msg: String) -> void:
	print("  ", "ok    " if okay else "FAIL  ", msg)
	fails += 0 if okay else 1


func _store(uid: String) -> Node:
	var s = load("res://scripts/store/rtdb_store.gd").new()
	s.my_uid = uid
	s.room_code = "ROOM22"
	s.state = srv.data.duplicate(true)
	s._synced = true
	root.add_child(s)
	s._start_listening()
	stores[uid] = s
	return s


func _lot() -> String:
	var a: Dictionary = srv.data.get("auction", {})
	return "%s/%s/%s" % [a.get("idx", ""), a.get("phase", ""), a.get("n", "")]


## Seconds until the server's auction moves, or -1.
func _moves(limit: float) -> float:
	var was := _lot()
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < limit * 1000.0:
		await create_timer(0.05).timeout
		if _lot() != was:
			return (Time.get_ticks_msec() - t0) / 1000.0
	return -1.0


func _run() -> void:
	await process_frame
	fb = root.get_node("Firebase")
	srv = FakeServer.new()
	root.add_child(srv)
	fb.backend = srv
	var now := srv.now()
	srv.data = {"meta": {"host": "a", "status": "lobby", "seed": 7, "online": true,
			"settings": {"timer": 3, "ai_fill": true, "mode": "mini", "mini_n": 50}},
		"players": {"a": {"name": "A", "team": "CHE", "joined": now, "seen": now},
			"b": {"name": "B", "team": "MUM", "joined": now + 5, "seen": now}}}
	var a := _store("a")
	var b := _store("b")
	await a.start_auction()
	_check(await _moves(12.0) > 0.0, "the auction runs")

	print("host's saves fail for 5 s")
	srv.fail_writes = {"a": true}
	srv.who = "a"
	await create_timer(5.0).timeout
	_check(a.stalled() == false or a.link_message() != "", "the host is told")
	srv.fail_writes = {}
	srv.who = ""
	var s1 := await _moves(12.0)
	_check(s1 > 0.0, "carries on %.1f s after the network is back" % s1)
	await create_timer(1.0).timeout
	_check(a.auction().get("pid") == srv.data["auction"]["pid"], "host and server agree on the lot")

	print("player's live updates stop without an error")
	srv.silent = {b._listen_handle: true}
	var t0 := Time.get_ticks_msec()
	while not srv.silent.is_empty() and Time.get_ticks_msec() - t0 < 25000:
		await create_timer(0.1).timeout
	_check(srv.silent.is_empty(), "reconnected by itself after %.0f s" % ((Time.get_ticks_msec() - t0) / 1000.0))
	await create_timer(0.3).timeout
	_check(b.auction().get("pid") == srv.data["auction"]["pid"], "and shows the current lot again")

	print("host's phone goes away")
	a.set_process(false)
	a.auctioneer.set_process(false)
	t0 = Time.get_ticks_msec()
	while srv.data["meta"]["host"] == "a" and Time.get_ticks_msec() - t0 < 25000:
		await create_timer(0.1).timeout
	_check(srv.data["meta"]["host"] == "b", "the other player takes over after %.0f s" % ((Time.get_ticks_msec() - t0) / 1000.0))
	_check(await _moves(12.0) > 0.0, "and the auction carries on")
	a.set_process(true)
	a.auctioneer.set_process(true)
	await create_timer(1.5).timeout
	_check(not a.is_host() and a.auction().get("pid") == srv.data["auction"]["pid"], "the old host rejoins as a player")

	print("trade window between two phones")
	srv.data["auction"]["phase"] = "done"
	await b.write(Auction.finish_updates(srv.data.duplicate(true), srv.now()))
	await create_timer(0.3).timeout
	_check(a.status() == "trade" and b.status() == "trade", "both are in the trade window")
	var pa: String = a.team("CHE")["squad"].keys()[0]
	var pb: String = b.team("MUM")["squad"].keys()[0]
	var id: String = await a.offer_trade({"to": "MUM", "give": [pa], "get": [pb], "cash": 0})
	await create_timer(0.8).timeout
	var got: Dictionary = Trade.all(b.state).get(id, {})
	_check(not got.is_empty(), "the offer arrives (%s %s)" % [got.get("status", ""), got.get("why", "")])
	if got.get("status", "") == "pending":
		await b.reply_trade(id, "accept")
		await create_timer(0.8).timeout
		_check(a.team("CHE")["squad"].has(pb) and b.team("MUM")["squad"].has(pa), "accepted and swapped on both phones")
	await a.set_trade_done(true)
	await b.set_trade_done(true)
	await create_timer(1.5).timeout
	_check(a.status() == "review" and b.status() == "review", "both move on to picking the XI")

	print("a new room uses the host's names on every phone")
	for s in [a, b]:
		s._left = true
		s.set_process(false)
		srv.unlisten(s._listen_handle)
	DB.end_room_names()
	srv.data = {}
	var plain: String = DB.player("p000")["name"]
	DB._players["p000"]["name"] = "Host Name"   # in memory only, nothing is saved
	fb.uid = "h"
	var h = load("res://scripts/store/rtdb_store.gd").new()
	root.add_child(h)
	var err: String = await h.create("Hosty")
	_check(err == "", "room created " + err)
	DB._players["p000"]["name"] = plain         # now we are the friend's phone
	fb.uid = "j"
	var j = load("res://scripts/store/rtdb_store.gd").new()
	root.add_child(j)
	err = await j.join(h.room_code, "Joiner")
	_check(err == "" and DB.player("p000")["name"] == "Host Name", "the friend sees the host's names %s" % err)

	print("deleting a room")
	var g = root.get_node("Game")
	fb.uid = "h"
	_check((await g.my_rooms()).map(func(r): return r["code"]) == [h.room_code], "it's in the host's list")
	srv.silent = {j._listen_handle: true}       # the friend's phone misses the news
	_check(await g.delete_room(h.room_code) == "" and (await g.my_rooms()).is_empty(), "deleted and off the list")
	await create_timer(0.2).timeout
	_check(h.closed, "a phone in the room is told")
	j._link_down("test")
	t0 = Time.get_ticks_msec()
	while not j.closed and Time.get_ticks_msec() - t0 < 12000:
		await create_timer(0.1).timeout
	_check(j.closed, "one that was asleep finds out after %.0f s" % ((Time.get_ticks_msec() - t0) / 1000.0))
	h.leave()
	j.leave()
	await create_timer(1.5).timeout
	_check(srv.data.get("players", {}).is_empty(), "nothing is left behind")
	for i in 5:
		srv.lists["h"]["AAAA2%d" % i] = i
	_check(await g.create_room() == g.ROOMS_FULL, "a sixth room is refused")
	DB.end_room_names()
	_check(DB.player("p000")["name"] != "Host Name", "and gets their own back after leaving")
	print("RESULT: ", "PASS" if fails == 0 else "FAIL (%d)" % fails)
	quit(0)
