extends SceneTree
## Two people in an online mini auction. Once both are out of a lot (PASS or
## the skip button, in any mix) it must jump straight to the final bid.
##   godot --headless --path . -s res://tests/pass_all.gd

const Net := preload("res://tests/net_drop.gd")


func _initialize() -> void:
	_run()


func _run() -> void:
	await process_frame
	var fb = root.get_node("Firebase")
	var srv = Net.FakeServer.new()
	root.add_child(srv)
	fb.backend = srv
	var now: int = srv.now()
	srv.data = {"meta": {"host": "a", "status": "lobby", "seed": 7, "online": true,
			"settings": {"timer": 10, "ai_fill": true, "mode": "mini", "mini_n": 50}},
		"players": {"a": {"name": "A", "team": "CHE", "joined": now, "seen": now},
			"b": {"name": "B", "team": "MUM", "joined": now + 5, "seen": now}}}
	var stores := []
	for uid in ["a", "b"]:
		var s = load("res://scripts/store/rtdb_store.gd").new()
		s.my_uid = uid
		s.room_code = "ROOM22"
		s.state = srv.data.duplicate(true)
		s._synced = true
		root.add_child(s)
		s._start_listening()
		stores.append(s)
	var a = stores[0]
	var b = stores[1]
	await a.start_auction()
	var slow := 0
	for how in ["both pass", "pass + skip", "both pass late"]:
		while srv.data["auction"].get("phase", "") != "bidding":
			await create_timer(0.05).timeout
		var pid: String = srv.data["auction"]["pid"]
		await create_timer(4.0 if how.ends_with("late") else 0.3).timeout
		await a.pass_lot("CHE")
		if how == "pass + skip":
			await b.fast_forward()
		else:
			await b.pass_lot("MUM")
		var t0 := Time.get_ticks_msec()
		while srv.data["auction"]["pid"] == pid and srv.data["auction"]["phase"] == "bidding" and Time.get_ticks_msec() - t0 < 25000:
			await create_timer(0.02).timeout
		var s := (Time.get_ticks_msec() - t0) / 1000.0
		var au: Dictionary = srv.data["auction"]
		print("  %s: %s at %s after %.1f s, %d bids" % [how, au["phase"], DB.fmt_price(int(au.get("bid", 0))), s, int(au.get("n", 0))])
		slow += int(s > 2.0)
	print("RESULT: ", "PASS" if slow == 0 else "FAIL (%d of 3 lots slow)" % slow)
	quit(0)
