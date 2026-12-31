extends SceneTree
## Visual smoke test: drives a single-player game through every screen and
## saves screenshots to user://smoke/. Run WITHOUT --headless:
##   godot --path . -s res://tests/ui_smoke.gd

var main: Control
var out_dir := ""


func _initialize() -> void:
	out_dir = OS.get_user_data_dir() + "/smoke"
	DirAccess.make_dir_recursive_absolute(out_dir)
	UI.set_light(false, false)
	main = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	_run()


func _wait(sec: float) -> void:
	await create_timer(sec).timeout


func _shot(name: String) -> void:
	await process_frame
	await process_frame
	var img := root.get_texture().get_image()
	img.save_png(out_dir + "/" + name + ".png")
	print("shot ", out_dir + "/" + name + ".png")


func _run() -> void:
	var game = root.get_node("Game")
	await _wait(0.6)
	await _shot("1_home")
	game.goto("roster")
	await _wait(0.6)
	await _shot("1b_roster")
	game.goto("home")
	await _wait(0.3)
	game.player_name = "Tester"
	game.start_single()
	await _wait(0.5)
	var s = game.store
	await s.choose_team("CHE")
	await _wait(0.5)
	game.clear_wishlist()
	var top_ids: Array = DB.all_ids()
	top_ids.sort_custom(func(x, y): return DB.player(x)["ovr"] > DB.player(y)["ovr"])
	for k in [0, 3, 8, 15, 30, 60]:
		game.toggle_wish(top_ids[k])
	main.screen._render()
	await _wait(0.3)
	await _shot("2_lobby")
	var wsh := Sheet.open(main.screen, "WISHLIST", Callable(load("res://scripts/ui/views.gd"), "wishlist_page"))
	await _wait(0.5)
	await _shot("2b_wishlist")
	wsh.close()
	await _wait(0.3)
	await s.start_auction()
	await _wait(3.5)
	await _shot("3_auction_open")
	game.toggle_wish(s.auction()["pid"])
	# Bid on the current lot as the human.
	await s.bid("CHE")
	await _wait(1.2)
	await _shot("4_auction_bid")
	# Let the live auction settle the lot to capture the SOLD stamp.
	for i in 120:
		if s.auction().get("phase", "") != "bidding":
			break
		await _wait(0.25)
	await _wait(0.5)
	await _shot("4b_sold")
	# Fast-forward a chunk of lots through the engine directly.
	s.auctioneer.set_process(false)
	var rng := RandomNumberGenerator.new()
	var now: int = s.now_ms()
	for i in 600:
		var a: Dictionary = s.state["auction"]
		if s.state["meta"]["status"] != "auction":
			break
		if a["phase"] == "bidding":
			# Human buys some cheap players so the squad screen has content.
			if rng.randf() < 0.25 and a.get("bidder", "") != "CHE" and Rules.can_bid(s.team("CHE"), DB.player(a["pid"]), Auction.current_next(s.state)):
				var n = Auction.apply_bid(a, "CHE", Auction.current_next(s.state), s.team("CHE"), now, 10000)
				if n != null:
					s.state["auction"] = n
					continue
			var c := AI.choose_bidder(s.state, rng)
			if c.is_empty():
				Auction.apply_updates(s.state, Auction.settle_updates(s.state, now))
			else:
				s.state["auction"] = Auction.apply_bid(a, c["team"], c["amount"], s.state["teams"][c["team"]], now, 10000)
		else:
			Auction.apply_updates(s.state, Auction.advance_updates(s.state, now))
		if i == 120:
			s.state["auction"]["ends"] = s.now_ms() + 8000
			s.changed.emit()
			await _wait(0.5)
			await _shot("5_auction_mid")
			var scr = main.screen
			scr._open_sheet("team:CHE")
			await _wait(0.6)
			await _shot("5b_sheet_my_squad")
			scr._open_sheet("teams")
			await _wait(0.4)
			await _shot("5c_sheet_teams")
			scr._open_sheet("set")
			await _wait(0.4)
			await _shot("5c2_sheet_set")
			scr._open_sheet("wish")
			await _wait(0.4)
			await _shot("5c3_sheet_wish")
			scr.sheet.close()
			UI.set_light(true, false)
			game.theme_changed.emit()
			await _wait(0.6)
			await _shot("5d_auction_light")
			main.screen._open_sheet("team:CHE")
			await _wait(0.6)
			await _shot("5e_sheet_light")
			main.screen.sheet.close()
	# Finish whatever is left.
	while s.state["meta"]["status"] == "auction":
		var a2: Dictionary = s.state["auction"]
		if a2["phase"] == "bidding":
			var c2 := AI.choose_bidder(s.state, rng)
			if c2.is_empty():
				Auction.apply_updates(s.state, Auction.settle_updates(s.state, now))
			else:
				s.state["auction"] = Auction.apply_bid(a2, c2["team"], c2["amount"], s.state["teams"][c2["team"]], now, 10000)
		else:
			Auction.apply_updates(s.state, Auction.advance_updates(s.state, now))
	s.changed.emit()
	s.auctioneer.set_process(true)
	await _wait(0.8)
	await _shot("5f_trade_light")
	await s.set_trade_done(true)
	await _wait(0.8)
	await _shot("6_review_light")
	UI.set_light(false, false)
	game.theme_changed.emit()
	await _wait(0.5)
	main.screen._open_squads()
	await _wait(0.6)
	await _shot("6b_review_all_squads")
	var sq_sheet: Sheet = main.screen.get_children().filter(func(c): return c is Sheet)[0]
	sq_sheet.push("MUMBAI", func(b, _s): main.screen._team_page(b, "MUM"))
	await _wait(0.4)
	await _shot("6c_review_team_xi")
	sq_sheet.close()
	await _wait(0.3)
	await s.set_xi("CHE", XI.best_xi(s.team("CHE")["squad"].keys()))
	await s.set_ready(true)
	await _wait(1.5)
	await _shot("7_results")
	var tabs: TabContainer = main.screen.get_children().filter(func(c): return c is TabContainer)[0]
	tabs.current_tab = 1
	await _wait(0.4)
	await _shot("8_results_matches")
	var res: Dictionary = game.results()
	main.screen._open_match(res["season"]["playoffs"][-1])
	await _wait(0.6)
	await _shot("8b_scorecard_top")
	var sc_sheet: Sheet = main.screen.get_children().filter(func(c): return c is Sheet)[0]
	sc_sheet.scroll.scroll_vertical = 700
	await _wait(0.3)
	await _shot("8c_scorecard_mid")
	sc_sheet.scroll.scroll_vertical = 1500
	await _wait(0.3)
	await _shot("8d_scorecard_bowling")
	sc_sheet.close()
	tabs.current_tab = 2
	await _wait(0.4)
	await _shot("9_results_stats")
	main.screen._open_team("CHE")
	await _wait(0.5)
	await _shot("9b_results_team")
	UI.set_light(true, false)
	game.theme_changed.emit()
	await _wait(0.5)
	main.screen._open_match(res["season"]["matches"][0])
	await _wait(0.6)
	await _shot("9c_scorecard_light")
	print("SMOKE DONE")
	quit(0)
