class_name GSVoteBallot
extends RefCounted

## The open ballot: what is on it, who voted for what, and who won.
## A ballot is an ordered list of ids, the one shape every counting method reads, so the wire never changes with the method.
## Nothing here draws or counts down; [GSVoteDirector] joins it to players and a clock.

# No log channel: a tally and a rule. GSVoteDirector, which joins it to players and a
# clock, logs a vote opening and its result; a refused cast goes back to the voter.

## The pseudo-option for "keep this and add time to it".
const EXTEND := &"__extend__"

## The pseudo-option for "change nothing and add nothing".
const KEEP := &"__keep__"

## The pseudo-option for "I have no opinion": recorded, counted toward nothing.
## Stored as an empty ballot, which every counting method already skips.
const ABSTAIN := &"__abstain__"

signal opened(options: Array)
signal voted(voter: StringName, choices: Array)
signal closed(result: GSVoteResult)

## The choices on the ballot, in order. Nominations first.
var options: Array[GSVoteChoice] = []

## voter -> Array[StringName], in preference order.
var ballots: Dictionary = {}

## voter -> multiplier. Absent means 1.0.
var weights: Dictionary = {}

## How many people could vote when the ballot opened.
var eligible: int = 0

## Runoffs already held for this decision. Bounded by [member GSVoteRules.max_runoffs].
var runoffs_held: int = 0

var open: bool = false

var rules: GSVoteRules = null

## Consulted only by [constant GSVoteRules.TieBreak.LEAST_RECENTLY_PLAYED]. Optional.
var history: GSVoteHistory = null

## Consulted only by [constant GSVoteRules.TieBreak.NOMINATION_ORDER]. Optional.
var nominations: GSVoteNominations = null

## Whether "extend" may be offered right now, set by [GSVoteDirector] from the clock.
## A ballot must not offer an option that does nothing if it wins.
var extend_available: bool = true

## Whether this ballot was opened early — by rocking the vote — rather than by a limit
## running out. Decides whether "don't change" stands in for "extend"; see
## [member GSVoteRules.early_vote_keep]. Survives a runoff, cleared by [method reset].
var early: bool = false


static func of(p_rules: GSVoteRules) -> GSVoteBallot:
	var ballot := GSVoteBallot.new()
	ballot.rules = p_rules
	return ballot



## Opens a ballot over [param p_options].
func begin(p_options: Array[GSVoteChoice], p_eligible: int) -> GSResult:
	if open:
		return GSResult.fail(GSError.CODE_STATE, "A ballot is already open.")

	if rules == null:
		return GSResult.fail(GSError.CODE_STATE, "A ballot needs rules.")

	if p_options.is_empty() and not rules.include_extend and not rules.include_keep:
		return GSResult.fail(
			GSError.CODE_STATE,
			"There is nothing to vote on.",
			"no options were offered and neither extend nor keep is on the ballot"
		)

	options = p_options.duplicate()
	ballots.clear()
	weights.clear()
	eligible = maxi(p_eligible, 0)
	runoffs_held = 0
	open = true

	opened.emit(option_ids())

	return GSResult.success(options)


## Re-opens over the tied or leading options, keeping the runoff count.
## The ballots are cleared: a runoff asks a different question.
func begin_runoff(ids: Array[StringName]) -> GSResult:
	var kept: Array[GSVoteChoice] = []

	for choice in options:
		if ids.has(choice.id):
			kept.append(choice)

	var held := runoffs_held + 1
	var extend_in := ids.has(EXTEND)
	var keep_in := ids.has(KEEP)

	open = false

	var started := begin(kept, eligible)

	if not started.ok:
		return started

	runoffs_held = held

	# The pseudo-options survive a runoff only if they were in the tie. An extend that
	# came third does not get a second chance because two maps drew.
	_runoff_extend = extend_in
	_runoff_keep = keep_in

	return GSResult.success(kept)


## Set while a runoff is running, to restrict the pseudo-options to those that tied.
var _runoff_extend: bool = true
var _runoff_keep: bool = true

static var _native: RefCounted = GSNativeHooks.make(&"GSSimVoteTick", "votes are not counted")


func has_extend() -> bool:
	return _offers() & 1 != 0


