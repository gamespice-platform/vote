class_name GSVoteClock
extends RefCounted

## How long the current choice has left, in simulated seconds and rounds, and the two ways players end it early.
## Three mechanisms, each covering a case the others do not: a limit, rock the vote, extending.
## Counted in seconds the host advances, not a wall clock, so a stall costs no map time and tests run an hour in a millisecond.

const CHANNEL := "vote.clock"

## The limit is up, or the players ended it; [param reason] is a [code]REASON_*[/code] constant.
## Emitted once per choice. What happens next is the host's business: "over" differs in a round game, a timer server and a replay.
signal expired(reason: StringName)

## Time to open the ballot: [member GSVoteRules.vote_lead_sec] or [member GSVoteRules.vote_lead_rounds] before the end.
## Separate from [signal expired] so the ballot is not opened when time is already up.
signal vote_due(reason: StringName)

## Emitted once per mark in [member GSVoteRules.warn_at_sec].
signal warning(seconds_left: float)

## Somebody rocked the vote. [param needed] is how many more are wanted.
signal rocked(voter: StringName, votes: int, needed: int)

signal extended(seconds: float, rounds: int)

## The score limit moved: an extend added [member GSVoteRules.extend_score] to it.
## A host enforcing its own limit has to hear this, or the match ends on the old number.
signal score_limit_changed(limit: int)

## A round ended. [param played] counts from 1.
signal round_ended(played: int, limit: int)

const REASON_TIME := &"time"
const REASON_ROUNDS := &"rounds"
const REASON_RTV := &"rtv"
const REASON_MANUAL := &"manual"
const REASON_SCORE := &"score"

var rules: GSVoteRules = null

## Runs the seconds, the warning marks and the two moments. Null without GameSpice Sim: the clock then stands still.
var _tick: RefCounted = GSNativeHooks.make(&"GSSimVoteTick", "vote clocks stand still")

## Seconds left. Counted down by [method advance].
var remaining: float = 0.0

## Seconds this choice was given, after any per-choice override.
var duration: float = 0.0

## Seconds since [method start]. What [member GSVoteRules.rtv_delay_sec] is measured
## against.
var elapsed: float = 0.0

## Rounds finished on this choice.
var rounds_played: int = 0

## Rounds this choice was given. 0 = no round limit.
var round_limit: int = 0

## The leading score this choice ends at. 0 = no score limit.
var score_limit: int = 0

## The leading score, as last reported by [method note_score].
var top_score: int = 0

var extends_used: int = 0

var running: bool = false

## Voter ids who have rocked the vote.
var _rocked: Dictionary = {}

var _warned: Dictionary = {}
var _expired: bool = false
var _vote_due: bool = false

## [member elapsed] before which rocking the vote is refused again, after a
## rock-the-vote ballot that changed nothing. See [member GSVoteRules.rtv_interval_sec].
var _rtv_blocked_until: float = 0.0


static func of(p_rules: GSVoteRules) -> GSVoteClock:
	var clock := GSVoteClock.new()
	clock.rules = p_rules
	return clock


## Starts the clock for a new choice. Call on every change.
## [param choice] may be null (the rules' limits apply); its overrides make time limits a property of the game.
# hot-script: rules runs on an event: on start, a command, a round end or an rtv. Per-tick work here: WRITE IT IN RUST.
func start(choice: GSVoteChoice = null) -> void:
	duration = (
		choice.duration_for(rules.duration_sec) if choice != null else rules.duration_sec
	)
	round_limit = (
		choice.rounds_for(rules.round_limit) if choice != null else rules.round_limit
	)
	score_limit = rules.score_limit

	remaining = duration
	elapsed = 0.0
	rounds_played = 0
	top_score = 0
	extends_used = 0
	_rtv_blocked_until = 0.0

	# Running means started, not "has a limit": `elapsed` must count on a clock with no
	# limit, because rtv_delay_sec is measured against it.
	running = true

	_rocked.clear()
	_warned.clear()
	_expired = false
	_vote_due = false


func stop() -> void:
	running = false


## Carries on from where the clock stopped, without restarting it.
## For a rock-the-vote ballot that changed nothing: restarting would reward an unpopular map with a fresh limit. The rtv tally goes.
# hot-script: rules runs on an event: on start, a command, a round end or an rtv. Per-tick work here: WRITE IT IN RUST.
func resume() -> void:
	running = true
	_expired = false
	_vote_due = false
	_rocked.clear()

	# A resume that lands inside the lead window asks again on the next tick, which is
	# right: the end-of-map vote has not happened, and the vote cooldown spaces it from
	# the one that just closed.
	GSLog.debug(CHANNEL, "resumed", {"remaining": formatted_remaining()})


