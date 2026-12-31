class_name Trade
extends RefCounted
## The trade window between the auction and picking the XI. Pure logic over the
## shared room state, like Auction: functions return update dictionaries.
##
##   trades: {id: {from, to, give:[pid], get:[pid], cash, status, why, at}}
## `give` goes from → to and `get` comes back. `cash` (lakh) is paid by `from`;
## negative means `to` pays. status: pending|accepted|rejected|cancelled.
##
## Players only write under their own node: players/{uid}/offer (a new trade)
## and players/{uid}/reply/{trade id} ("accept", "reject" or "cancel"). The host
## checks everything and is the only one who moves players and money, so two
## answers at the same moment can't sell a player twice.

const WINDOW_MS := 300000      # online window length; solo has no limit
const MAX_PENDING := 3         # open offers a manager may have out at once
const MAX_SIDE := 3            # players per side of one trade
const MAX_AI_TRADES := 6       # bot-to-bot deals per window
const MAX_AI_OFFERS := 6       # offers the bots send one manager per window
## How much better than even a deal must be before a bot says yes.
const MARGIN := {"easy": 1.0, "medium": 1.07, "hard": 1.15}


static func all(state: Dictionary) -> Dictionary:
	var t = state.get("trades", null)
	return t if typeof(t) == TYPE_DICTIONARY else {}


## Pending trades first come, first served.
static func pending(state: Dictionary) -> Array:
	var trades := all(state)
	var ids: Array = trades.keys().filter(func(id): return trades[id].get("status", "") == "pending")
	ids.sort_custom(func(a, b): return int(trades[a].get("at", 0)) < int(trades[b].get("at", 0)))
	return ids


## What a team holds once the trade goes through: {squad, purse}.
static func _after(state: Dictionary, t: Dictionary, tid: String) -> Dictionary:
	var team: Dictionary = state["teams"][tid]
	var sq: Dictionary = team.get("squad", {}).duplicate()
	var is_from: bool = tid == t["from"]
	for pid in t.get("give" if is_from else "get", []):
		sq.erase(pid)
	for pid in t.get("get" if is_from else "give", []):
		sq[pid] = 0
	var cash := int(t.get("cash", 0))
	var out := team.duplicate()
	out["squad"] = sq
	out["purse"] = int(team.get("purse", 0)) + (-cash if is_from else cash)
	return out


## Fills in this device's own names. Reasons are saved in the room, so they hold
## only IDs, like "{t:CHE}" or "{p:p000}": names from a player file stay local.
static func say(why: String) -> String:
	for tid in DB.teams().map(func(t): return t["id"]):
		why = why.replace("{t:%s}" % tid, DB.team_short(tid))
	var i := why.find("{p:")
	while i >= 0:
		var end := why.find("}", i)
		if end < 0:
			break
		var pid := why.substr(i + 3, end - i - 3)
		why = why.substr(0, i) + str(DB.player(pid).get("name", "That player")) + why.substr(end + 1)
		i = why.find("{p:", i)
	return why


## Returns "" if the trade can go through right now, otherwise why not (see say).
static func error(state: Dictionary, t: Dictionary) -> String:
	var teams: Dictionary = state.get("teams", {})
	var from: String = t.get("from", "")
	var to: String = t.get("to", "")
	if from == to or not teams.has(from) or not teams.has(to):
		return "Pick another team"
	var give: Array = t.get("give", [])
	var get: Array = t.get("get", [])
	if give.is_empty() and get.is_empty():
		return "Pick at least one player"
	if give.size() > MAX_SIDE or get.size() > MAX_SIDE:
		return "Up to %d players each way" % MAX_SIDE
	for side in [[from, give], [to, get]]:
		var seen := {}
		for pid in side[1]:
			if seen.has(pid) or not teams[side[0]].get("squad", {}).has(pid):
				return "{p:%s} is no longer available" % pid
			seen[pid] = true
	for tid in [from, to]:
		var before: Dictionary = teams[tid]
		var after := _after(state, t, tid)
		var short := "{t:%s}" % tid
		if int(after["purse"]) < 0:
			return "%s can't afford it (purse %s)" % [short, DB.fmt_price(int(before.get("purse", 0)))]
		var n0 := Rules.squad_count(before)
		var n1 := Rules.squad_count(after)
		if n1 > n0 and n1 > Rules.max_squad(before):
			return "%s's squad is full" % short
		if n1 < n0 and n1 < Rules.min_squad(before):
			return "%s would drop below %d players" % [short, Rules.min_squad(before)]
		var os1 := Rules.overseas_count(after)
		if os1 > Rules.overseas_count(before) and os1 > Rules.max_overseas(before):
			return "%s would have too many overseas players" % short
	return ""


