class_name GSVoteBallotView
extends RefCounted

## A ballot as a player's screen draws it: options, counts, who voted for what, and how to choose.
## The other half of [GSVoteClockView]: a dictionary a server makes from its director and a client draws from, with no wire format of its own. Fields: docs/design.md "A ballot a player can click".
## Options are in [method GSVoteBallot.option_ids] order (what a typed number indexes), never [method GSVoteBallot.countable_ids]. A pure function of the director; logs nothing.

## Longest label sent.
const MAX_LABEL := 48

static var _native: RefCounted = GSNativeHooks.make(&"GSSimVoteTick", "ballots are not described")


## The ballot [param director] has open, or a closed one when it has none.
## [param people_fn] answers [code]voter -> {"name", "avatar"}[/code] (the host's, since voter ids are the server's); optional.
# native-twin: GSSimVoteTick.ballot_state
static func state_of(director: GSVoteDirector, people_fn: Callable = Callable()) -> Dictionary:
	return _native.ballot_state(director, people_fn) if _native != null else {"open": false}


## The closed state for [param result]: what won, for a client to show briefly before the
## ballot goes away.
static func closed_state(director: GSVoteDirector, result: GSVoteResult) -> Dictionary:
	var out := {"open": false}

	if result == null:
		return out

	if result.winner_id != &"":
		out["winner"] = (
			director.option_label(result.winner_id) if director != null
			else String(result.winner_id)
		).left(MAX_LABEL)

	if result.outcome == GSVoteResult.Outcome.RUNOFF:
		out["runoff_next"] = true

	return out