## Refuses rocking the vote for [param seconds] of elapsed time.
# hot-script: rules runs on an event: on start, a command, a round end or an rtv. Per-tick work here: WRITE IT IN RUST.
func block_rtv_for(seconds: float) -> void:
	_rtv_blocked_until = maxf(_rtv_blocked_until, elapsed + maxf(seconds, 0.0))


## Seconds before the end at which the ballot is due, after
## [member GSVoteRules.vote_lead_fraction].
func lead_seconds() -> float:
	if rules.vote_lead_fraction > 0.0 and duration > 0.0:
		return duration * rules.vote_lead_fraction

	return rules.vote_lead_sec


## Advances by one tick of simulated time.
# native-twin: GSSimVoteTick.advance_clock
func advance(delta: float) -> void:
	if _tick != null:
		_tick.advance_clock(self, delta)


## Records the end of a round. Returns whether that ended the choice.
func note_round_end() -> bool:
	if _expired:
		return false

	rounds_played += 1
	round_ended.emit(rounds_played, round_limit)

	if round_limit <= 0:
		return false

	if not _vote_due and rounds_played >= round_limit - rules.vote_lead_rounds:
		_fire_vote_due(REASON_ROUNDS)

	if rounds_played >= round_limit:
		_fire(REASON_ROUNDS)
		return true

	return false


## Records the leading score. Returns whether that ended the choice.
## The host says what a score is (frags, round wins, points); only the leader matters.
# hot-script: rules runs on an event: on start, a command, a round end or an rtv. Per-tick work here: WRITE IT IN RUST.
func note_score(score: int) -> bool:
	if _expired:
		return false

	top_score = score

	if score_limit <= 0:
		return false

	if not _vote_due and score >= score_limit - rules.vote_lead_score:
		_fire_vote_due(REASON_SCORE)

	if score >= score_limit:
		_fire(REASON_SCORE)
		return true

	return false


func _fire_vote_due(reason: StringName) -> void:
	if _vote_due:
		return

	_vote_due = true

	GSLog.info(CHANNEL, "a vote is due", {"reason": String(reason)})

	vote_due.emit(reason)


func _fire(reason: StringName) -> void:
	# Latched, because the host's response is to run a vote and change the game, and
	# both take time. Without the latch a limit that reached zero fires again on every
	# tick until the change actually happens — a ballot opened a hundred times a second.
	if _expired:
		return

	_expired = true
	running = false

	# A limit reached without a ballot still has to open one. Otherwise a server
	# configured with no lead time — vote_lead_sec of 0, which is a legitimate and
	# common setting — expires with nothing ever having asked the players.
	_fire_vote_due(reason)

	GSLog.info(CHANNEL, "the limit is up", {"reason": String(reason)})

	expired.emit(reason)


## Ends it now, as if the limit had been reached. For a console command.
func expire_now(reason: StringName = REASON_MANUAL) -> void:
	_fire(reason)


# hot-script: rules runs on an event: on start, a command, a round end or an rtv. Per-tick work here: WRITE IT IN RUST.
func is_expired() -> bool:
	return _expired


func is_vote_due() -> bool:
	return _vote_due



func can_extend() -> bool:
	return rules.max_extends <= 0 or extends_used < rules.max_extends


func extends_left() -> int:
	if rules.max_extends <= 0:
		return 0x7FFFFFFF

	return maxi(rules.max_extends - extends_used, 0)


## Extends the current choice. False when it has been extended as often as it may be.
func extend(seconds: float = -1.0, rounds: int = -1, score: int = -1) -> bool:
	if not can_extend():
		return false

	var by_time := seconds if seconds >= 0.0 else rules.extend_seconds
	var by_rounds := rounds if rounds >= 0 else rules.extend_rounds
	var by_score := score if score >= 0 else rules.extend_score

	extends_used += 1

	if duration > 0.0:
		remaining += by_time
		duration += by_time

	if round_limit > 0:
		round_limit += by_rounds

	if score_limit > 0 and by_score > 0:
		score_limit += by_score
		score_limit_changed.emit(score_limit)

	running = true

	# The warnings and both latches reset: an extended choice has a fresh ending, and a
	# player who saw "two minutes left" ten minutes ago should see it again.
	_warned.clear()
	_expired = false
	_vote_due = false

	if rules.extend_resets_rtv:
		# The players who wanted it to end have just been outvoted. Carrying their votes
		# into the extension means it ends again the moment one more person agrees.
		_rocked.clear()

	GSLog.info(CHANNEL, "extended", {
		"seconds": by_time, "rounds": by_rounds, "score": by_score, "used": extends_used
	})

	extended.emit(by_time, by_rounds)

	return true



## How many players must rock the vote right now. 0 when it cannot pass at all.
# hot-script: rules runs on an event: on start, a command, a round end or an rtv. Per-tick work here: WRITE IT IN RUST.
func rtv_needed(player_count: int) -> int:
	if not rules.rtv_enabled or player_count < rules.rtv_min_players:
		return 0

	return maxi(int(ceil(float(player_count) * rules.rtv_fraction)), 1)


