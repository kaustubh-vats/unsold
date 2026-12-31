extends VBoxContainer
## Trade window, between the auction and picking the XI. Answer offers from
## other franchises (bots included) and make your own: players, money or both.

const STEP := 25          # cash buttons, in lakh
const BIG_STEP := 100

var timer_label: Label
var purse_label: Label
var squad_label: Label
var list: VBoxContainer
var done_btn: Button
var wait_label: Label
var sheet: Sheet
var tab := "offers"
var tabs: HBoxContainer

# The offer being put together.
var b_to := ""
var b_give := []
var b_get := []
var b_cash := 0

var _sig := ""
var _status := {}         # trade id -> last status seen, to announce changes
var _answered := {}       # trade ids already answered here, waiting for the host


func _ready() -> void:
	add_theme_constant_override("separation", 10)
	var s := Game.store
	var tid := s.my_team()
	var head := UI.hbox(12)
	head.add_child(UI.crest(tid, 58))
	var hv := UI.vbox(0)
	hv.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	timer_label = UI.caption("Auction complete", UI.GOLD)
	hv.add_child(timer_label)
	hv.add_child(UI.display("Trade window", 36))
	head.add_child(hv)
	head.add_child(UI.theme_button())
	head.add_child(UI.sound_button())
	add_child(head)

	var me := UI.glass(12)
	var mh := UI.hbox(14)
	me.add_child(mh)
	for k in ["Purse left", "Squad"]:
		var v := UI.vbox(-4)
		v.add_child(UI.caption(k, UI.MUTED, 9))
		var l := UI.display("", 28, UI.GOLD if k == "Purse left" else UI.TEXT)
		v.add_child(l)
		mh.add_child(v)
		if k == "Purse left":
			purse_label = l
		else:
			squad_label = l
	mh.add_child(UI.spacer())
	var sq := UI.small_button("ALL SQUADS", _open_squads)
	mh.add_child(sq)
	add_child(me)

	var nb := UI.button("PROPOSE A TRADE", _pick_team, "primary", 18)
	add_child(nb)
	tabs = UI.hbox(0)
	add_child(tabs)
	list = UI.vbox(8)
	add_child(UI.scroll(list))
	done_btn = UI.button("DONE TRADING", _done, "normal", 17)
	add_child(done_btn)
	wait_label = UI.center(UI.wrap(UI.label("", 13, UI.MUTED)))
	add_child(wait_label)
	var trades := Trade.all(s.state)
	for id in trades:
		_status[id] = trades[id].get("status", "")
	s.changed.connect(_on_changed)
	_on_changed()


func _process(_dt: float) -> void:
	var s := Game.store
	if s == null or not is_instance_valid(s):
		return
	var ends := int(s.meta().get("trade_ends", 0))
	if ends > 0:
		var left := maxi(0, ends - s.now_ms()) / 1000
		timer_label.text = "CLOSES IN %d:%02d" % [left / 60, left % 60]


func _mine(t: Dictionary) -> bool:
	return Game.store.my_team() in [t.get("from", ""), t.get("to", "")]


func _is_done() -> bool:
	var s := Game.store
	return s.state.get("players", {}).get(s.my_uid, {}).get("traded", false)


func _on_changed() -> void:
	var s := Game.store
	if not is_instance_valid(s) or s.status() != "trade":
		return
	var trades := Trade.all(s.state)
	for id in trades:
		var st: String = trades[id].get("status", "")
		if _status.get(id, "") != st:
			_announce(trades[id], st)
			_status[id] = st
	var players: Dictionary = s.state.get("players", {})
	var done := players.keys().filter(func(uid): return players[uid].get("traded", false)).size()
	wait_label.text = ""
	if _is_done() and s.is_online():
		wait_label.text = "%d / %d managers done. You can still answer offers." % [done, players.size()]
	var t := s.team(s.my_team())
	purse_label.text = DB.fmt_price(int(t.get("purse", 0)))
	squad_label.text = "%d/%d  •  %d OS" % [Rules.squad_count(t), Rules.max_squad(t), Rules.overseas_count(t)]
	done_btn.text = "WAITING — TAP TO KEEP TRADING" if _is_done() else "DONE TRADING"
	var sig := JSON.stringify([trades, tab, _answered.keys()])
	if sig != _sig:
		_sig = sig
		_render()
		# Squads or purses may have moved under an open sheet.
		if sheet != null and is_instance_valid(sheet):
			_drop_gone()
			sheet.refresh()


