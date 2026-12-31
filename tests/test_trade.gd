extends RefCounted
## Legends, the 4-overseas XI rule after an auction, and the trade window.

var runner


func ok(cond: bool, msg: String) -> void:
	runner.check(cond, msg)


## Plays a whole auction with bots in every seat. Returns the room state.
func _auction(seed: int, settings := {}) -> Dictionary:
	var st := {"timer": 10, "ai_fill": true, "difficulty": "medium"}
	st.merge(settings, true)
	var state := {"meta": {"seed": seed, "status": "lobby", "host": "x", "settings": st},
		"players": {"x": {"team": "CHE", "name": "T"}}}
	var now := 0
	Auction.apply_updates(state, Auction.start_updates(state, now))
	state["teams"]["CHE"]["ai"] = true
	var rng := RandomNumberGenerator.new()
	rng.seed = seed
	for guard in 20000:
		if state["meta"]["status"] != "auction":
			break
		var a: Dictionary = state["auction"]
		if a["phase"] == "bidding":
			var c := AI.choose_bidder(state, rng)
			if c.is_empty():
				Auction.apply_updates(state, Auction.settle_updates(state, now))
			else:
				now += 400
				state["auction"] = Auction.apply_bid(a, c["team"], c["amount"], state["teams"][c["team"]], now, 10000)
		else:
			now = int(a["ends"])
			Auction.apply_updates(state, Auction.advance_updates(state, now))
	state["teams"]["CHE"]["ai"] = false
	return state


func _os(ids: Array) -> int:
	return ids.filter(func(id): return DB.player(id)["overseas"]).size()


func test_legends_mini_and_xi_rule() -> void:
	for seed in range(11, 23):
		var state := _auction(seed, {"mode": "mini", "mini_n": 60, "legends": true})
		var pool: Array = Auction.pool_ids(state)
		ok(pool.size() == 60, "mini pool with legends has 60, got %d" % pool.size())
		ok(pool.filter(func(id): return DB.player(id)["legend"]).size() == 9, "9 legends in a 60-player draw")
		ok(state["meta"]["status"] == "trade", "auction ends in the trade window")
		for tid in state["teams"]:
			var xi: Array = state["teams"][tid]["xi"]
			ok(_os(xi) <= 4, "%s fields %d overseas" % [tid, _os(xi)])
			ok(xi.size() == 11, "%s fields %d players" % [tid, xi.size()])


func test_trade_window_switched_off() -> void:
	var st := _auction(31, {"mode": "mini", "mini_n": 50, "trade": false})
	ok(st["meta"]["status"] == "review", "straight to picking the XI")
	ok(st["teams"].values().all(func(t): return XI.problems(t["xi"], t["squad"].keys()).is_empty()), "with a legal XI for everyone")


func test_legends_full_lots() -> void:
	var st := {"meta": {"seed": 5, "settings": {"legends": true}}, "players": {"x": {"team": "CHE"}}}
	Auction.apply_updates(st, Auction.start_updates(st, 0))
	var lots: Array = st["auction"]["lots"]
	ok(lots.size() == DB.all_ids().size() + DB.legend_ids().size(), "everyone is in the auction")
	ok(Auction.set_at(lots, 11, 1) == "MARQUEE" and Auction.set_at(lots, 12, 1) == "LEGEND", "legends follow the marquee set")
	ok(not lots.slice(0, 12).any(func(id): return DB.player(id)["legend"]), "no legends in the marquee set")
	st["meta"]["settings"]["legends"] = false
	Auction.apply_updates(st, Auction.start_updates(st, 0))
	ok(st["auction"]["lots"].size() == DB.all_ids().size(), "no legends when switched off")


func _room() -> Dictionary:
	var ids := DB.all_ids()
	var dom := ids.filter(func(id): return not DB.player(id)["overseas"])
	var lim := {"purse": 5000, "min": 11, "max": 14, "os": 5}
	var teams := {}
	var k := 0
	for tid in ["CHE", "MUM", "BLR"]:
		var sq := {}
		for i in 12:
			sq[dom[k]] = 100
			k += 1
		teams[tid] = {"purse": 1000, "ai": tid == "BLR", "squad": sq, "lim": lim}
	return {"meta": {"seed": 3, "status": "trade", "settings": {}}, "teams": teams,
		"players": {"a": {"team": "CHE"}, "b": {"team": "MUM"}}}


