extends "res://examples/selftest/selftest_config_and_quorum.gd"

## Selftest sections: that every rules setting is read.


## Fails for any setting nothing reads.
## Read only by the native vote tick (GameSpice Sim's vote_tick.rs), so no script here names them.
const READ_BY_GS_SIM: Array[String] = [
	"early_vote_keep",
	"include_abstain",
	"pseudo_options_first",
	"unofficial_marker",
	"close_when_all_voted",
]


func _test_every_setting_is_read() -> void:
	_section("Every setting is read by something")

	var sources := {}
	_read_scripts("res://addons/gs_vote", sources)

	_check(sources.size() >= 12, "%d scripts scanned" % sources.size())

	var rules := GSVoteRules.new()
	var declarations := str(sources.get("res://addons/gs_vote/core/gs_vote_rules.gd", ""))
	var unread := PackedStringArray()

	for key in rules.config_keys():
		if key in READ_BY_GS_SIM or _reads_setting(key, sources, declarations):
			continue

		unread.append(key)

	_check(
		unread.is_empty(),
		"all %d settings are read somewhere" % rules.config_keys().size(),
		"declared and read by nothing: %s" % ", ".join(unread)
	)

	_done()