## Whether rocking the vote is allowed yet: past the start-of-map delay, and past the
## interval after a rock-the-vote ballot that changed nothing.
# hot-script: rules runs on an event: on start, a command, a round end or an rtv. Per-tick work here: WRITE IT IN RUST.
func rtv_ready() -> bool:
	return elapsed >= rules.rtv_delay_sec and elapsed >= _rtv_blocked_until


func rtv_wait_remaining() -> float:
	return maxf(maxf(rules.rtv_delay_sec, _rtv_blocked_until) - elapsed, 0.0)


## Registers a rock-the-vote. Succeeds whether or not it passed; check [method rtv_passed] or watch [signal expired].
## Idempotent per voter: a double type must not let two people end a six-player map.
# hot-script: rules runs when a vote is started or cast. Per-tick work here: WRITE IT IN RUST.
func rock_the_vote(
	voter: StringName,
	player_count: int,
	is_admin: bool = false
) -> GSResult:
	if not rules.rtv_enabled:
		return GSResult.fail(
			GSError.CODE_UNSUPPORTED, "Rocking the vote is turned off on this server."
		)

	if _expired:
		return GSResult.fail(
			GSError.CODE_STATE, "A vote is already on the way."
		)

	if not rtv_ready():
		return GSResult.fail(
			GSError.CODE_RATE_LIMITED,
			"You can rock the vote in %d seconds." % int(ceil(rtv_wait_remaining()))
		)

	if player_count < rules.rtv_min_players:
		return GSResult.fail(
			GSError.CODE_STATE,
			"There are not enough players to rock the vote.",
			"%d here, %d needed" % [player_count, rules.rtv_min_players]
		)

	if _rocked.has(voter):
		return GSResult.fail(
			GSError.CODE_STATE,
			"You have already rocked the vote.",
			"%d of %d" % [_rocked.size(), rtv_needed(player_count)]
		)

	_rocked[voter] = true

	var needed := rtv_needed(player_count)
	var votes := _rocked.size()

	rocked.emit(voter, votes, maxi(needed - votes, 0))

	if (is_admin and rules.rtv_admin_instant) or votes >= needed:
		_fire(REASON_RTV)

	return GSResult.success(votes)


## Withdraws a rock-the-vote, for a player who changes their mind.
func unrock(voter: StringName) -> bool:
	return _rocked.erase(voter)


## Withdraws a leaver's rock-the-vote, unless [member GSVoteRules.rtv_forgets_leavers] is off.
## Call it on disconnect, or the threshold falls with the player count while the leavers' votes stay.
func forget_leaver(voter: StringName) -> bool:
	if not rules.rtv_forgets_leavers:
		return false

	return unrock(voter)


## Fires the rock-the-vote if the votes already in are now enough, which a player leaving can
## make true with nobody left to type it. True if it fired.
func recount_rtv(player_count: int) -> bool:
	var needed := rtv_needed(player_count)

	if _expired or needed <= 0 or _rocked.size() < needed or not rtv_ready():
		return false

	_fire(REASON_RTV)
	return true


func rtv_votes() -> int:
	return _rocked.size()


func has_rocked(voter: StringName) -> bool:
	return _rocked.has(voter)



## Time remaining as [code]m:ss[/code], or a word when there is no clock.
# hot-script: rules runs on an event: on start, a command, a round end or an rtv. Per-tick work here: WRITE IT IN RUST.
func formatted_remaining() -> String:
	if duration <= 0.0:
		return "no limit"

	var total := maxf(remaining, 0.0)

	return "%d:%02d" % [int(total / 60.0), int(fmod(total, 60.0))]


## The one line a `timeleft` command replies with.
func timeleft_line() -> String:
	var parts := PackedStringArray()

	if duration > 0.0:
		parts.append("%s left" % formatted_remaining())

	if round_limit > 0:
		parts.append("round %d of %d" % [rounds_played + 1, round_limit])

	if score_limit > 0:
		parts.append("score %d of %d" % [top_score, score_limit])

	if parts.is_empty():
		parts.append("no time limit")

	return ", ".join(parts)


func describe() -> Dictionary:
	return {
		"running": running,
		"remaining": formatted_remaining(),
		"rounds": "%d of %s" % [
			rounds_played, "-" if round_limit <= 0 else str(round_limit)
		],
		"score": "%d of %s" % [top_score, "-" if score_limit <= 0 else str(score_limit)],
		"extends": "%d of %s" % [
			extends_used, "unlimited" if rules.max_extends <= 0 else str(rules.max_extends)
		],
		"rtv": _rocked.size(),
		"vote_due": _vote_due,
		"expired": _expired,
	}


func _to_string() -> String:
	return "GSVoteClock(%s)" % timeleft_line()
