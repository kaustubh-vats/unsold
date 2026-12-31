extends SceneTree
## Opens every screen and sheet of an online game, phone-sized, with very long
## player, team and manager names, and reports anything wider than the screen.
##   godot --headless --path . -s res://tests/overflow.gd
## Add `-- names=<roster.json>` to use the names in a file instead, and
## `short` for a 16:9 phone, `shots` (without --headless) to save pictures to user://smoke/.

const Net := preload("res://tests/net_drop.gd")
const LONG := ["Venkatasubramaniam Balakrishnan", "Maheshwaran Wickramasinghe-Moore", "Yashvardhan Raghunathan Jaiswant"]

var main: Control
var screen: SubViewport
var bad := {}
var cut := {}     # names that end in … (fine, but worth a look with real names)
var pages := 0
var shots := false


func _initialize() -> void:
	_run()


func _w(s := 0.35) -> void:
	await create_timer(s).timeout


func _names() -> void:
	DB.ensure_loaded()
	var file := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("names="):
			file = a.substr(6)
		shots = shots or a == "shots"
	# In memory only: the names saved on this computer are left alone.
	var d := {"players": {}, "teams": {}}
	if file != "":
		d = JSON.parse_string(FileAccess.get_file_as_string(file))
	else:
		var i := 0
		for id in DB.all_ids() + DB.legend_ids():
			d["players"][id] = LONG[i % LONG.size()]
			i += 1
		for id in DB.team_ids():
			d["teams"][id] = {"name": "Royal Challengers Thiruvananthap", "short": "WMWM"}
	DB._apply_roster(d)


func _in_scroll(c: Node, down := false) -> bool:
	var p := c.get_parent()
	while p != null and p is Control:
		if p is ScrollContainer and (p.vertical_scroll_mode if down else p.horizontal_scroll_mode) != ScrollContainer.SCROLL_MODE_DISABLED:
			return true
		p = p.get_parent()
	return false


## The narrowest-down child that forces this control to be so wide.
func _culprit(c: Control) -> String:
	while true:
		var wide: Control = null
		for k in c.get_children():
			if k is Control and k.visible and not k.top_level and (wide == null or k.get_combined_minimum_size().x > wide.get_combined_minimum_size().x):
				wide = k
		if wide == null:
			break
		c = wide
	return "%s '%s' needs %d" % [c.get_class(), str(c.get("text")).left(60).replace("\n", " "), c.get_combined_minimum_size().x]


func _scan(c: Control, page: String) -> void:
	if not c.is_visible_in_tree() or c.rotation != 0.0:   # the tilted SOLD stamp
		return
	if c is Label and c.text_overrun_behavior != TextServer.OVERRUN_NO_TRIMMING and c.autowrap_mode == TextServer.AUTOWRAP_OFF:
		var need: float = c.get_theme_font("font").get_string_size(c.text, HORIZONTAL_ALIGNMENT_LEFT, -1, c.get_theme_font_size("font_size")).x
		if need > c.size.x + 1.0:
			cut["%s: '%s' (%d of %d)" % [page, c.text, c.size.x, need]] = true
	var r := c.get_global_rect()
	var out := (r.end.x > main.size.x + 1.0 or r.position.x < -1.0) and not _in_scroll(c)
	if r.end.y > main.size.y + 1.0 and not _in_scroll(c, true):
		bad["%s: runs off the bottom" % page] = "%s: %s ends at %d of %d" % [page, c.get_class(), r.end.y, main.size.y]
		return
	var p := c.get_parent()
	# Things laid over a button or panel must stay inside it too.
	if not out and p is Control and not p is Container and p != main and not c.top_level and r.size.x > 1.0:
		var pr: Rect2 = p.get_global_rect()
		out = pr.size.x > 1.0 and (r.end.x > pr.end.x + 1.5 or r.position.x < pr.position.x - 1.5)
	if out:
		var key := "%s: %s" % [page, _culprit(c)]
		if not bad.has(key):
			bad[key] = "%s  [%d..%d]" % [key, r.position.x, r.end.x]
		return
	for k in c.get_children():
		if k is Control:
			_scan(k, page)


func _check(page: String) -> void:
	await _w()
	pages += 1
	for c in main.get_children():
		if c is Control and c != main.backdrop:
			_scan(c, page)
	if shots:
		await process_frame
		screen.get_texture().get_image().save_png("user://smoke/o_%s.png" % page.replace(" ", "_"))


func _tap(text: String) -> void:
	for b in main.screen.find_children("*", "Button", true, false):
		if b.text.begins_with(text):
			b.pressed.emit()
			return
	bad["no button " + text] = "no button " + text


func _close() -> void:
	for n in get_nodes_in_group("ui_overlay"):
		if n is Sheet:
			n.close()
	await _w(0.25)


