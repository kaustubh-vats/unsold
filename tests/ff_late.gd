extends SceneTree
## A fast-forward that lands after the clock has run out (slow network, late
## vote) must still close the lot. Bids are refused by then, so retrying the AI's
## bid would leave the room stuck for good.
##   godot --headless --path . -s res://tests/ff_late.gd


func _initialize() -> void:
	_run()


func _run() -> void:
	var game = root.get_node("Game")
	await process_frame
	game.player_name = "Tester"
	game.start_single()
	var s = game.store
	await s.choose_team("CHE")
	await s.start_auction()
	var stuck := 0
	for i in 5:
		var pid: String = s.auction()["pid"]
		s.state["auction"]["ends"] = s.now_ms() - 2000
		s.state["auction"]["intro"] = 1
		s.fast_forward()
		var t0 := Time.get_ticks_msec()
		while s.auction()["pid"] == pid and s.auction()["phase"] == "bidding" and Time.get_ticks_msec() - t0 < 3000:
			await process_frame
		if s.auction()["pid"] == pid and s.auction()["phase"] == "bidding":
			stuck += 1
			print("  stuck on ", pid)
		await s.write(Auction.open_lot(s.state, s.auction()["lots"], i + 1, 1, s.now_ms()))
	print("RESULT: ", "PASS" if stuck == 0 else "FAIL (%d of 5 lots stuck)" % stuck)
	quit(0)
