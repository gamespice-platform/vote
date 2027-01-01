class_name GSVoteBallotFeed
extends RefCounted

## Sends a [GSVoteBallotView] whenever the ballot it describes changes, and nothing otherwise; call [method poll] every tick after director.advance.
## Polled, not signal-driven: a voter who leaves is withdrawn by [method GSVoteDirector.forget_voter] without a signal. It does take [signal GSVoteDirector.vote_closed], since the result is gone by the next poll.
## Several feeds can run at once, each with its own [member title] and [member command], so a client can draw two ballots and answer each.

## What [method poll] sends: one [Dictionary], a [GSVoteBallotView] state with
## [member title] and [member command] added.
var send_fn: Callable = Callable()

## Who a voter is, for the avatars. See [method GSVoteBallotView.state_of].
## Also handed to [member GSVoteDirector.people_fn] when the director has none, so chat names the same player the ballot draws.
var people_fn: Callable = Callable():
	set(value):
		people_fn = value

		if director != null and not director.people_fn.is_valid():
			director.people_fn = value

## The heading a client draws over the ballot.
var title: String = "Vote"

## The console command a choice is typed as, without its prefix character. A client sends
## [code]!<command> <n>[/code], which is exactly what a player typing it sends.
var command: String = "votefor"

var director: GSVoteDirector = null

## The last state sent, so an unchanged ballot sends nothing. Empty: nothing sent yet.
var _last: Dictionary = {}

## A closed state waiting for the next [method poll], from [signal GSVoteDirector.vote_closed].
var _closed: Dictionary = {}

## Says whether the open ballot changed since the last poll, so an unchanged one builds nothing.
var _watch: RefCounted = GSNativeHooks.make(&"GSSimVoteTick", "ballots are not sent")


static func of(p_director: GSVoteDirector, p_send_fn: Callable) -> GSVoteBallotFeed:
	var feed := GSVoteBallotFeed.new()
	feed.director = p_director
	feed.send_fn = p_send_fn

	if p_director != null:
		p_director.vote_closed.connect(feed._on_closed)

	return feed


## Sends the ballot if it changed since the last send. Call once a tick.
# native-twin: GSSimVoteTick.poll
func poll() -> void:
	if _watch != null:
		_watch.poll(self)


## What a player who joins now should be shown: the open ballot, or an empty dictionary when
## there is none. For a host that sends to one player as they arrive.
func snapshot() -> Dictionary:  # hot-script: rules not on a traced tick path (events, setup or a script override). Per-tick work here: WRITE IT IN RUST.
	var state := current()
	return state if bool(state.get("open", false)) else {}


## The state this feed would send now, [member title] and [member command] included.
# native-twin: GSSimVoteTick.feed_state
func current() -> Dictionary:
	return _watch.feed_state(self) if _watch != null else {"open": false}


## Forgets what was sent, so the next [method poll] sends again. For a host whose clients
## were all replaced — a game change rebuilt their screens.
func reset() -> void:
	_last = {}
	_closed = {}

	if _watch != null:
		_watch.forget_ballot()


## What an operator asks of a feed that seems to send nothing: whether it can send at all,
## and what it last sent.
func describe() -> Dictionary:
	return {
		"title": title,
		"command": command,
		"director": director != null,
		"can_send": send_fn.is_valid(),
		"sent_open": bool(_last.get("open", false)),
		"sent_anything": not _last.is_empty(),
		"closed_waiting": not _closed.is_empty(),
	}


func _on_closed(result: GSVoteResult) -> void:
	_closed = GSVoteBallotView.closed_state(director, result)