func _announce(t: Dictionary, st: String) -> void:
	if not _mine(t):
		return
	var my := Game.store.my_team()
	var other := DB.team_short(t["to"] if t["from"] == my else t["from"])
	match st:
		"pending":
			if t["to"] == my:
				Sfx.play("bid")
				UI.toast(self, "New trade offer from %s" % other, UI.GOLD)
		"accepted":
			Sfx.play("sold")
			UI.toast(self, "Trade done with %s" % other, UI.GREEN)
		"rejected":
			if t["from"] == my:
				Sfx.play("outbid")
				UI.toast(self, "%s: %s" % [other, Trade.say(t["why"])] if t.get("why", "") != "" else "%s said no" % other)


func _render() -> void:
	var trades := Trade.all(Game.store.state)
	var my := Game.store.my_team()
	var ids: Array = trades.keys()
	ids.sort_custom(func(a, b): return int(trades[a].get("at", 0)) > int(trades[b].get("at", 0)))
	var to_me := ids.filter(func(id): return trades[id]["to"] == my and trades[id]["status"] == "pending")
	var from_me := ids.filter(func(id): return trades[id]["from"] == my)
	var deals := ids.filter(func(id): return trades[id]["status"] == "accepted")
	UI.clear(tabs)
	tabs.add_child(UI.expand(UI.segmented(["Offers (%d)" % to_me.size(), "Sent (%d)" % from_me.size(), "All deals (%d)" % deals.size()],
		["offers", "sent", "deals"], tab, func(v):
			tab = v
			_on_changed())))
	UI.clear(list)
	var show: Array = {"offers": to_me, "sent": from_me, "deals": deals}[tab]
	for id in show:
		list.add_child(_card(id, trades[id]))
	if show.is_empty():
		list.add_child(UI.spacer(14, 0))
		list.add_child(UI.center(UI.wrap(UI.label({
			"offers": "No offers waiting for you.\nOther franchises may still call, or propose a trade yourself.",
			"sent": "You haven't offered anything yet.",
			"deals": "No trades have gone through yet.",
		}[tab], 14, UI.MUTED))))


## One trade. For my own trades it's written from my side: you get / you give.
func _card(id: String, t: Dictionary) -> Control:
	var my := Game.store.my_team()
	var st: String = t["status"]
	var incoming: bool = t["to"] == my
	var other: String = t["from"] if incoming else t["to"]
	var p := UI.panel(UI.GLASS, 16, 12, UI.GOLD if incoming and st == "pending" else UI.LINE)
	var v := UI.vbox(6)
	p.add_child(v)
	var h := UI.hbox(8)
	h.add_child(UI.crest(other, 32))
	var title := UI.label(DB.team(other)["name"] if _mine(t) else "%s  ↔  %s" % [DB.team_short(t["from"]), DB.team_short(t["to"])], 15, UI.TEXT, true)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	h.add_child(title)
	var chip: Array = {"pending": ["WAITING", UI.GOLD], "accepted": ["DONE", UI.GREEN], "rejected": ["REJECTED", UI.RED],
		"cancelled": ["CANCELLED", UI.MUTED]}[st]
	h.add_child(UI.chip(chip[0], Color(chip[1], 0.14), chip[1], 11))
	v.add_child(h)
	var give: Array = t.get("give", [])
	var get: Array = t.get("get", [])
	var cash := int(t.get("cash", 0))
	if _mine(t):
		v.add_child(_side("YOU GET", give if incoming else get, cash if incoming else -cash, UI.GREEN))
		v.add_child(_side("YOU GIVE", get if incoming else give, -cash if incoming else cash, UI.RED))
	else:
		v.add_child(_side(DB.team_short(t["to"]) + " GET", give, cash, UI.MUTED))
		v.add_child(_side(DB.team_short(t["from"]) + " GET", get, -cash, UI.MUTED))
	if t.get("why", "") != "":
		v.add_child(UI.wrap(UI.label(Trade.say(t["why"]), 13, UI.RED if st == "rejected" else UI.MUTED, true)))
	if st == "pending" and incoming:
		var row := UI.hbox(8)
		var no := UI.button("REJECT", func(): _answer(id, "reject"), "danger", 15)
		var yes := UI.button("ACCEPT", func(): _answer(id, "accept"), "primary", 15)
		for b in [no, yes]:
			b.custom_minimum_size.y = 46
			b.disabled = _answered.has(id)
			row.add_child(UI.expand(b))
		v.add_child(row)
	elif st == "pending" and t["from"] == my:
		var c := UI.small_button("Cancel offer", func(): _answer(id, "cancel"))
		c.disabled = _answered.has(id)
		c.size_flags_horizontal = Control.SIZE_SHRINK_END
		v.add_child(c)
	return p


