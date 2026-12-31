extends RefCounted
## Roster editor: rename, export/import round trip, reset. Preserves any
## real user roster file that exists before the test runs.

var runner


func ok(cond: bool, msg: String) -> void:
	runner.check(cond, msg)


func test_roster_roundtrip() -> void:
	var backup := ""
	var had := FileAccess.file_exists(DB.ROSTER_FILE)
	if had:
		backup = FileAccess.get_file_as_string(DB.ROSTER_FILE)
	DB.reset_roster()
	var id: String = DB.all_ids()[0]
	var default_name := DB.default_player_name(id)
	DB.set_player_name(id, "Real Name Here")
	ok(DB.player(id)["name"] == "Real Name Here", "rename applies")
	DB.set_team_names("MUM", "My Custom Team", "mct")
	ok(DB.team("MUM")["name"] == "My Custom Team" and DB.team_short("MUM") == "MCT", "team rename + upper-case code")
	var exported := DB.export_roster()
	DB.reset_roster()
	ok(DB.player(id)["name"] == default_name, "reset restores default")
	ok(DB.team_short("MUM") == "MUM", "reset restores team code")
	var res := DB.import_roster(exported)
	ok(res["ok"] and res["count"] == 2, "import applies 2 overrides (%s)" % str(res))
	ok(DB.player(id)["name"] == "Real Name Here", "imported name")
	DB.import_roster(JSON.stringify({"format": DB.ROSTER_FORMAT, "teams": {"CHE": {"primary": "#ffcc00", "secondary": "nonsense"}}}))
	ok(DB.team("CHE")["primary"] == "#ffcc00", "file sets a team colour")
	ok(DB.team("CHE")["secondary"] == DB.default_team("CHE")["secondary"], "a bad colour is ignored")
	var colours := DB.export_roster()
	DB.reset_roster()
	ok(DB.team("CHE")["primary"] == DB.default_team("CHE")["primary"], "reset restores colours")
	DB.import_roster(colours)
	ok(DB.team("CHE")["primary"] == "#ffcc00", "colours survive saving")
	DB.set_team_names("CHE", "Kings", "K")
	ok(DB.team("CHE")["primary"] == "#ffcc00", "renaming keeps colours")
	DB.set_team_names("CHE", "", "")
	ok(not DB.is_renamed("CHE") and DB.team("CHE")["primary"] == DB.default_team("CHE")["primary"], "team reset restores colours")
	DB.import_roster(exported)
	ok(not DB.import_roster("{\"hello\": 1}")["ok"], "rejects non-roster JSON")
	DB.set_player_name(id, "")
	ok(DB.player(id)["name"] == default_name, "empty name restores default")
	# Restore the user's own roster.
	DB.reset_roster()
	if had:
		DB.import_roster(backup)
	else:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(DB.ROSTER_FILE))


## An online room shows the host's names, and leaves the player's own alone.
func test_room_names() -> void:
	var own := DB.export_roster()
	DB.reset_roster()
	ok(DB.room_names()["players"].is_empty() and DB.room_names()["teams"].is_empty(), "nothing to share when nothing is renamed")
	DB.set_player_name("p001", "Host One")
	DB.set_player_name("g000", "Host Legend")
	DB.set_team_names("CHE", "Host Team", "HST")
	var shared: Dictionary = JSON.parse_string(JSON.stringify(DB.room_names()))
	DB.reset_roster()
	DB.set_player_name("p000", "Mine Zero")
	DB.set_player_name("p001", "Mine One")
	var before := DB.export_roster()
	DB.use_room_names(shared)
	ok(DB.player("p001")["name"] == "Host One" and DB.player("g000")["name"] == "Host Legend" and DB.team_short("CHE") == "HST", "host's names are shown")
	ok(DB.player("p000")["name"] == DB.default_player_name("p000"), "my rename is hidden where the host has none")
	ok(DB.export_roster() == before and FileAccess.get_file_as_string(DB.ROSTER_FILE) == before, "my saved names are untouched")
	DB.use_room_names({"v": 1, "teams": {"CHE": {"primary": "junk", "name": 5}}, "players": {"p001": 7, "zzz": "x"}})
	ok(DB.player("p001")["name"] == DB.default_player_name("p001"), "junk is ignored")
	DB.end_room_names()
	ok(DB.player("p000")["name"] == "Mine Zero" and DB.player("p001")["name"] == "Mine One" and DB.team("CHE")["name"] == DB.default_team("CHE")["name"], "my names come back")
	DB.reset_roster()
	DB.import_roster(own)