func _offer(st: Dictionary, uid: String, id: String, to: String, give: Array, get: Array, cash: int) -> Dictionary:
	st["players"][uid]["offer"] = {"id": id, "to": to, "give": give, "get": get, "cash": cash}
	Auction.apply_updates(st, Trade.step(st, 1000))
	return st["trades"][id]


func test_trade_accept_reject() -> void:
	var st := _room()
	var mine: String = st["teams"]["CHE"]["squad"].keys()[0]
	var his: String = st["teams"]["MUM"]["squad"].keys()[0]
	ok(_offer(st, "a", "t1", "MUM", [mine], [his], 250)["status"] == "pending", "fair offer waits for an answer")
	ok(Trade.step(st, 99999).is_empty(), "a human's answer is awaited")
	st["players"]["a"]["reply"] = {"t1": "accept"}
	ok(Trade.step(st, 2000).is_empty(), "you can't accept your own offer")
	st["players"]["b"]["reply"] = {"t1": "accept"}
	Auction.apply_updates(st, Trade.step(st, 2000))
	ok(st["trades"]["t1"]["status"] == "accepted", "accepted")
	ok(st["teams"]["CHE"]["squad"].has(his) and st["teams"]["MUM"]["squad"].has(mine), "players swapped")
	ok(not st["teams"]["CHE"]["squad"].has(mine) and not st["teams"]["MUM"]["squad"].has(his), "no duplicates")
	ok(st["teams"]["CHE"]["purse"] == 750 and st["teams"]["MUM"]["purse"] == 1250, "money moved")
	ok(Trade.step(st, 3000).is_empty(), "nothing happens twice")
	_offer(st, "a", "t2", "MUM", [his], [mine], 0)
	st["players"]["b"]["reply"]["t2"] = "reject"
	Auction.apply_updates(st, Trade.step(st, 4000))
	ok(st["trades"]["t2"]["status"] == "rejected" and st["teams"]["CHE"]["squad"].has(his), "rejected, nothing moved")


func test_trade_auto_reject() -> void:
	var st := _room()
	var mine: Array = st["teams"]["CHE"]["squad"].keys()
	var his: Array = st["teams"]["MUM"]["squad"].keys()
	var t := _offer(st, "a", "x1", "MUM", [], [his[0]], 1025)
	ok(t["status"] == "rejected" and t["why"].contains("afford"), "buyer short of money: auto-rejected (%s)" % t["why"])
	t = _offer(st, "a", "x2", "MUM", [mine[0]], [], -1025)
	ok(t["status"] == "rejected" and t["why"].contains("afford"), "other side short of money: auto-rejected (%s)" % t["why"])
	t = _offer(st, "a", "x3", "MUM", [mine[0]], [his[0], his[1], his[2]], 0)
	ok(t["status"] == "rejected", "squad limits hold (%s)" % t["why"])
	# The money can run out between the offer and the answer.
	ok(_offer(st, "a", "x4", "MUM", [], [his[0]], 900)["status"] == "pending", "affordable for now")
	st["teams"]["CHE"]["purse"] = 100
	st["players"]["b"]["reply"] = {"x4": "accept"}
	Auction.apply_updates(st, Trade.step(st, 2000))
	ok(st["trades"]["x4"]["status"] == "rejected" and st["teams"]["MUM"]["squad"].has(his[0]), "purse is checked again on accept")
	# Same player promised twice: the second trade falls through.
	st["teams"]["CHE"]["purse"] = 1000
	_offer(st, "a", "y1", "MUM", [mine[0]], [his[0]], 0)
	_offer(st, "a", "y2", "BLR", [mine[0]], [st["teams"]["BLR"]["squad"].keys()[0]], 0)
	st["players"]["b"]["reply"]["y1"] = "accept"
	Auction.apply_updates(st, Trade.step(st, 1000))
	Auction.apply_updates(st, Trade.step(st, 1000))
	ok(st["trades"]["y1"]["status"] == "accepted" and st["trades"]["y2"]["status"] == "rejected", "a player can't be traded twice")