## "YOU GET": the players and, if positive, the money on one side of a trade.
func _side(title: String, pids: Array, cash: int, color: Color) -> Control:
	var h := UI.hbox(8)
	var c := UI.caption(title, color, 10)
	c.custom_minimum_size.x = 78
	c.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	h.add_child(c)
	var v := UI.vbox(2)
	v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for pid in pids:
		var p := DB.player(pid)
		v.add_child(UI.wrap(UI.label("%s%s  •  %s %d" % [p["name"], "  ✈" if p["overseas"] else "", p["role"], p["ovr"]], 14, UI.TEXT, true)))
	if cash > 0:
		v.add_child(UI.display(DB.fmt_price(cash), 20, UI.GOLD))
	elif pids.is_empty():
		v.add_child(UI.label("Nothing", 14, UI.DIM))
	h.add_child(v)
	return h


func _answer(id: String, what: String) -> void:
	_answered[id] = true
	_on_changed()
	Game.store.reply_trade(id, what)


func _done() -> void:
	await Game.store.set_trade_done(not _is_done())


func _open_squads() -> void:
	sheet = Sheet.open(self, "ALL SQUADS", func(body: VBoxContainer, sh: Sheet):
		Views.teams_list(body, func(tid): sh.push(DB.team(tid)["name"].to_upper(), func(b, _s): Views.team_page(b, tid))))


# ------------------------------------------------------------------ new offer

func _pick_team() -> void:
	sheet = Sheet.open(self, "TRADE WITH…", func(body: VBoxContainer, sh: Sheet):
		var s := Game.store
		for tid in DB.team_ids():
			if tid == s.my_team() or not s.state.get("teams", {}).has(tid):
				continue
			var t := s.team(tid)
			var who := "AI" if t.get("ai", false) else s.team_owner_name(tid)
			var row := UI.tap_panel(UI.box(UI.GLASS, 14, 12, UI.LINE), func():
				b_to = tid
				b_give = []
				b_get = []
				b_cash = 0
				sh.push("OFFER TO " + DB.team_short(tid), _builder))
			var h := UI.hbox(10)
			h.add_child(UI.crest(tid, 40))
			var v := UI.vbox(-2)
			v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			v.add_child(UI.label(DB.team(tid)["name"], 15, UI.TEXT, true))
			v.add_child(UI.caption("%s  •  %d players" % [who, Rules.squad_count(t)], UI.MUTED, 10))
			h.add_child(v)
			h.add_child(UI.display(DB.fmt_price(int(t.get("purse", 0))), 22, UI.GOLD))
			body.add_child(UI.fill_tap(row, h)))


## Forget picked players who have been traded away in the meantime.
func _drop_gone() -> void:
	var s := Game.store
	b_give = b_give.filter(func(pid): return s.team(s.my_team()).get("squad", {}).has(pid))
	b_get = b_get.filter(func(pid): return s.team(b_to).get("squad", {}).has(pid))