func has_keep() -> bool:
	return _offers() & 2 != 0


func has_abstain() -> bool:
	return _offers() & 4 != 0


# native-twin: GSSimVoteTick.offers
func _offers() -> int:
	return _native.offers(self) if _native != null else 0


## Every votable id, in the order a player sees them (what a number typed into chat indexes).
## Presentation only: counting and tie-breaking use [method countable_ids].
# native-twin: GSSimVoteTick.option_ids
func option_ids() -> Array[StringName]:
	return _native.option_ids(self, true) if _native != null else ([] as Array[StringName])


## Every id a vote can count toward, choices first, the order ties are broken in.
## The pseudo-options stay last whatever the ballot shows, or moving "extend" up a menu would hand it every tie.
# native-twin: GSSimVoteTick.option_ids
func countable_ids() -> Array[StringName]:
	return _native.option_ids(self, false) if _native != null else ([] as Array[StringName])


# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func find_option(id: StringName) -> GSVoteChoice:
	for choice in options:
		if choice.id == id:
			return choice

	return null


func has_option(id: StringName) -> bool:
	return option_ids().has(id)



## Records a ballot. [param choices] is in preference order.
## [param weight] is what "an admin's vote counts double" turns into; 1.0 is the default.
# hot-script: rules runs when a vote is started or cast. Per-tick work here: WRITE IT IN RUST.
func cast_vote(
	voter: StringName,
	choices: Array[StringName],
	weight: float = 1.0
) -> GSResult:
	if not open:
		return GSResult.fail(GSError.CODE_STATE, "There is no vote running.")

	if choices.is_empty():
		return GSResult.fail(GSError.CODE_INVALID, "No choice was given.")

	if ballots.has(voter) and not rules.changeable_until_close:
		return GSResult.fail(
			GSError.CODE_STATE, "You have already voted."
		)

	if choices[0] == ABSTAIN and has_abstain():
		# An empty ballot: this voter has answered, and answered nothing.
		ballots[voter] = [] as Array[StringName]
		weights[voter] = weight
		voted.emit(voter, [ABSTAIN])
		return GSResult.success([] as Array[StringName])

	var legal: Array[StringName] = []
	var known := option_ids()

	for id in choices:
		if not known.has(id):
			return GSResult.fail(
				GSError.CODE_INVALID,
				"'%s' is not on the ballot." % id,
				"on it: %s" % ", ".join(_as_strings(known))
			)

		if legal.has(id) or id == ABSTAIN:
			# "No vote" ranked below a real preference means nothing: the preference is
			# the vote. Dropped rather than refused, like a duplicate.
			continue

		legal.append(id)

	match rules.method:
		GSVoteRules.Method.APPROVAL:
			if rules.approval_max_choices > 0:
				legal = legal.slice(0, rules.approval_max_choices)
		GSVoteRules.Method.INSTANT_RUNOFF:
			pass
		_:
			# A ranked ballot sent to a server counting first preferences is read as its first
			# preference, not refused: the client does not know how this server counts.
			legal = legal.slice(0, 1)

	ballots[voter] = legal
	weights[voter] = weight

	voted.emit(voter, legal)

	return GSResult.success(legal)


func withdraw(voter: StringName) -> bool:
	if not ballots.has(voter):
		return false

	ballots.erase(voter)
	weights.erase(voter)

	return true


func voter_count() -> int:
	return ballots.size()


## Voters who chose something, as opposed to abstaining.
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func real_voter_count() -> int:
	var count := 0

	for voter: Variant in ballots:
		if not (ballots[voter] as Array).is_empty():
			count += 1

	return count


# hot-script: rules runs when a vote closes. Per-tick work here: WRITE IT IN RUST.
func abstention_count() -> int:
	return ballots.size() - real_voter_count()


func has_voted(voter: StringName) -> bool:
	return ballots.has(voter)


## Whether everybody who could vote has.
func everybody_voted() -> bool:
	return eligible > 0 and ballots.size() >= eligible


# hot-script: rules runs on an event: on a vote cast, a player leaving or a ballot opening or closing. Per-tick work here: WRITE IT IN RUST.
func _weight_of(voter: StringName) -> float:
	return float(weights.get(voter, 1.0))


# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
static func _as_strings(ids: Array[StringName]) -> PackedStringArray:
	var out := PackedStringArray()

	for id in ids:
		out.append(String(id))

	return out



## Current counts by id, including zero-vote options so a tally renders in full.
##
## Approval counts every entry on a ballot; every other method counts the first.
# native-twin: GSSimVoteTick.tally
func tally() -> Dictionary:
	return _native.tally(self) if _native != null else {}


## Closes the ballot and decides it.
# hot-script: rules runs when a vote closes. Per-tick work here: WRITE IT IN RUST.
func resolve() -> GSVoteResult:
	var result := GSVoteResult.new()

	if not open:
		result.summary = "There was no vote running."
		closed.emit(result)
		return result

	open = false

	result.eligible = eligible
	result.votes_cast = ballots.size()
	result.abstained = abstention_count()

	var ids := countable_ids()

	if ids.is_empty():
		result.summary = "Nothing was on the ballot."
		closed.emit(result)
		return result

	var counts := tally()
	result.counts = counts

	if real_voter_count() == 0:
		# Distinguished from "too few voted": nobody at all voting is usually an empty
		# server or a vote nobody was shown, and a quorum message about it is confusing.
		# Everybody abstaining is the same answer — nobody chose anything.
		result.outcome = GSVoteResult.Outcome.EMPTY
		result.summary = "Nobody voted." if ballots.is_empty() else "Everybody abstained."
		closed.emit(result)
		return result

	if rules.quorum > 0.0 and eligible > 0:
		var turnout := float(ballots.size()) / float(eligible)

		if turnout < rules.quorum:
			# The leader is worked out BEFORE the outcome is stamped. _leader can ask
			# for a runoff, and a runoff nobody voted enough in is not the answer to
			# "too few people voted".
			var leader := _leader(counts, result)
			result.outcome = GSVoteResult.Outcome.NO_QUORUM
			result.winner_id = leader
			result.winner = find_option(leader)
			result.summary = "Not enough people voted (%d of %d, %d%% needed)." % [
				ballots.size(), eligible, int(rules.quorum * 100.0)
			]
			closed.emit(result)
			return result

	match rules.method:
		GSVoteRules.Method.INSTANT_RUNOFF:
			_resolve_instant_runoff(result)
		GSVoteRules.Method.MAJORITY_RUNOFF:
			_resolve_majority(result, counts)
		_:
			_settle(result, _leader(counts, result), counts)

	closed.emit(result)

	return result


# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func _total(counts: Dictionary) -> float:
	var sum := 0.0

	for id: Variant in counts:
		sum += float(counts[id])

	return sum


# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func _resolve_majority(result: GSVoteResult, counts: Dictionary) -> void:
	var leader := _leader(counts, result)

	if result.outcome == GSVoteResult.Outcome.RUNOFF:
		_settle(result, leader, counts)
		return

	var total := _total(counts)
	var share := float(counts.get(leader, 0.0)) / maxf(total, 1.0)

	if share >= rules.majority_fraction:
		_settle(result, leader, counts)
		return

	if runoffs_held >= rules.max_runoffs:
		# Out of runoffs. Taking the leader is the only answer that terminates, and a
		# server that kept holding runoffs would never change anything.
		_settle(result, leader, counts)
		result.summary += " (no majority, and the runoffs are used up)"
		return

	var ordered := _ordered_ids_by_count(counts)
	var take := mini(rules.runoff_options, ordered.size())

	# Anything tied with the last place that made it goes through too, rather than
	# cutting the tie by ballot order.
	while take < ordered.size() and is_equal_approx(
		float(counts.get(ordered[take], 0.0)), float(counts.get(ordered[take - 1], 0.0))
	):
		take += 1

	result.outcome = GSVoteResult.Outcome.RUNOFF
	result.runoff_ids = ordered.slice(0, take)
	result.summary = "No majority — a runoff between %s." % ", ".join(
		_as_strings(result.runoff_ids)
	)