## Reasons are saved in the online room: names from a player file must not be.
func test_reasons_hold_no_names() -> void:
	var had := FileAccess.file_exists(DB.ROSTER_FILE)
	var bak := FileAccess.get_file_as_string(DB.ROSTER_FILE) if had else ""
	var st := _room()
	var mine: String = st["teams"]["CHE"]["squad"].keys()[0]
	var his: String = st["teams"]["MUM"]["squad"].keys()[0]
	DB.import_roster(JSON.stringify({"format": DB.ROSTER_FORMAT, "players": {his: "Secret Name"},
		"teams": {"CHE": {"name": "Secret Team", "short": "SEC"}}}))
	var t := _offer(st, "a", "n1", "MUM", [], [his], 1025)
	ok(not t["why"].contains("SEC") and Trade.say(t["why"]).begins_with("SEC can't afford"), "team: saved '%s', shown '%s'" % [t["why"], Trade.say(t["why"])])
	st["teams"]["MUM"]["squad"].erase(his)
	t = _offer(st, "a", "n2", "MUM", [mine], [his], 0)
	ok(not t["why"].contains("Secret") and Trade.say(t["why"]) == "Secret Name is no longer available", "player: saved '%s', shown '%s'" % [t["why"], Trade.say(t["why"])])
	ok(not JSON.stringify(st).contains("Secret"), "no names anywhere in the room")
	DB.reset_roster()
	if had:
		DB.import_roster(bak)
	else:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(DB.ROSTER_FILE))


func test_trade_bots() -> void:
	var st := _auction(21)
	var my: Dictionary = st["teams"]["CHE"]["squad"]
	var theirs: Array = st["teams"]["MUM"]["squad"].keys()
	theirs.sort_custom(func(x, y): return DB.player(x)["ovr"] > DB.player(y)["ovr"])
	var mine: Array = my.keys()
	mine.sort_custom(func(x, y): return DB.player(x)["ovr"] > DB.player(y)["ovr"])
	var steal := {"from": "CHE", "to": "MUM", "give": [mine[-1]], "get": [theirs[0]], "cash": 0}
	var gift := {"from": "CHE", "to": "MUM", "give": [mine[0]], "get": [theirs[-1]], "cash": 0}
	ok(not Trade.judge(st, steal, "MUM")["ok"], "bot won't swap its star for a fringe player")
	print("    bot says: ", Trade.judge(st, steal, "MUM")["why"])
	ok(Trade.judge(st, gift, "MUM")["ok"], "bot takes a great offer")
	# Let the window run: bots call each other and the manager, and squads stay legal.
	var rng := RandomNumberGenerator.new()
	rng.seed = 4
	var now := 1000
	for i in 400:
		now += 1000
		Auction.apply_updates(st, Trade.step(st, now))
		if i % 5 == 0:
			Auction.apply_updates(st, Trade.ai_idea(st, rng, now))
		if i % 30 == 29:
			for id in Trade.pending(st):
				if st["trades"][id]["to"] == "CHE":
					st["players"]["x"]["reply"] = {id: "accept" if i % 60 == 29 else "reject"}
	var by := {}
	for id in Trade.all(st):
		var t: Dictionary = st["trades"][id]
		var k: String = ("to you " if t["to"] == "CHE" else "bots ") + t["status"]
		by[k] = by.get(k, 0) + 1
	print("    window: ", by)
	ok(by.get("bots accepted", 0) > 0, "bots trade with each other")
	ok(Trade.all(st).values().any(func(t): return t["to"] == "CHE"), "bots make offers to the manager")
	var seen := {}
	for tid in st["teams"]:
		var tm: Dictionary = st["teams"][tid]
		ok(int(tm["purse"]) >= 0 and Rules.squad_count(tm) >= 18 and Rules.squad_count(tm) <= 25 and Rules.overseas_count(tm) <= 8, "%s still legal" % tid)
		for pid in tm["squad"]:
			ok(not seen.has(pid), "%s belongs to one team" % pid)
			seen[pid] = true
	ok(not Trade.finished(st, now), "open until the manager is done")
	st["players"]["x"]["traded"] = true
	ok(Trade.finished(st, now), "closes when he is")
	Auction.apply_updates(st, Trade.end_updates(st))
	ok(st["meta"]["status"] == "review" and Trade.pending(st).is_empty(), "on to picking the XI")
	for tid in st["teams"]:
		var xi: Array = st["teams"][tid]["xi"]
		ok(XI.problems(xi, st["teams"][tid]["squad"].keys()).is_empty() and _os(xi) <= 4, "%s XI fits the new squad" % tid)