func _draft() -> Dictionary:
	return {"from": Game.store.my_team(), "to": b_to, "give": b_give, "get": b_get, "cash": b_cash}


func _builder(body: VBoxContainer, sh: Sheet) -> void:
	var s := Game.store
	var sum := UI.panel(UI.GLASS, 16, 12, UI.GOLD)
	var v := UI.vbox(8)
	sum.add_child(v)
	v.add_child(_side("YOU GET", b_get, -b_cash, UI.GREEN))
	v.add_child(_side("YOU GIVE", b_give, b_cash, UI.RED))
	v.add_child(UI.hline())
	v.add_child(UI.center(UI.label("No money involved" if b_cash == 0 else
		("You pay %s" if b_cash > 0 else "They pay you %s") % DB.fmt_price(absi(b_cash)), 14, UI.TEXT, true)))
	var row := UI.hbox(6)
	for step in [-BIG_STEP, -STEP, STEP, BIG_STEP]:
		var b := UI.button(("+" if step > 0 else "−") + DB.fmt_price(absi(step)), func():
			b_cash += step
			sh.refresh(), "ghost", 13)
		b.custom_minimum_size.y = 42
		row.add_child(UI.expand(b))
	v.add_child(row)
	v.add_child(UI.center(UI.caption("+ you pay more   •   − you ask for money", UI.DIM, 9)))
	var err := Trade.say(Trade.error(s.state, _draft()))
	if err != "" and not (b_give.is_empty() and b_get.is_empty()):
		v.add_child(UI.center(UI.wrap(UI.label(err, 13, UI.RED, true))))
	var send := UI.button("SEND OFFER", _send, "primary", 16)
	send.disabled = err != ""
	v.add_child(send)
	body.add_child(sum)
	_pick_list(body, sh, "THEIR SQUAD — TAP WHO YOU WANT", b_to, b_get)
	_pick_list(body, sh, "YOUR SQUAD — TAP WHO YOU OFFER", s.my_team(), b_give)


func _pick_list(body: VBoxContainer, sh: Sheet, title: String, tid: String, picked: Array) -> void:
	var squad: Dictionary = Game.store.team(tid).get("squad", {})
	body.add_child(UI.spacer(4, 0))
	body.add_child(Views.section(title, "%s left" % DB.fmt_price(int(Game.store.team(tid).get("purse", 0)))))
	var ids: Array = squad.keys()
	ids.sort_custom(func(a, b): return DB.player(a)["ovr"] > DB.player(b)["ovr"])
	for pid in ids:
		var on: bool = picked.has(pid)
		var p := DB.player(pid)
		var row := UI.tap_panel(UI.box(Color(UI.GREEN, 0.14) if on else UI.ink(0.04), 12, 10, UI.GREEN if on else Color(0, 0, 0, 0)), func():
			if picked.has(pid):
				picked.erase(pid)
			elif picked.size() >= Trade.MAX_SIDE:
				UI.toast(self, "Up to %d players each way" % Trade.MAX_SIDE)
				return
			else:
				picked.append(pid)
			sh.refresh.call_deferred())
		var h := UI.hbox(10)
		h.add_child(UI.role_icon(p["role"], 28))
		var v := UI.vbox(-2)
		v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var n := UI.label(p["name"] + ("  ✈" if p["overseas"] else ""), 14, UI.TEXT, true)
		n.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		v.add_child(n)
		v.add_child(UI.caption("%s  •  bought %s  •  worth ~%s" % [p["role"], DB.fmt_price(int(squad[pid])), DB.fmt_price(AI.deal(p, 1)["fair"])], UI.MUTED, 9))
		h.add_child(v)
		h.add_child(UI.display(str(p["ovr"]), 22, UI.GREEN if on else UI.MUTED))
		body.add_child(UI.fill_tap(row, h))


func _send() -> void:
	Game.store.offer_trade(_draft())
	tab = "sent"
	sheet.close()
	UI.toast(self, "Offer sent to %s" % DB.team_short(b_to), UI.GREEN)
	_on_changed()