## Eliminates the last-placed choice until something has a majority.
## Ties for last are eliminated in reverse ballot order, the mirror of the winner tie-break.
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func _resolve_instant_runoff(result: GSVoteResult) -> void:
	var remaining := countable_ids()
	var counts := {}

	while true:
		counts = _count_among(remaining)
		result.rounds.append(counts.duplicate())

		# Only the settling round's tie counts: a tie in an earlier one eliminates and goes
		# on, and a runoff asked for there would outlive a later majority.
		result.outcome = GSVoteResult.Outcome.EMPTY
		result.runoff_ids.clear()
		result.tied_ids.clear()
		result.tie_break = ""

		var total := _total(counts)
		var leader := _leader(counts, result)

		if total <= 0.0:
			_settle(result, leader, counts)
			return

		if float(counts.get(leader, 0.0)) / total >= rules.majority_fraction:
			result.counts = counts
			_settle(result, leader, counts)
			return

		if remaining.size() <= 2:
			result.counts = counts
			_settle(result, leader, counts)
			return

		var loser := _last_placed(counts, remaining)
		remaining.erase(loser)

	# Unreachable; GDScript wants no return here because the loop never exits.


# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func _count_among(remaining: Array[StringName]) -> Dictionary:
	var counts := {}

	for id in remaining:
		counts[id] = 0.0

	for voter: Variant in ballots:
		var choices: Array = ballots[voter]
		var weight := _weight_of(voter)

		for id: Variant in choices:
			if remaining.has(id):
				counts[id] = float(counts[id]) + weight
				break

	return counts


# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func _last_placed(counts: Dictionary, remaining: Array[StringName]) -> StringName:
	var worst := INF
	var loser: StringName = remaining[0]

	for id in remaining:
		var votes := float(counts.get(id, 0.0))

		# `<=` rather than `<`: later on the ballot loses a tie for last, which is the
		# mirror of BALLOT_ORDER resolving a tie for first toward the front.
		if votes <= worst:
			worst = votes
			loser = id

	return loser



## Turns a winning id into an outcome, applying the extend and keep rules.
# hot-script: rules runs when a vote closes. Per-tick work here: WRITE IT IN RUST.
func _settle(result: GSVoteResult, winner_id: StringName, counts: Dictionary) -> void:
	result.counts = result.counts if not result.counts.is_empty() else counts

	# A tie-break of RUNOFF has already decided the outcome, and settling on top of it
	# would announce a winner the server is about to hold another vote about. The id it
	# returned is only the placeholder leader; the runoff is the answer.
	if result.outcome == GSVoteResult.Outcome.RUNOFF:
		result.summary = "A tie — a runoff between %s." % ", ".join(
			_as_strings(result.runoff_ids)
		)
		return

	if winner_id == EXTEND:
		result.outcome = GSVoteResult.Outcome.EXTEND
		result.winner_id = EXTEND
		result.summary = "The players voted to extend."
		return

	if winner_id == KEEP:
		result.outcome = GSVoteResult.Outcome.KEEP
		result.winner_id = KEEP
		result.summary = "The players voted to stay."
		return

	if winner_id == &"":
		result.outcome = GSVoteResult.Outcome.EMPTY
		result.summary = "The vote decided nothing."
		return

	result.outcome = GSVoteResult.Outcome.WINNER
	result.winner_id = winner_id
	result.winner = find_option(winner_id)

	var name := result.winner.label() if result.winner != null else String(winner_id)
	var votes := float(counts.get(winner_id, 0.0))

	result.summary = "%s wins with %s." % [name, _format_votes(votes)]

	if result.tie_break != "":
		result.summary += " (tie, %s)" % result.tie_break


# hot-script: rules runs when a vote closes. Per-tick work here: WRITE IT IN RUST.
static func _format_votes(votes: float) -> String:
	if is_equal_approx(votes, roundf(votes)):
		var whole := int(roundf(votes))
		return "%d vote%s" % [whole, "" if whole == 1 else "s"]

	return "%.1f votes" % votes