## Moves the players and the money. Players keep their auction price.
static func apply_updates(state: Dictionary, t: Dictionary) -> Dictionary:
	var up := {}
	for side in [[t["from"], t["to"], t.get("give", [])], [t["to"], t["from"], t.get("get", [])]]:
		for pid in side[2]:
			up["teams/%s/squad/%s" % [side[0], pid]] = null
			up["teams/%s/squad/%s" % [side[1], pid]] = int(state["teams"][side[0]]["squad"][pid])
	var cash := int(t.get("cash", 0))
	if cash != 0:
		up["teams/%s/purse" % t["from"]] = int(state["teams"][t["from"]].get("purse", 0)) - cash
		up["teams/%s/purse" % t["to"]] = int(state["teams"][t["to"]].get("purse", 0)) + cash
	return up


static func _close(id: String, status: String, why := "") -> Dictionary:
	return {"trades/%s/status" % id: status, "trades/%s/why" % id: why}


## One step of the window, run by the host: takes in a new offer, or settles one
## pending trade. Returns {} when there is nothing to do.
static func step(state: Dictionary, now: int) -> Dictionary:
	var players: Dictionary = state.get("players", {})
	var trades := all(state)
	for uid in players:
		var o = players[uid].get("offer", null)
		if typeof(o) != TYPE_DICTIONARY or str(o.get("id", "")) == "" or trades.has(str(o["id"])):
			continue
		var mine: String = players[uid].get("team", "")
		var t := {"from": mine, "to": str(o.get("to", "")), "give": o.get("give", []), "get": o.get("get", []),
			"cash": int(o.get("cash", 0)), "status": "pending", "why": "", "at": now}
		var err := error(state, t)
		if err == "" and pending(state).filter(func(id): return trades[id]["from"] == mine).size() >= MAX_PENDING:
			err = "Too many open offers"
		if err != "":
			t["status"] = "rejected"
			t["why"] = err
		return {"trades/" + str(o["id"]): t}
	for id in pending(state):
		var t: Dictionary = trades[id]
		# The purse or a player may be gone since the offer was made.
		var err := error(state, t)
		if err != "":
			return _close(id, "rejected", err)
		var answer := ""
		var why := ""
		for uid in players:
			var r := str(players[uid].get("reply", {}).get(id, ""))
			var team: String = players[uid].get("team", "")
			if team == t["from"] and r == "cancel":
				return _close(id, "cancelled")
			if team == t["to"] and r in ["accept", "reject"]:
				answer = r
		if answer == "" and state["teams"][t["to"]].get("ai", false):
			if now < int(t.get("at", 0)) + 1500 + absi(hash(id)) % 2500:
				continue   # thinking it over
			var j := judge(state, t, t["to"])
			answer = "accept" if j["ok"] else "reject"
			why = j["why"]
		if answer == "accept":
			var up := apply_updates(state, t)
			up.merge(_close(id, "accepted"))
			return up
		if answer == "reject":
			return _close(id, "rejected", why)
	return {}


# ------------------------------------------------------------------ bots

## What a player is worth to this team in lakh: his market value, a bit more
## if he fills a gap in the squad and less if they're stacked in that role.
static func worth(state: Dictionary, tid: String, pid: String, counts: Dictionary, tg: Dictionary) -> float:
	var p := DB.player(pid)
	var role: String = p["role"]
	var have: int = counts[role]
	var v := minf(AI.market_value(p), 2500.0)
	if have < int(tg[role]):
		v *= 1.15
	elif have > int(tg[role]):
		v *= 0.8
	var rng := RandomNumberGenerator.new()
	rng.seed = hash("%s|trade|%s|%s" % [str(int(state.get("meta", {}).get("seed", 1))), tid, pid])
	return v * rng.randf_range(0.94, 1.06)


## Would this bot take the deal? {ok, why}. Same answer every time for the same
## offer, so asking again doesn't help; offering more does.
static func judge(state: Dictionary, t: Dictionary, tid: String) -> Dictionary:
	var is_from: bool = tid == t["from"]
	var outs: Array = t.get("give" if is_from else "get", [])
	var ins: Array = t.get("get" if is_from else "give", [])
	var cash := int(t.get("cash", 0)) * (-1 if is_from else 1)
	var team: Dictionary = state["teams"][tid]
	var after := _after(state, t, tid)
	var before_ids: Array = team.get("squad", {}).keys()
	var after_ids: Array = after["squad"].keys()
	if XI.xi_size(after_ids) < XI.xi_size(before_ids):
		return {"ok": false, "why": "It would leave them without a full XI"}
	var wk := func(id): return DB.player(id)["role"] == "WK"
	if before_ids.any(wk) and not after_ids.any(wk):
		return {"ok": false, "why": "They need to keep a wicket-keeper"}
	# Count the squad without any of the traded players, so both sides of the
	# deal are measured against the same gaps.
	var rest := team.duplicate()
	var keep: Dictionary = team.get("squad", {}).duplicate()
	for pid in outs:
		keep.erase(pid)
	rest["squad"] = keep
	var counts := AI.role_counts(rest)
	var tg := AI.targets(team)
	var gain := 0.0
	var loss := 0.0
	for pid in ins:
		gain += worth(state, tid, pid, counts, tg)
	for pid in outs:
		loss += worth(state, tid, pid, counts, tg)
	# Money is worth a little less than players once the auction is over.
	if cash > 0:
		gain += cash * 0.85
	else:
		loss += -cash
	var diff := str(state.get("meta", {}).get("settings", {}).get("difficulty", "medium"))
	var need: float = loss * float(MARGIN.get(diff, 1.07)) - gain
	if need <= 0.0:
		return {"ok": true, "why": ""}
	if outs.is_empty():
		return {"ok": false, "why": "Too expensive for them"}
	return {"ok": false, "why": "They'd want about %s more" % DB.fmt_price(maxi(25, ceili(need / 0.85 / 25.0) * 25))}