func _run() -> void:
	_names()
	screen = SubViewport.new()
	# A 20:9 phone, or an old 16:9 one with `-- short`.
	screen.size = Vector2i(540, 960 if OS.get_cmdline_user_args().has("short") else 1188)
	screen.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(screen)
	main = load("res://scenes/main.tscn").instantiate()
	screen.add_child(main)
	var g = root.get_node("Game")
	var fb = root.get_node("Firebase")
	await _w()
	print("screen: ", main.size)
	DirAccess.make_dir_recursive_absolute(OS.get_user_data_dir() + "/smoke")
	main.show_screen("auth")
	await _check("auth")
	main.show_screen("home")
	var srv = Net.FakeServer.new()
	root.add_child(srv)
	fb.backend = srv
	fb.uid = "h"
	fb.display_name = "Wwwwwwwwww Mmmmmmmmmmmmmm Kumar"
	fb.email = "averyveryveryverylongaddress.for.testing@example-company.com"
	g.player_name = "WWWWWWWWMMMMMMMM"
	srv.lists = {"h": {"WWWMM2": 1700000000000, "MMMWW3": 1700000000000}}
	fb.auth_changed.emit()
	await _check("home")
	main.screen._open_rooms()
	await _check("my rooms")
	await _close()
	g.goto("roster")
	await _check("roster players")
	for t in ["Legends", "Teams"]:
		_tap(t)
		await _check("roster " + t.to_lower())
	main.screen._toggle_import()
	await _check("roster paste")
	g.goto("home")
	await _w()
	await g.create_room()
	var s = g.store
	s.auctioneer.set_process(false)
	await s.choose_team("CHE")
	var now: int = s.now_ms()
	await s.write({"players/j": {"name": "MMMMMMMMWWWWWWWW", "team": "MUM", "joined": now, "seen": now + 9000000}})
	await s.set_setting("mode", "mini")
	await s.set_setting("mini_n", 150)
	await s.set_setting("legends", true)
	await _check("lobby")
	main.screen.body.get_parent().scroll_vertical = 2000
	await _check("lobby settings")
	for k in 3:
		if not g.is_wished(DB.all_ids()[k]):
			g.wishlist[DB.all_ids()[k]] = true     # not saved
	Sheet.open(main.screen, "WISHLIST", Callable(load("res://scripts/ui/views.gd"), "wishlist_page"))
	await _check("wishlist")
	await _close()
	await s.start_auction()
	await _check("auction open")
	await s.place_bid("MUM", Auction.current_next(s.state))
	await _check("auction their bid")
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var n := 0
	for tid in ["CHE", "MUM"]:
		s.state["teams"][tid]["ai"] = true
	while s.status() == "auction":
		n += 1
		var a: Dictionary = s.state["auction"]
		if a["phase"] == "bidding":
			var c := AI.choose_bidder(s.state, rng)
			var b = Auction.apply_bid(a, c["team"], c["amount"], s.team(c["team"]), now, 10000) if not c.is_empty() else null
			if b == null:
				Auction.apply_updates(s.state, Auction.settle_updates(s.state, now))
			else:
				s.state["auction"] = b
		else:
			if n > 150 and pages < 1000 and a["phase"] == "sold":
				pages += 1000
				a["ends"] = s.now_ms() + 60000
				s.changed.emit()
				await _check("auction sold")
				for kind in ["team:CHE", "teams", "wish", "set", "log"]:
					main.screen._open_sheet(kind)
					await _check("auction sheet " + kind.replace(":", " "))
					await _close()
				main.screen._show_banner("MARQUEE", 12)
				await _check("auction set banner")
			Auction.apply_updates(s.state, Auction.advance_updates(s.state, now))
	pages -= 1000
	for tid in ["CHE", "MUM"]:
		s.state["teams"][tid]["ai"] = false
	for i in 400:
		Auction.apply_updates(s.state, Trade.ai_idea(s.state, rng, now + i))
	var mine: Array = s.team("CHE")["squad"].keys()
	var his: Array = s.team("MUM")["squad"].keys()
	for t in [["t1", "MUM", "CHE", his, mine, "pending"], ["t2", "CHE", "MUM", mine, his, "rejected"], ["t3", "CHE", "MUM", mine, his, "accepted"]]:
		s.state["trades"] = Trade.all(s.state)
		s.state["trades"][t[0]] = {"from": t[1], "to": t[2], "give": t[3].slice(0, 3), "get": t[4].slice(0, 3), "cash": 1025,
			"status": t[5], "why": "{p:%s} is no longer available" % mine[0] if t[5] == "rejected" else "", "at": now}
	s.changed.emit()
	await _check("trade offers")
	for t in ["Sent", "All deals"]:
		_tap(t)
		await _check("trade " + t.to_lower())
	main.screen._open_squads()
	await _check("trade squads")
	main.screen.sheet.push(DB.team("MUM")["name"].to_upper(), func(b, _s): load("res://scripts/ui/views.gd").team_page(b, "MUM"))
	await _check("trade squad page")
	await _close()
	main.screen._pick_team()
	await _check("trade pick team")
	var scr = main.screen
	scr.b_to = "MUM"
	scr.b_get = his.slice(0, 3)
	scr.b_give = mine.slice(0, 3)
	scr.b_cash = 1525
	scr.sheet.push("OFFER TO " + DB.team_short("MUM"), scr._builder)
	await _check("trade builder")
	await _close()
	await s.write(Trade.end_updates(s.state))
	await _check("review")
	main.screen._open_squads()
	await _check("review squads")
	var sh: Sheet = main.screen.get_children().filter(func(c): return c is Sheet)[0]
	sh.push(DB.team("MUM")["name"].to_upper(), func(b, _s): main.screen._team_page(b, "MUM"))
	await _check("review team")
	await _close()
	await s.set_ready(true)
	await _check("review ready")
	await s.write({"meta/status": "results"})
	await _w(0.8)
	var tabs: TabContainer = main.screen.get_children().filter(func(c): return c is TabContainer)[0]
	for i in tabs.get_tab_count():
		tabs.current_tab = i
		await _check("results " + tabs.get_tab_title(i).to_lower())
	var res: Dictionary = g.results()
	main.screen._open_match(res["season"]["playoffs"][-1])
	await _check("results scorecard")
	await _close()
	main.screen._open_team("CHE")
	await _check("results team")
	for k in cut:
		print("  short  ", k)
	for k in bad:
		print("  WIDE  ", bad[k])
	print("RESULT: %s  (%d pages checked, %d problems)" % ["PASS" if bad.is_empty() else "FAIL", pages, bad.size()])
	quit(0)