## The leading id, with ties broken by the configured rule.
## Records the tie-break on [param result] so the announcement can say why.
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func _leader(counts: Dictionary, result: GSVoteResult) -> StringName:
	var best := -INF
	var tied: Array[StringName] = []

	for id in countable_ids():
		if not counts.has(id):
			continue

		var votes := float(counts[id])

		if votes > best + 0.0001:
			best = votes
			tied = [id] as Array[StringName]
		elif absf(votes - best) <= 0.0001:
			tied.append(id)

	if tied.is_empty():
		return &""

	# Both halves of extend_needs_majority live here. On: extend leading on a tie is not
	# winning, or a server never changes. Off: the incumbent keeps the tie; leaving it to
	# BALLOT_ORDER would hand it to the map, since pseudo-options sort last.
	if tied.size() > 1 and tied.has(EXTEND):
		if rules.extend_needs_majority:
			tied.erase(EXTEND)
		else:
			result.tie_break = "extend keeps a tie"
			result.tied_ids = tied.duplicate()
			return EXTEND

	if tied.size() == 1:
		return tied[0]

	result.tied_ids = tied.duplicate()

	return _break_tie(tied, result)


func _break_tie(tied: Array[StringName], result: GSVoteResult) -> StringName:
	match rules.tie_break:
		GSVoteRules.TieBreak.NOMINATION_ORDER:
			if nominations != null:
				result.tie_break = "nominated first"
				return _min_by(tied, func(id: StringName) -> int:
					return nominations.first_index(id)
				)

			result.tie_break = "first on the ballot"
			return tied[0]

		GSVoteRules.TieBreak.LEAST_RECENTLY_PLAYED:
			if history != null:
				result.tie_break = "longest unplayed"
				# plays_since is -1 for "never played", which must sort best rather than
				# worst — so it is mapped to the largest possible distance.
				return _min_by(tied, func(id: StringName) -> int:
					var since := history.plays_since(id)
					return -0x7FFFFFFF if since < 0 else -since
				)

			result.tie_break = "first on the ballot"
			return tied[0]

		GSVoteRules.TieBreak.RANDOM:
			result.tie_break = "drawn"
			var rng := RandomNumberGenerator.new()
			rng.seed = rules.tie_break_seed
			var picked := tied[rng.randi_range(0, tied.size() - 1)]
			# Advanced deterministically rather than reseeded from the clock, so a
			# client following the same ballots reaches the same answer — the reason
			# GSMapRotation advances its seed the same way.
			rules.tie_break_seed = int(
				hash(String(picked)) ^ (rules.tie_break_seed * 1103515245 + 12345)
			) & 0x7FFFFFFF
			return picked

		GSVoteRules.TieBreak.RUNOFF:
			if runoffs_held < rules.max_runoffs:
				result.outcome = GSVoteResult.Outcome.RUNOFF
				result.runoff_ids = tied.duplicate()
				result.tie_break = "runoff"
				return tied[0]

			result.tie_break = "first on the ballot (out of runoffs)"
			return tied[0]

		_:
			result.tie_break = "first on the ballot"
			return tied[0]


func _min_by(ids: Array[StringName], key: Callable) -> StringName:
	var best: StringName = ids[0]
	var best_key: int = key.call(best)

	for id in ids:
		var k: int = key.call(id)

		if k < best_key:
			best_key = k
			best = id

	return best


## Ids ordered by count, most first, ties in ballot order.
# hot-script: rules runs when a vote closes. Per-tick work here: WRITE IT IN RUST.
func _ordered_ids_by_count(counts: Dictionary) -> Array[StringName]:
	var order := countable_ids()
	var out := order.duplicate()

	out.sort_custom(func(a: StringName, b: StringName) -> bool:
		var ca := float(counts.get(a, 0.0))
		var cb := float(counts.get(b, 0.0))

		if not is_equal_approx(ca, cb):
			return ca > cb

		return order.find(a) < order.find(b)
	)

	return out


func reset() -> void:
	open = false
	options.clear()
	ballots.clear()
	weights.clear()
	runoffs_held = 0
	_runoff_extend = true
	_runoff_keep = true
	extend_available = true
	early = false


func describe() -> Dictionary:
	return {
		"open": open,
		"options": option_ids().size(),
		"votes": ballots.size(),
		"abstained": abstention_count(),
		"eligible": eligible,
		"early": early,
		"runoffs": runoffs_held,
		"tally": tally(),
	}