## A trade one of the bots would like to make now, with another bot or with a
## manager. {} if nothing sensible turned up.
static func ai_idea(state: Dictionary, rng: RandomNumberGenerator, now: int) -> Dictionary:
	var teams: Dictionary = state.get("teams", {})
	var trades := all(state)
	var done := {}
	for uid in state.get("players", {}):
		if state["players"][uid].get("traded", false):
			done[state["players"][uid].get("team", "")] = true
	var bots := []
	var humans := []
	for tid in teams:
		if teams[tid].get("ai", false):
			bots.append(tid)
		elif not done.has(tid):
			var sent := 0
			var waiting := 0
			for id in trades:
				if trades[id]["to"] == tid and teams[trades[id]["from"]].get("ai", false):
					sent += 1
					waiting += 1 if trades[id]["status"] == "pending" else 0
			if sent < MAX_AI_OFFERS and waiting < 2:
				humans.append(tid)
	if bots.is_empty():
		return {}
	var bot_deals := 0
	for id in trades:
		if teams[trades[id]["from"]].get("ai", false) and teams[trades[id]["to"]].get("ai", false):
			bot_deals += 1
	var to_human := not humans.is_empty() and (rng.randf() < 0.65 or bots.size() < 2)
	if not to_human and (bots.size() < 2 or bot_deals >= MAX_AI_TRADES):
		return {}
	for attempt in 80:
		var a: String = bots[rng.randi_range(0, bots.size() - 1)]
		var pick: Array = humans if to_human else bots
		var b: String = pick[rng.randi_range(0, pick.size() - 1)]
		var sa: Array = teams[a].get("squad", {}).keys()
		var sb: Array = teams[b].get("squad", {}).keys()
		if a == b or sa.is_empty() or sb.is_empty():
			continue
		var want: String = sb[rng.randi_range(0, sb.size() - 1)]
		var give := []
		if rng.randf() < 0.65:
			give.append(sa[rng.randi_range(0, sa.size() - 1)])
		var vb := minf(AI.market_value(DB.player(want)), 2500.0)
		if vb < 100.0:
			continue   # nobody rings up about a fringe player
		var va := minf(AI.market_value(DB.player(give[0])), 2500.0) if not give.is_empty() else 0.0
		var cash := roundi((vb - va) * rng.randf_range(0.95, 1.2) / 25.0) * 25
		var t := {"from": a, "to": b, "give": give, "get": [want], "cash": cash, "status": "pending", "why": "", "at": now}
		if error(state, t) != "" or not judge(state, t, a)["ok"]:
			continue
		if to_human:
			# Don't pester people with lowball offers.
			if va + cash < vb * 0.95:
				continue
		elif not judge(state, t, b)["ok"]:
			continue
		return {"trades/ai%d" % now: t}
	return {}


# ------------------------------------------------------------------ open / close

## The window is over once every connected manager is done, or time runs out.
static func finished(state: Dictionary, now: int) -> bool:
	var ends := int(state.get("meta", {}).get("trade_ends", 0))
	if ends > 0 and now >= ends:
		return true
	var online: bool = state.get("meta", {}).get("online", false)
	var players: Dictionary = state.get("players", {})
	for uid in players:
		if online and now - int(players[uid].get("seen", 0)) > 20000:
			continue
		if state.get("teams", {}).has(players[uid].get("team", "")) and not players[uid].get("traded", false):
			return false
	return true


## Close the window: fresh XIs for the new squads, then on to picking teams.
static func end_updates(state: Dictionary) -> Dictionary:
	var up := {"meta/status": "review", "meta/trade_ends": null}
	for id in pending(state):
		up.merge(_close(id, "rejected", "Trade window closed"))
	for uid in state.get("players", {}):
		for k in ["offer", "reply", "traded"]:
			up["players/%s/%s" % [uid, k]] = null
	for tid in state.get("teams", {}):
		up["teams/%s/xi" % tid] = XI.best_xi(state["teams"][tid].get("squad", {}).keys())
	return up
