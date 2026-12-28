# Changelog

Earlier releases are described in full at
<https://github.com/alexdont/laev/releases>.

## 0.1.70

**"exit: offline (413, Content Too Large)" — which was two wrong things in one line.**

The server had read the request and refused its *size*. Nothing was wrong with
the network, the connection or the key, and saying "offline" sent the user
looking at their wifi. A refused body now says so, and says how big it was.

Then the body itself, which had three things wrong with it:

**A backup that was never meant to leave the machine.** `Laev.Days` keeps a
`.log.bak` beside a log it folds, so there is a way back from a bad fold. The
sync read whatever was in the directory, so it went up with the rest and down
onto every other device: **665 KiB of a 1.64 MiB document, one file.** A Mac's
`.DS_Store` rode along the same way. Only laev's own records travel now, and a
stray already in the document is retired *empty* — an ordinary tombstone keeps
what the record held, which for a 665 KiB copy of a log is the problem rather
than the fix.

**A log that only folded when you opened Stats.** It folds back to one line a
day once it gets long, but that ran inside `totals/0` — so on a device whose
owner never opens that page, every five-second line stayed: **22,447 of them
across 52 days**, where 52 lines say the same thing. It folds when the sync
gathers it now, which is the other moment the size matters. Another device's
log is still never touched: folding in days laev did not record here would
duplicate them.

**And the whole document in one request.** The full sync — which is what runs
at exit — sent everything as one body, so the account only had to grow before
it stopped fitting. When a server refuses it, the same records go through the
merge endpoint in pieces that fit instead. Merges are last-write-wins and a
merge of every record, tombstones included, says what the whole document says —
so nothing is lost, and a run that stops halfway leaves the server holding a
prefix rather than a half-written record.

**1.64 MiB → 0.6 MiB** on the account this was found on. Worth being plain
about what that does and does not fix: the part that grows with the library
still grows, at roughly **1.2 MiB at twice this size** — the batching is what
keeps that from mattering, not the shrinking.

**And one second of a film, counted twice.** Before the writer was fixed, a
tick that extended the last line could fuse onto the line before it. Splitting
those apart on the way in was already done — but a fused line holds the line
before it *and* the rewritten one, and the rewritten one is the tail the next
tick tried to extend, found unreadable, and appended instead. So the same tick
sat on two lines and was read twice:

    1793401350 movie-1765072 5 | 1793450449 movie-1283515 1
                                 1793450449 movie-1283515 1 | 1793460753 …

A time and a title identify a tick — the writer extends a line rather than
adding a second one for the same second and the same title — so two of them are
one thing seen twice, and the longer is the one written last. Only ever within
one device's log: two machines cannot write the same second about the same
title, and if they somehow did, that would be two facts rather than one.

## 0.1.69

**Home went back one page.**

On the page that comes up once something is playing, "⌂ home — back to the
menu" called the same private `back` the esc key uses — which takes one screen
off the stack with `Laev.Nav.pop/0` and runs it, exactly what esc does two lines
below it in the same `case`. So from a play
reached through search → results, "home" landed on the results. Quit worked,
esc worked, and home was a second esc wearing a house.

It calls `main_menu/0` now, which clears the stack itself — that is what makes
one call enough from however deep the page was reached, rather than arriving
home with a play still underneath it for the next esc to walk back into.

## 0.1.68

**Languages are picked from a list now, not typed.**

Settings → Audio language and Subtitle language open the same picker everything
else in laev uses, with the current one under the cursor and the rest by name:
*Japanese (ja)*, not a field waiting for a code. The rows read "English" rather
than "en", and subtitles open on "Off — no subtitles", which is the one choice
there that is not a language.

The list is built from the alias table the ranking already reads, so a menu
cannot come to offer a language laev would not recognise — the thing that makes
a typed code worse than it looks: a wrong one ranks nothing and says nothing
about why. `normalise_lang/1`, which rescues "French", "fre", "fra" and "FR"
into one code, exists mostly for a question that should not have been asked.

**And one the picker found: Norwegian was not a language laev could choose.**
`normalise_lang/1` read `"no"` as a way of saying off — before it read it as a
code — so picking Norwegian saved `"no"` and the setting read back as English.
The same function reads the languages off releases and media tracks, so this
cost more than a setting: **every Norwegian audio track ranked as a language
laev had never heard of.** `"no"` is Norwegian now; off is "off", "none" or
empty, and the subtitle picker offers it outright.

One thing to know if you set it by hand: a config that literally says
`LAEV_SUBS=no` meant off before and means Norwegian now.

## 0.1.67

**"34 you're watching", and the page it opened had 18 rows.**

The home row's number and the Watchlist's own sections were the same question
asked twice, and answered twice. The page classified each row as it built it,
from the show itself. The menu had a rule of its own — and that rule knew
nothing about an anime with every episode watched, and read a show's seasons
from `Laev.Seasons`' cache, which is only written when a page renders. On a
machine where the Watchlist had never been opened, every show on it counted as
something still to watch.

Measured on this account: the menu said **33 behind, 22 caught up**; the page
said **19 and 36**. Of the fourteen it got wrong, eight were anime watched to
the end and six were shows.

There is one rule now — `caught_up_on_show?/2`, which the page's own note
already computed — and `tally/0` asks `section_of/1`'s three questions in
`section_of/1`'s order, so a show you put down counts as on hold on both
screens rather than moving between the two counts. Both now read **19 / 36 /
33** on the account above.

The menu uses the cards laev already has and asks for none it hasn't: a number
on the home screen is not worth making somebody wait for, and a title laev
knows nothing about counts as one you are in the middle of — which is what it
already did, and is the honest answer for it.

Worth saying plainly: the tally was the *slower* of the two (1,638 ms against
347 ms), so this bought correctness and lost nothing.

## 0.1.66

**Half a film watched on a phone came back to nothing.**

The first half of *Beware Boiuna* on a phone, in a player that reports nothing,
then finished on the computer by seeking to where it stopped — which is the
ordinary way that split happens. The hours counted the measured half and threw
the other away.

And on a cliff, which is the part worth saying: a second under half the runtime
counted the *whole* film, a second over counted only what laev had measured.
Resuming at the midpoint of a ninety-minute film was the difference between
ninety minutes and forty-five.

A finished film now counts its runtime when the playhead covered it — what was
watched here plus what it was moved past — with the difference landing in the
off-laev half of the figures, where the page says plainly it was not measured.

Two things keep that from becoming a licence to invent hours. The skip has to
be large enough to be a resume (a tenth of the runtime), because a minute
jumped over the credits is not part of a film watched anywhere, and reading it
as one would add a few minutes to every film anybody ever finished. And the two
together have to span 85% of it, which is what `Laev.Position.watched?/2` has
always meant by "all of it".

What this cannot tell apart: a film picked up from where a phone left off, and
one whose first half was skipped and never watched at all. They are the same
seek, from laev's side. The assumption goes to the first because it is the
ordinary case — and it is shown as assumed rather than measured.

A `--start=` resume is not affected either way: mpv begins *at* that position,
so laev's own resumes never counted as skipping anything.

## 0.1.65

**A subscription that ran out said nothing, then failed fifty times.**

Real-Debrid answers for a lapsed account as readily as a paid one: same
endpoint, same shape, 200, `type` reading "free" and an expiry in the past. laev
read the status, called the subscription fine, and went on to collect a 403
from every unrestrict — which to the user is fifty broken releases rather than
one expired plan. The launch notice for exactly this already existed and never
fired, because nothing had decided the plan was over.

So the answer is read rather than its status: a plan can serve a file when
Real-Debrid says `premium` **and** its expiry is still ahead, which the day it
runs out is not. An answer with no expiry in it, or one laev cannot parse, is
*not* called expired — being unsure has never been a reason here to refuse to
play something.

And the menu asks, rather than only reporting what was already known.
`Laev.Account.warm/0` runs at boot, but it is a network call and the menu does
not wait for it, so on the launch that matters — the one after the plan ran out
overnight — there was nothing cached to say. It now waits up to two seconds for
an answer, as the update check already does.

One coupling is now held by a test rather than by hope: `Laev.Doctor` writes
the words ("not premium — …") and `Laev.Account` reads them to tell an expired
plan from an unreachable network. A reworded check would otherwise have turned
"your plan ran out" into "could not be checked", which laev deliberately does
not block on.

## 0.1.64

**A shelf of eighty titles read the whole account eighty times.**

`Laev.Shelf` says plainly what it means to do — "a shelf of eighty titles
should not read the tick log eighty times" — and caches the account-wide
answers in `Laev.SessionCache` to make sure of it. Then it builds its rows in
eight tasks, and `SessionCache` lives in the process dictionary, so every task
started with an empty one and read everything again.

roki measured it on a live account of 4,700 sessions and 14,000 position
files: **12.5 seconds, every time**, with `Laev.Stints.sessions/1` called once
per row, 159,676 file reads and 37 million JSON decodes — 30% of the whole
page in `Jason.Decoder.string/6`. Reproduced here on a smaller account (8,855
position files): **3,459 ms**.

Two halves, and neither works without the other:

* **What has been read travels.** `Laev.Scope`'s `async/1`, `async_stream/3`
  and `spawn/1` already carry the scope and the overrides into work that
  happens elsewhere; they carry this account's cached answers too now. The
  keys hold the scope tag they were cached under, so what travels cannot be
  read as another account's — the thing that once made a watchlist of
  twenty-seven titles report five.
* **The shelf reads before it fans out.** Whichever task asks first decides
  where an answer is read, so asking here, once, is what makes the first half
  worth anything.

**3,459 ms → 1,300 ms** on the account it was measured on, the same
eighty-eight rows. What remains is one pass each over the position files for
`measured_by_item/0` and `claimed_dates/0`, which is the next thing worth
measuring rather than guessing at.

## 0.1.63

**The Windows mpv can play for laev now, and still be told what it played.**

WSL2 runs laev as the Linux build and everything works — until the video is 4K
or HEVC, where WSLg has no decoder to spare. The player worth reaching for
there is the Windows mpv, which until now could play a film and teach laev
nothing from it: a play carries eight or so file paths, and to `mpv.exe`
`/home/you/.laev/positions/movie-863` is nonsense. Nothing errors, either —
nothing asks the player whether it loaded the script — so resume,
intro-skipping, remembered audio tracks and watch time would all have gone
quietly missing.

`Laev.WSL` translates them on the way out with `wslpath`, and only when both
halves are true: laev is inside WSL *and* the player is a Windows binary. A
Linux mpv under WSL wants the paths it was given.

What counts as a path is a leading `/` and nothing cleverer, so
`laev-key=movie-863`, `--start=1847` and `--hwdec=auto-safe` come through
untouched — and an option added later that carries one needs nothing doing
here.

Which mpv: `LAEV_MPV_BIN` when it is set, else the one on PATH, and under WSL
— failing both — the Windows `mpv.exe`. A Windows laptop often has mpv already
and no Linux copy at all, and "mpv is not installed" would be wrong there; it
is installed, on the other side of the same machine. `LAEV_MPV_BIN` is
unsynced, because a path to a Windows player means nothing anywhere but the
machine it was typed on.

## 0.1.62

**An anime you had watched every episode of stayed in the active Watchlist for
good.**

Reported as a Mac still being wrong after 0.1.60 — and it was not the Mac. Both
machines showed the same thing, and both were wrong: the active list claimed
**twenty-three** things to watch on a real account when there were **eighteen**.
The Mac's twenty-four was those twenty-three plus a film being watched on it
that had not synced yet.

There are two ways an anime gets finished here. ctrl-w on the whole entry
writes one mark, which `Laev.Position.anime_finished/0` reads and the Watchlist
honours — 335 of them on that account. Watching it *episode by episode* writes
a mark per episode and never that one. And the row builder said

```elixir
caught_up: false,   # an anime in progress has episodes waiting by definition
```

which is untrue of exactly the second way. So five anime with every episode
watched — 24/24, 24/24, 24/24, 12/12, 12/12, MyAnimeList still saying
"watching" — sat in the active list with nothing left to watch in them.

Nothing left to watch is "caught up" now, whatever the status says, and they
move to the section that means that. Not *finished*: that would mean writing a
mark, and pushing it, and telling MyAnimeList you had finished something —
from drawing a page. An anime whose episode count nobody knows stays active,
because without a total there is no telling whether anything is left and
guessing would hide something halfway through.

## 0.1.61

**Esc could not leave the featured pages.**

Reported by a user: on trending movies — and on shows, which is the same
function — esc did not go back. It redrew the page, however many times it was
pressed, and the only way out of laev was to play something and quit from
there.

`back/0` runs the screen it pops, and `featured_browse/1` registered *itself*
as the screen to come back to before it knew what had been picked:

```elixir
screen(fn -> featured_browse(type) end)       # the way back is this page
title = pick_featured(type, 1, []) || back()  # esc pops it and draws it again
```

The registration is there for a good reason — after a play, or a dead end in
the source search, you should come back to the list rather than to nothing —
but it has to happen once something *has* been picked. Three other pages
already did it that way; three did not, so the fix is three fixes:

* **the featured pages** (trending movies, trending shows), which is what was
  reported;
* **a search-results page** — `watch_by_name/1` registered `watch_title/1`,
  which calls it straight back, so esc on the results of `laev watch "…"` was
  the same loop by a longer route;
* **an IMDb id that resolves to a curated list**, which registered itself
  before opening the list.

Since the pattern has now gone wrong in three places out of six and the
symptom is an app you cannot leave, there is a test for it: no page may
register a way back from its own body, where esc will find it too — only from
inside the branch that has a title. It flags all three of the old shapes and
passes the new ones.

**One ordered stream of what a play is doing, for the terminal and for a web
app alike — and the terminal now starts checking releases while a slow site is
still answering.**

### Laev.Progress

Pressing play and waiting is four things in a row: finding releases, checking
which of them a provider can serve, preparing a stream the player can read,
and the first bytes. Every caller reconstructed those from different signals —
the terminal from its own prints, a web app from `Laev.Sources`' return,
`Laev.Providers`' notify, `Laev.Remux.await_ready/3`, and finally its own player —
so no two callers could describe the same slow play in the same words, nor say
*which* part was slow.

The parts that know report it now. `Laev.Progress.new/1` takes a pid (events
arrive as `{:laev_progress, event}`) or a function, and every event is one
shape: `:event`, `:at_ms` since the play started, and what that event knows.

    %{event: :stage,   at_ms: 0,    stage: :searching, indexers: 4}
    %{event: :found,   at_ms: 812,  releases: 8, late: 2}
    %{event: :stage,   at_ms: 820,  stage: :checking, of: 8}
    %{event: :checked, at_ms: 2310, hash: "…", result: :ok, total_ms: 1490,
                       steps: %{add: 641, info: 85, links: 700}}
    %{event: :stage,   at_ms: 2320, stage: :preparing, how: :copy}
    %{event: :ready,   at_ms: 3380, seconds: 8.0, segments: 2}
    %{event: :stage,   at_ms: 3390, stage: :playing}

One shape rather than six tuples, because a caller drawing a card matches once
and reads the rest — and because an event laev learns later does not then break
a caller matching on the ones it knows. `nil` is a valid progress and does
nothing, so the code that reports does not have to know whether anybody is
listening, and a sink that raises is the watcher's problem rather than the
play's.

`Laev.Sources.search/2` and `anime_episode_search/3` take `progress:` and
report the searching stage and what it came to, stragglers included.
`Laev.Providers.probe_sources/2` reports the checking stage and every release
in it, carrying the per-step timings from 0.1.59. `Laev.Playback.browser_source/3`
and `ready/4` report preparing and ready — with `how:` from
`Laev.Remux.how/1`, which is the difference between a stream ready in a second
(`:copy`) and one that takes as long as the machine takes (`:reencode`), and
`Laev.Remux.in_hand/1` saying how much film there is.

### The line

`Laev.Progress.Line` folds that stream into one sentence:

    searching 0.8s · 8 releases · checked 8 in 1.5s (3 unplayable) · preparing (copy) 1.0s · ▶

A pure fold — no terminal, no clock of its own — so a page wanting the same
figures in a loading card reads them off the same struct. A stage that never
happened is absent rather than reported as instant: a release already in the
account needs no preparing, and "preparing 0.0s" would be a small lie about a
real play. The terminal says the line before the player opens; `LAEV_PROGRESS=on`
prints every event as it arrives instead.

### The terminal starts sooner

With the stream to explain it, laev's own anime search now answers as soon as
the quick sites have (1.5 s) and takes the slow ones as they arrive —
`probe_and_pick/5` folds late arrivals into the list before it chooses its next
page, so starting sooner costs nothing in sources. Measured on *Frieren*
episode 3 with a Kitsu id: **1,516 ms and a full page of 40 releases**, against
waiting for the slowest site.

And when the quick sites found *nothing*, it waits instead — measured without a
Kitsu id, where Torrentio contributes nothing and all three text queries were
still running at the window. Answering early with an empty list would have
ended the play with the releases a second away.

## 0.1.60

**The same Watchlist was a different length on every machine, and a local cache
decided which rows existed.**

A Mac showed a shorter Watchlist than the laptop beside it and the web app,
which agreed with each other. Nothing was wrong with sync: all eleven
collections were identical. What differed was `anime-map.json`, the community
cross-id list that says which TMDB title a MyAnimeList entry is.

That file is a cache — local, per machine, not synced — and until now **the
stats page was the only thing in laev that ever fetched it**. The Watchlist
resolved every anime through it, and when it could not, the row was dropped
*silently*. So on a machine where stats had never been opened there was no map
at all, and every anime disappeared from the Watchlist without a word.

Measured on a real account, with the map moved aside: **48 rows and no anime,
against 84 rows and 36 anime** with it. That is the whole of the reported
symptom.

Three things, because any one of them alone leaves the list a matter of what
each machine happens to have cached:

* **A row no longer depends on the map.** The title, the progress and the
  status all come from the anime list, which *is* synced; only the poster, the
  year and the TMDB title behind the row come from the map. So an anime it
  cannot place is drawn from what is known rather than left out. An anime
  nothing is known about but its id — marks against it and no answer from
  MyAnimeList — gets a row too, because marks mean somebody is watching it.
* **The Watchlist keeps the map current**, in the background, when it is
  missing or a month old: at most once an hour per node, never while a page is
  drawing, and `config :laev, refresh_anime_map: false` for a host that would
  rather do it itself.
* **A row that cannot be built says so.** `gather/3` dropped two kinds of
  failure without a word: a build that outlived its twenty seconds, and — worse
  — one that *raised*, which took the whole page down with it, since the tasks
  are linked. A raise is now caught where it happens, both are counted, and the
  page says "2 titles could not be read — the list is short by that many".

### Picking a season crashed the app, and had done for six weeks.**

Choosing any entry from the anime season list took laev down:

```
Kernel pid terminated (application_controller)
  {application_start_failure,laev,{bad_return,{{Laev.Application,start,[normal,[]]},
    {EXIT,{function_clause,[{Access,get,[{nil,%{title: "Tensei Shitara Ken Deshita 2nd Season", …}},:mal_id,nil]}
```

`pick/7` returns the item you chose — until it is given keys to expect, when it
returns `{key, item}` instead, with a nil key for plain enter. On 2026-10-24
`ctrl-w` was added to the anime entry picker and the clause reading its answer
was left as it was, from when a bare item was all it could return. So enter
handed `{nil, entry}` to code that asked it for `[:mal_id]`, and `Access.get/3`
has no clause for a tuple.

Every anime with more than one entry on Kitsu or AniList, which is most of them
— *Reincarnated as a Sword* has two, *Frieren* six. What hid it for six weeks is
that resuming an episode never opens that picker: it re-matches the entry it
stored, so the crash needed somebody to start a show from the beginning.

**The Completed menu had the same bug**, found by the test written for the
first: enter on a row called `watch_again({nil, row})`, which has no clause for
a tuple either. Beside it sat a `:more ->` clause from before the shape changed,
which could never have matched.

So there is a test that reads `cli.ex` and fails if any picker given expect keys
binds its answer to a plain variable and then uses it as though it were an item.
It allows what is deliberate — `nil ->` for esc, and a clause that ignores what
it matched, which is how the stats list says enter does nothing on a row. It is
an unusual test to write, and it caught a live second instance within a minute
of being written.

### `laev update` with nothing to update

It printed "already up to date — nothing to do" and left you at a shell prompt.
Nobody types `laev update` in order to arrive back at a prompt — the hand-off
after a real update has always known that — so with nothing to install it now
starts laev. Piped or scripted it still reports the JSON and opens nothing,
which is what a script asked for.

## 0.1.59

**A search waited for its slowest site, a probe's answer could sit unnoticed
for two and a half seconds, and laev was taking its host's logger with it.**

### A winner had to wait for the clock

`Laev.Hedge.run/3` races probes, starting another beside the first when it is
slow. It waited with `Task.yield_many(flight, delay)`, which returns early only
when *every* probe in flight has answered — so once a companion was in the air,
the release that was going to play was noticed at the next 2.5-second boundary
rather than when it answered. roki measured it over 73 plays: half a second at
p75, 1.2 s at p90, 2.4 s at worst, on every play that hedged.

The race waits on messages now, so a winner ends it the instant it answers and
a companion still starts exactly `delay_ms` after the launch before it. A
failure frees its slot at once instead of waiting out a window meant for a
probe that is no longer running. With the old loop the test for this comes in
at 601 ms; it is now ~300 ms, which is the companion's launch and nothing else.

Two things worth knowing about the shape of that:

* Each probe reports under a tag belonging to its own race, and the race waits
  for that and nothing else. The process it waits in is the caller's, which has
  its own tasks in flight — laev fetches subtitles beside the probing — and a
  receive on a bare `{ref, result}` would have swallowed their replies.
* The pick can differ in one window: where a companion succeeds while a
  better-ranked probe is still running, the companion now wins rather than
  being beaten by a leader that answers a moment later. That is the trade the
  module already documented — a good answer now against a marginally better one
  later — applied as soon as there is an answer rather than at the next tick.

### A remux was waiting for thirty seconds of film to start playing twelve

`-hls_time 4` asks for four-second segments, and a segment can only begin at a
keyframe — but nothing told the encoder to lay one down every four seconds, so
it used its own interval. libx264's default is 250 frames, which on a 24fps
source is a **ten-second** segment. `ready?(:fast)` then waited for three of
them: thirty seconds of film before a browser was allowed to start, for a rule
that was written to mean twelve.

Measured on a 1080p re-encode of the same file, same encoder, nothing else
changed:

| | segment length | playable after |
| --- | --- | --- |
| before | 10.4 s | 9.85 s |
| keyframes forced to 4 s | 4.0 s | 4.07 s |
| …and readiness in seconds of film | 4.0 s | 2.85 s |

And on the hardware encoder this machine actually picks: 3.09 s → 0.99 s.

Two changes, and they belong together:

* the re-encode asks for a keyframe every four seconds —
  `-force_key_frames expr:gte(t,n_forced*4)`, by time rather than frame count
  so it holds at any frame rate, and through ffmpeg rather than an encoder flag
  so it holds for the hardware encoders too. A stream copy is not asked, since
  it cannot insert one. Four-second GOPs at 6 Mbit/s are ordinary for
  streaming;
* **readiness is seconds of film, not a number of files.** Counting segments
  only measures film if a segment is a known length, which is exactly what was
  not true. Eight seconds in hand — two of the new segments, or one of whatever
  a copy produced, since a copy runs tens of times faster than playback and is
  never what runs out.

`-hls_init_time`, which was suggested for this, turns out to buy nothing once
the keyframes are forced: the forced ones override it, and the measurement
shows no difference at all.

### A probe says where its six seconds went

`Laev.Providers.probe_sources/2` takes `timings: true` and reports each checked
release as `{:timings, index, source, %{total_ms:, steps:, reused:}}` before its
result. `steps` is the provider calls that were actually made — `add`, `info`,
`select`, `links`, `unrestrict` — each in milliseconds, or `cached` alone when
laev had the link already and asked the provider nothing.

Off unless asked for, because a notify is a function somebody else wrote and a
message shape it has never seen is a crash in their code rather than a feature.

### A list that cannot hold the dub says so

`strict_audio:` kept every release whose tracks had not been read — right for
films, where untagged means English and throwing away the unexamined would
leave nothing to examine, and wrong for anime, where untagged is positively the
Japanese original. So a caller looking for a dub was handed the original as a
maybe, probed it, and went round again: one traced play spent **40 seconds and
16 probes** on releases that could not have been the dub.

It drops them now (`maybe_audio_in?/2` rather than "not known to be wrong"), so
the list comes back empty at once and a caller can fall back to the original
instead of paging for something that is not there. Films keep the old,
permissive reading — the difference between the two is the whole point of
`audio_claims/2`.

### The release that just played is worth asking again

`reuse_pack/2` asked the provider about the last release only when it was a
*pack*, so replaying the episode you had just watched searched and probed from
scratch — the release that had played that very episode was passed over.
`Laev.Episodes.reusable?/2` now says yes to a pack (it may hold the episode) or
to a single release that names *this* episode, asked of the name so that
passing over a single release of some other episode costs nothing. What comes
back is still checked against the episode wanted, so a name that merely
mentions the number cannot become a wrong play.

### A search answers when the quick sites have, not when the slow one does

A search was as slow as its slowest indexer. Measured on roki's server: for a
title Nyaa was slow on, "found" came **17.1 s** after Play while everything
after the search took 2.5 s — the search was 85% of the wait, and the releases
that would have played were in hand after one second. 0.1.58's retry is part of
that number: a Nyaa 504 takes eight to sixteen seconds to arrive, the
per-attempt window is nine, so the first attempt times out and the second is
waited for too. A retry is only worth having if it cannot hold the first
answer.

`search/2` and `anime_episode_search/3` now take `early_ms:` — answer with
whatever has arrived by then — and `on_late:`, which receives what the slower
sites send afterwards, refined exactly as the early releases were and with
anything the caller already has left out. Live, on *Frieren*: 1,683 ms and 25
releases waiting for everything; **702 ms and 8 releases** with a 700 ms
window, `late: 2`, and ten more arriving after. Without `on_late` the
stragglers are simply not waited for — their requests are in flight, so the
next search finds the answers cached.

The anime search is one round of four indexers now (Torrentio by Kitsu id and
the three text queries) rather than a task beside a three-way merge, because
the only question that matters here is which of them has answered yet. Two
consequences:

* the `:episode | :series | :mixed` scope is read off the releases themselves
  rather than from which query found them — the same answer, and one that
  survives a late arrival;
* every release reaching a caller, early or late, has been through the same
  episode and season tests and the same ranking.

The terminal still waits for everything, deliberately: without somewhere to put
"3 of 8, Nyaa still answering" it would be trading sources for speed with
nobody told. That display is the next task.

Also fixed on the way: an indexer that *raises* used to take the whole search
down with it, because its task is linked to whoever is collecting. A malformed
feed is that site failing now, like any other failure.

### A caller's budget reaches the anime search

`search/2` has always taken `backend_timeout:` and `collect/3` has always
honoured it, but `anime_episode_search/3` never passed it on — so a caller
asking for six seconds got however long Nyaa felt like, which roki measured at
17.1 s and 30.0 s on two titles. It takes the option now, hands it to all three
text queries, and bounds the Torrentio call beside them, since a budget that
did not cover it would mean nothing.

Related: nothing found while indexers are *still answering* is no longer
reported as `{:error, :no_sources}`. A caller that set a deadline is going to
ask again, so what is in hand comes back with the straggler count and anything
that failed — the same distinction 0.1.58 drew between an empty shelf and a
site that did not answer.

### Could this release carry the dub?

`Laev.Sources.maybe_audio_in?/2` is public: `true` when the audio is known to
carry a language, `false` when it is known not to — a file that has been opened
is not overruled by its own name — and otherwise whether the name leaves it
open ("[English Dub]", "Dual-Audio", "MULTi", "ENG.ITA.JAP"). An untagged anime
release is the Japanese original, so for a dub that is `false`, which is the
useful part: it is what tells a caller that probing more of the same list cannot
find one. roki was carrying a copy of laev's own regexes to work that out.

### laev was taking its host's logger with it

`Laev.Log.install/0` removes every log handler there is and every primary
filter. That is right for the terminal app — a stray line scrolls a picker out
from under the cursor, and a crashing filter writes straight down file
descriptor 2 past anything laev can install — and wrong for everybody else.
laev's application callback did it unconditionally, so a Phoenix application
with laev among its dependencies lost its `:default` handler at boot, got back
the one OTP installs with `filter_default: :stop`, and from then on logged only
supervisor reports: no request log, no `Logger.info` of its own. Elixir's
translation of OTP crash reports went with the filters. It took weeks to
notice, because the symptom is silence — a LiveView crash on mount went
unrecorded for a month.

laev now takes the logger over only when laev *is* the program:

* the standalone binary, which laev's application module could already
  recognise;
* its own escript, which the VM records as `-escript main laev_escript` —
  measured from the built binary rather than assumed. Another program's escript
  is somebody else's terminal, so the name has to be laev's.

`config :laev, quiet_logger: true | false` settles it either way: a host that
wants laev's quiet file handler can ask for it, and one laev has judged wrongly
can refuse. Verified from both sides with a throwaway application that depends
on laev — its handlers, its filters and its own log lines all survive, and with
the setting forced on they vanish exactly as they used to.

Also: compiling laev as a dependency no longer warns twice about `Burrito.Util`
being absent. It is an optional dependency and meant to be missing there; it is
reached through `apply/3` now, which is what that costs.

## 0.1.58

**One refusal from a tracker should not lose a search, or be reported as an
empty one.**

Nyaa answers 504 from some hosts — roughly half the time from one server,
taking eight to sixteen seconds to do it. Two of the three queries an anime
episode search makes go to Nyaa, and the request was built with
`retry: false`, so one refusal left Torrentio alone. For a show Torrentio has
not got, that reached the user as **"no sources found"**: a tracker being down,
reported as an episode not existing.

* **An indexer request asks again.** One retry on a transient status, for Nyaa
  and for apibay, which had the same `retry: false`.
* **The retry fits inside the wait.** Every indexer runs as a task that is
  given up on after 25 seconds, so a retry that outlives that would be spent
  on a request nobody is listening for any more. Both per-attempt windows are
  shorter than the single 15-second try they replace — 2 × 9 s + 0.5 for Nyaa,
  2 × 11 s + 0.5 for apibay — which is the right trade, since both sites answer
  in well under a second when they answer at all, while a Nyaa failure takes
  eight to sixteen seconds to arrive. `Laev.Sources.request_budget/0` states
  the numbers and a test does the arithmetic, because a retry that cannot
  finish is worse than none.
* **Nothing found while a site failed is now reported as that failure**, not as
  an empty result. Every indexer answering with nothing is still `{:ok, []}` —
  nobody having a film is a real answer, and only a site failing to give one
  turns it into an error. `both_torrentios/1` has always worked this way with
  its own two answers; this is the same rule for the indexers around it. One
  consequence worth naming: `Laev.Quality` kept a comment saying an indexer
  that did not answer must not be cached as "no sources" for six hours, and
  that is finally true — the empty-with-a-failure case used to slip past it as
  a success and get written.
* **A site that did not answer is said out loud.** `search/2` and
  `anime_episode_search/3` take `report: true` and hand back which ones failed,
  Torrentio included, and the terminal prints one faint line above the results
  — "nyaa answered 504 — showing what the rest had". A short list of sources is
  worth explaining. Without the option the shape is the same two-element
  `{:ok, releases}` every caller already matches on.
* **A hung indexer no longer takes the search down.** Without a deadline the
  collection used `Task.await_many/2`, which *raises* when its time is up, and
  that exit propagated out of the search. It is one unanswered indexer reported
  as a failure now, with whatever the others gave.

Not reproduced here: Nyaa answered 200 eight times out of eight from this
machine, in 0.25–1.05 s. So this does not claim to fix that server's 504s — it
makes one of them survivable, and makes the rest of the search say what
happened.

## 0.1.57

**Four from roki, and the first of them was losing watch history.**

### A half-written file could become the newest truth

One account lost **48 position marks** between October and November: single
episodes inside finished series, films that had been rated and dated. Each was
a file read while a pull was rewriting it.

`File.write/2` truncates and then fills, so there is a moment when the file is
empty — and nothing stopped two syncs of one scope running at once. The second
read `""` where a `"seen"` was, decided it had changed, stamped it with a fresh
time and pushed it. Newest wins, so every device agreed that a watched episode
was unwatched.

Three guards, each enough on its own for the common case:

* **`Laev.Atomic`** writes to a temporary file beside the real one and renames
  it over, which is atomic on every filesystem laev runs on: a reader sees the
  old contents or the new ones, never nothing. Every single-value write in
  `Laev.Sync` and `Laev.Position` goes through it. (The day log stays an
  append, which was already safe.)
* **An empty value is unknown, not a change.** A position, a hold, a played
  line is never legitimately empty, so an empty one is a file caught mid-write
  and the honest reading is "I don't know". And where two records meet, the one
  that says something beats the one that says nothing whatever the clock says
  — the rule the anime records already had.
* **`Laev.Sync.alone/1`** serialises per scope, keyed by the scope's directory
  so two users on one server do not wait on each other. Re-entrant, because
  `Laev.Shelf.rows/1` pushes while it renders and that can happen inside a
  sync. A lock that cannot be taken runs anyway: being slow beats being silent.

### Putting an anime on hold is not watching it

A status change made an anime look like the most recent thing you had seen.
Both halves moved the date: `Laev.Anime.set_status/2` stamped `now`, and
MyAnimeList bumps `updated_at` on *any* change to an entry, which the next
import brought back.

`set_status/2` leaves the date alone now, and an import takes MAL's timestamp
only when the episode count has gone up — `Laev.Anime.touched_at/2`, which is
the one change that means watching. A first import, or a list that does not say
how many episodes are watched, still takes MAL's date: somebody watching on
MyAnimeList's own site is exactly the case that must keep working.

### A second season numbered like a first played the first one's episodes

*Cyberpunk: Edgerunners 2* is TMDB season 2 and MyAnimeList 61990, and both
number its episodes 1..10. Asked for episode 3, laev refused every file named
"S02E03" as some other episode and accepted "S01E03" — so what played, for ten
episodes, was season 1.

The rule read a season without knowing which of the two numberings the file had
used. For anime there are two: the entry's own, which is what MyAnimeList
counts and what the caller asks for, and TMDB's. `Laev.Episodes.season_ok?/3`
now reads the season together with the number:

* the file used **TMDB's** number, so it carries TMDB's season and they go
  together — the ordinary case, and the one that was backwards;
* the file used the **entry's own** number while TMDB counts differently, which
  means TMDB merged the cours: a file saying season 1 is naming that merged
  season, whose episode 3 belongs to the first cour;
* **nothing to compare with** — laev's own anime path sets no TMDB number at
  all — the entry's own numbering, held to the entry's own season when it is
  known. This case used to demand "any season but the first", which refused
  every "S01E03" there is: the normal streaming-rip naming of a first season
  was being thrown away before anyone saw it.

A pack holding more than one season is now also given the season when the
numberings agree, so it gives up *this* season's episode 3 rather than the
first file it finds numbered 3.

On the search side, the season a sequel claims was read only from "Season N"
and "Nth Season", so "Cyberpunk: Edgerunners 2" came out as season 1 and every
S02 release was dropped before ranking. `Laev.Sources.season_hint/1` now reads
a trailing "2" or "II" as well — capped at 9, because *Area 88* is a name and
not an eighty-eighth season — and a release is matched against it by every form
it might use: "S02E03", a bare "S02", "Season 2", "2nd Season", a range like
"[S01-02]" (kept, and the file picked out of it by season), and a roman numeral
carried over from the title. That last one is not a nicety: of the season-4
*Overlord* packs on nyaa exactly one is named "S04" and the rest are "Overlord
IV", so reading only the S-forms would have thrown all of them away.

A pack that names no season at all is dropped when a later season is wanted —
it is no evidence of holding that season, and the cost of keeping it is silent,
since every season's files are numbered from one. And if holding releases to a
season would leave nothing at all, the season is what gets dropped instead: a
guess must not turn a found episode into "no sources".

### An untagged anime release is not an English one

An account with `LAEV_LANG=en`, asking for the dub, played *Overgeared* S01E06
in Japanese. Of the 39 releases for that episode eight said their audio in the
name — `[English Dub]`, `Dual-Audio`, `MULTi`, `ENG.ITA.JAP` — and not one of
them could outrank the release that said nothing, so resolution and seeders
decided.

Ranking read every untagged release as English. For a film on these indexers
that is true. For anime it is the opposite: an untagged release is the Japanese
original with subtitles, so "says nothing" was being scored as "says English",
an `[English Dub]` release had nothing to beat, and with English preferred
there was no language boost at all to tell them apart.

Anime is now its own case. The audio is read from the file's own tracks, then
the indexer's list, then the name, and scored against what was asked for:

* exactly the language wanted — a dub, or the original to somebody who wants
  the original — takes the top boost;
* the language wanted among others (dual-audio, multi) comes below that, and
  both still outrank any resolution: somebody who asked for the dub wants the
  dub, not the sharpest file without it;
* the original when something else was wanted is not wrong, just not the dub —
  neutral, or half a tier up when its subtitles have been read and are the ones
  wanted;
* a third language on its own sinks, as it does for a film.

`LAEV_LANG=ja` is the mirror of this and now works properly: an untagged
release *is* the original, so it ranks first instead of being read as English,
and a dub-only release sinks.

The mark saying a release is anime travels on the release itself — nyaa is an
anime tracker, and Torrentio's anime paths are keyed by a Kitsu id — so it
reaches ranking, the picker and the post-probe ordering without a caller having
to carry it. `rank/2` and `rank_playable/2` also take `anime: true` for a
caller holding releases from somewhere else.

Two things the release-name reading got wrong on the way, films included:
`Dual-Audio`, `DUAL` and `MULTi` were read but `DualAudio` was not, and
`Multi-Subs` — which says the audio is *one* language — was read as multi
audio, so for anyone who had set a language a subtitled release ranked as
though it held a dub.

## 0.1.56

**A French subtitle is not Japanese.**

Reported against 0.1.55: a short Latin-1 file came out as mojibake, because the
new encoding guess read it as Shift-JIS. `À bientôt` is
`C0 20 62 69 65 6E 74 F4 74` — 0xC0 is a half-width katakana single there, and
`F4 74` is a valid lead/trail pair — so the structural walk agreed with cp932
and cp932 won before the single-byte pages were considered at all. The file
rendered as `ﾀ bient`.

Two things were wrong with the walk, and both are fixed:

* **Half-width katakana alone is not evidence of Japanese.** Only double-byte
  sequences count towards an encoding fitting now; a Western accent that lands
  in 0xA1–0xDF no longer looks like kana. Real subtitles are double-byte kana
  and kanji.
* **A page that is mostly ASCII with scattered accents is read as Western
  before the walk runs at all** — fewer than a third high bytes and no run of
  three. Not "no two adjacent": `Grüße` puts ü next to ß, and that pair parses
  happily as GBK. CJK text is four fifths high bytes, in runs as long as the
  words.

Checked against French, German, Spanish, Portuguese and Icelandic lines, which
all read as Latin-1 (and Windows-1252 where a 0x80–0x9F byte says so), while
the Shift-JIS, EUC-JP, GBK and Windows-1251 fixtures still detect as
themselves — including `世界` on its own, two kanji and nothing else.

## 0.1.55

**A dozen tasks' worth: the library surfaces roki had rewritten, two wrong
numbers in the stats, subtitles that were mojibake, and a browser path that
stopped burning seven cores to watch a 4K film.**

### Playing

**Browser playback copies the video instead of re-encoding it.** Re-encoding
HEVC or AV1 with libx264 takes five to seven cores and a 4K file never keeps
up. Pass `caps:` to `Laev.Remux.start/3` — what the player decodes — and the
`direct` package copies the video as it is into a fragmented MP4 that plays
while it is written, which is also the only way HEVC reaches Safari over HLS.
It decides for itself and answers `:skip` when the codec is not one those caps
decode, so anything else falls through to the segmented path exactly as before.
`Laev.Remux.kind/1` says which kind is on disk, since the two are laid out
differently under the same id, and `direct` is an *optional* dependency: the
terminal plays through mpv, which decodes everything itself.

**One MyAnimeList client, not two.** `Laev.MAL` keeps every function it had and
the protocol half of it is now the `myanimelist` package's — PKCE, the token
refresh, the update spelling MAL's own responses do not use. Tokens stay in the
same `mal.json`, so a login made before this still works.

**One copy of the search rules.** `Laev.Search` holds what was private to the
terminal's search: `parse/1` (title, year, IMDb id), `variants/1` for the
spellings TMDB will not cross-match, `canonical/1`, `rank/3`.

**The hedged race is its own function.** `Laev.Hedge.run/3` races any ranked
list of candidates — another started beside a slow one after `delay_ms`,
`max_parallel` at once, best-ranked answer wins — and says which candidates it
never asked, so a caller can offer them. `resolve_best/2` is written on it.

**Ratings in half steps.** TMDB has always stored them; the picker only offered
whole numbers, so a film better than a seven and not an eight had to be rounded.
MyAnimeList keeps whole numbers, because that is what it stores.

**Esc goes one step out**, not home, from every screen — the screens are a
stack now (`Laev.Nav`) — and the player's menu can get back to the list a title
was picked from: the search results, Saved, the Watchlist.

**A remux worker whose ffmpeg died gives its id back** instead of holding it
for two hours while serving a playlist that will never grow, and a conversion
with no playable playlist after two minutes is stopped as stuck rather than
waited out as idle.

### Reading a subtitle file

**Subtitles in Japanese, Russian and Chinese are readable.**

A subtitle file carries no declaration of its encoding, and laev read anything
that was not valid UTF-8 as Latin-1 — right for the French and other Western
European releases it was written for, and mojibake for every Shift-JIS anime
release, Windows-1251 Russian fansub and GBK Chinese one. It did not fail
either: it produced a wall of `ã‚ã‚Š` that looks like a laev bug.

`Laev.Encoding` works the encoding out from the bytes, in order of how much the
evidence is worth:

1. A byte-order mark — UTF-8, UTF-16 either way round.
2. UTF-16 with no mark, from the NULs every second byte that ASCII in UTF-16 is
   full of (which is what Windows subtitle tools write).
3. Valid UTF-8, which is nearly everything.
4. A multi-byte code page whose structure the high bytes actually fit —
   Shift-JIS, EUC-JP, GBK. One byte out of place rules one out.
5. A single-byte code page, from how the high bytes sit: Cyrillic words are
   runs of them, a French accent sits alone between ASCII.

Where more than one fits — Shift-JIS allows a trail byte almost anywhere, so a
file of `0xA1..0xFE` pairs parses as all three — the rows decide. Shift-JIS
keeps kana and most kanji in `0x81..0x9F`, which EUC-JP does not use for leads
and GBK rarely reaches; EUC-JP and GBK are separated by the kana rows `0xA4`
and `0xA5`, which Chinese has no use for.

Decoding UTF-8, UTF-16 and Latin-1 is OTP's. The code pages need mapping tables
OTP hasn't got, so laev shells out to `iconv` — the way it shells out to mpv and
ffmpeg, with no NIF to compile and nothing to configure. Without it (or if it
refuses the bytes) the result is the Latin-1 reading, exactly as before, and
`laev doctor` now lists `iconv` among the optional binaries so a missing one is
visible rather than silent.

### Numbers that were wrong

**A runtime laev could not look up is no longer remembered as "no runtime".**

`runtimes.json` stored a failed lookup and a real answer the same way, as
`"unknown"`, and kept it for good. So one run without a TMDB key — or on a
train, or during a TMDB outage — taught the cache that every film it touched
was zero seconds long, and every later run agreed: an account's 6,940 hours
read as 2,500.

The three cases are now told apart:

* **An answer.** TMDB replied and lists no runtime, or has nothing at all under
  that id (a 404). Remembered, but **dated**, so a title whose runtime is
  filled in later is asked about again after a month rather than counted as
  nothing forever.
* **A failure to ask.** `:no_tmdb_key`, a 401 from a bad key, a 429, a 500, a
  timeout, a refused connection, or MyAnimeList not answering. **Never written
  down** — a failure of this machine's is not a fact about the film. It is used
  for the run and forgotten, so the next run asks again.
* **A number.** Unchanged.

`Laev.Stats.all_time/0` now also returns `unmeasurable:` (how many titles this
run could not ask about) and `tmdb:` (whether a key is configured), and `laev
stats` says so out loud rather than presenting a short total as the answer —
the totals are short by whatever those titles run to, and nothing was written
down as zero.

**Caches this bug already spoiled heal themselves.** A bare `"unknown"` is what
older laevs wrote for failures and answers alike, so it is no longer believed:
it is dropped on load and looked up again. A dated one keeps the date it was
learned on — writing the cache does not refresh it, or the month would never
come round.

For `roki`: `heal_runtimes/0` and refusing to build without a TMDB key are no
longer needed.

## 0.1.54

**Why the tick log had days of nothing in it, and why the day log had too much.**

A second report from the same library user: the tick log was missing five
consecutive days that the day log beside it had, and a 30-minute film left no
trace at all. Four separate things, and the one the report was surest about was
not the one causing the hole.

### Every mpv play was missing from the tick log

The two logs are written from different places, and only one of them survives
laev closing. The mpv script writes the position, the played file and the day
log *itself* — deliberately, so that a film survives laev exiting, mpv being
killed or the machine losing power. The tick log was written only by laev's own
side, from `Position.record/2`, which an mpv play never reaches: laev launches
the player and goes.

So the days with plays and no ticks are mpv days, and the plays with ticks were
the browser and VLC paths all along. The script now writes ticks too, a minute
at a time (a tick is a stretch of watching, not a five-second sample), flushed
when playback ends — `laev-ticks` and `laev-key` passed beside the day log. The
Lua tests run the real script under an interpreter and check that the ticks add
up to what the day log says.

### Resuming a film logged its earlier sessions again, onto today

`load_played` assigned `logged` before the `local logged` was declared, which
in Lua writes a *global* of that name while the functions that read it see the
local. It therefore stayed 0 for every resume, with `watched` already loaded
from the played file, so the first save wrote **the whole of a film's earlier
sessions to today**. Forty minutes watched last night, resumed tonight, counted
again tonight. Both counters are now declared above everything that assigns
them and reset from what was loaded.

### Extending a line in an unterminated file glued two of them

`open_tail/1` computed the last line's offset as `size - byte_size(last) - 1`,
where the `- 1` is the newline after it. That is only right for a file that
ends in one. For a file that doesn't — what sync wrote back before 0.1.53, or
what a process killed mid-write leaves — it pointed one byte early, at the
newline ending the *previous* line, and the truncate-and-rewrite then merged
the two:

    1793960473 tv-289517-s1e8 3511793960669 movie-1657630 4

This is where laev made those lines itself, rather than inheriting them from
sync. The start of the last line is now found rather than computed, and the
rewrite leaves the file terminated. The mpv script also writes the newline a
damaged log is missing before appending to it.

### And three smaller things from the same report

* **Two writers no longer race.** Extending means read-the-tail, truncate,
  write; two callers doing that at once (two progress posts, a poller and a
  page) could have the second overwrite the first. It is serialized per file,
  and a lock nobody can take falls through to appending, which is always safe.
* **A lost tick says so.** The write ended in `rescue _ -> :ok`, and a silence
  is indistinguishable from not having watched anything. Failures are logged.
* **A pull cannot shorten this device's own log.** Only this machine appends to
  `ticks/<device>.log`, so a pulled copy can be behind it but never ahead, and
  writing it back would discard whatever has been watched since the last push.
  It is applied when there is nothing here (a restored machine wants its
  history) or when it genuinely extends what is here, and a tombstone for it
  from a device that hasn't got the file no longer deletes it.

Ticks that were never written cannot be recovered; the day log keeps those
days, as it always did.

## 0.1.53

**Sync was breaking the logs it carried, and the day totals were fiction.**

Reported against 0.1.52 by somebody running laev as a library, and worse than
the report had found.

### The cause

`read_dir/1` trims every file it reads into the bundle, so an append-only log
reached the wire without its final newline, and a pull wrote it back that way.
Everything that writes those files only appends, so the next line fused onto
the last one:

    1793450449 movie-1283515 11793460753 tv-110316-s2e1 1
    2026-10-31 12026-11-01 1

A pulled log is now written with exactly one trailing newline, while
single-record files (positions, tracks, played, dated, holds) are still written
byte for byte. Trimming on the way *out* stays, so two devices still agree on a
log's bytes and no log looks changed once because of this.

### What it cost, measured on a real account

In `ticks/` the fused line parses as neither entry, so both were dropped: a log
of 18 lines gave 358 of the 496 seconds it holds.

In `watched/` it was worse, because `Integer.parse/1` stops at the first
non-digit and took `12026-11-01` for **12,026 seconds**. 64 fused lines claimed
**4,470 hours** of watching that never happened, and the day totals read
243,288 hours against an actual 150.

### Logs already damaged read correctly now

Both readers split a fused line where the seam is exact — a tick's time is a
ten-digit epoch, a day's is a full `YYYY-MM-DD` — and skip anything that isn't
unambiguous, as they always did with a line laev didn't write. Nothing has to
be repaired by hand, and the recovered seconds are back in stats and sessions.

Two further things that only turned up in the real data:

* **A day's line cannot exceed a day.** Compaction had folded fused lines with
  the lenient parser and written the sums back, so `2026-09-30 194322026` is
  all that is left of that day — the original seconds are unrecoverable. A line
  claiming more than 86,400 seconds is proof of damage, and is skipped rather
  than shown as 184,756 hours.
* **Compaction keeps a backup.** Folding replaces a log with a summary of
  itself, which is how those originals were lost. It now copies the file to
  `<log>.bak` first.

## 0.1.52

**AnimeTosho is gone, and laev stops asking for it.**

Every anime search spent part of itself on a host that no longer exists. Anime
Tosho shut itself down — announced on 2026-02-05 ("will begin shutting down
permanently in May 2026"), new torrents stopped on 2026-05-09 — and the one
host it served every feed and API call from, `feed.animetosho.org`, left DNS
around 2026-10-26. NXDOMAIN from the zone's own nameservers, so it is gone
rather than blocked, while the archive site still runs and still documents that
host on its own about page. `laev doctor` was the only place it showed.

There is nothing to repoint at. The apex's feed paths answer 404, and the
`animetosho.net` and `animetosho.xyz` domains that turn up as the official
migration are referenced nowhere on the real site and sit on unrelated
infrastructure. A lookalike of a dead tracker is not somewhere to send
somebody's search queries, so laev doesn't, and a test fails if any module
names one.

**What it cost: nothing that wasn't already covered.** AnimeTosho was a third
text indexer that mostly duplicated Nyaa, and the only source laev could ask by
**AniDB id** — a show by number instead of by title. That precision now comes
from Torrentio by Kitsu id, which ran beside it all along. Measured on the live
path, Frieren episode 3:

    torrentio kitsu:46474:3   107 sources   208ms
    whole episode search       40 sources  1535ms

with the merged page coming from Nyaa and five trackers Torrentio fronts, and
episode-exact files ranked first. So the AniDB id is no longer looked up for
searching (`Laev.AnimeMap.anidb/1` and `Laev.Kitsu.anidb_id/1` stay — the
mapping file carries the id for free), and the `:anime` text backend is Nyaa.

## 0.1.51

**Two things that came with 0.1.50, one of which stopped it launching on macOS.**

### The macOS binary crashed at boot

```
dlopen(.../laev_erts-17.1_0.1.50/lib/asn1-5.5.2/priv/lib/asn1rt_nif.so):
  slice is not valid mach-o file
```

It had a Linux library inside it. 0.1.50 pinned the bundled runtime to OTP
29.1 because the CDN burrito fetches from has no build of 29.1.1, which is what
this machine compiles with — and that one patch release apart is what did it.
Burrito assembles the release from the local Erlang and then replaces the NIF
libraries with the target platform's, matching them by path: OTP 29.1.1 ships
`asn1-5.5.2`, 29.1 ships `asn1-5.5.1`, so the macOS library landed in a
directory the release does not have and the Linux one stayed where the release
does look. Nothing failed at build time. It failed at boot, on the user's
machine, and took the VM down with it.

So the bundled version is no longer a number kept in `mix.exs` to be updated.
It is read from whatever Erlang is building, and a release step asks the CDN
whether it has that version *before* wrapping anything — if it doesn't, the
build stops and names the Erlang to build with instead. The binaries are built
with OTP 29.0.6, matched exactly, as 0.1.49's were.

### `Logger - error: {removed_failing_filter,logger_translator}` on the screen

`Laev.Log` removes every log handler, because they all write to the terminal
laev is drawing in. A filter runs *before* the handlers, though, and when one
crashes the logger reports it with `erlang:display/1` — straight down file
descriptor 2, past every handler and past anything laev could install.

The filter that crashes is Elixir's `logger_translator`, and it crashes for the
reason `Laev.Log` exists: it reaches for the pretty-printing machinery, out of
the unpacked payload directory the standalone binary runs from, after an update
has replaced that directory. Nothing in laev needs it — the file handler
formats reports itself, with nothing lazily loaded — so the primary filters are
now removed along with the handlers, and every event reaches the handler, which
is what they were in the way of anyway.

## 0.1.50

**Syncing while you watch, and a much smaller footprint on the debrid account.**

### Watching four episodes used to sync none of them until you quit

Marks, resume points and watched flags piled up locally and left in one burst
on exit, so a second machine read stale progress for the whole session. Three
reasons, all fixed:

* `continue_entry` and `reopen` — the Continue row and re-opening what is
  already playing — launched a player and went straight to the menu. No MAL
  scrobble, no resume push, and no watcher to push the finished episode. Only
  the search path was wired up. All three now go through one `track_playback/1`,
  and a test reads `cli.ex`'s own syntax tree to assert that every function
  which starts a player calls it.
* `live_push/0` was gated on `LAEV_SYNC_LIVE`, which is off by default, while
  setup turns `LAEV_SYNC_AUTO` on. Eighteen call sites — watched marks, pins,
  holds, ratings, the Shelf, the Completed page — silently did nothing for
  everyone running the default configuration. Either switch now pushes.
* Which also closes the third gap: a mark made after the end-of-episode watcher
  had already fired no longer waits for exit.

Resuming a show also scrobbles to MyAnimeList again, which was broken on the
same path and just as quietly.

### Probing left a torrent in your account for every source it ever checked

Measured on a real account: a hundred entries inside twelve hours, five to
thirteen per title watched, four stuck in `magnet_conversion`, and three still
downloading files nobody would ever watch — which costs the provider real
bandwidth, not an API call.

Two causes. Real-Debrid does *not* dedupe by hash, whatever the old comment in
`rd.ex` claimed: adding a magnet the account already has answers with a new id,
verified against the live API. And `resolve_best/2` kills the losers of a hedged
race where they stand, so the `delete_torrent` at the end of a failed resolve
never ran for them.

So a probe now claims the torrent it creates and `Laev.RD.Ledger` watches the
claimant: a claim released is kept — it resolved, and switching source on the
picker's page must not need a second resolve — while a claimant that dies still
holding one has abandoned it, and it is deleted. Claims are written to disk as
well, because a laev that is killed outright takes its monitors with it.

`Laev.RD.Sweep` is the pass that finishes the job on the next launch (quietly,
at most once every six hours) or on demand with the new `laev clean`. It is
deliberately narrow about deleting from somebody's account: `error`,
`magnet_conversion` older than ten minutes, and `downloading` torrents laev's
own ledger recorded abandoning. Never anything `downloaded`, and never anything
whose infohash is in your resume history, whatever its status — from the
provider's side a download you started looks exactly like one laev abandoned.
`LAEV_RD_SWEEP=off` turns it off.

### Watching the same thing twice costs nothing

A resolve is five requests and cannot be fewer — add the magnet, read the file
list, select the file, wait for the link, unrestrict it — and the endpoint that
once answered "is this hash cached?" for a whole page at once now answers
`403 disabled_endpoint`. So the only calls left to save are the ones made
twice, and they are made twice constantly: resuming, pressing play after
stopping, continuing a show the next evening.

`Laev.RD.Cache` remembers what a source resolved to, per episode, for a day.
Measured on the real path:

    first  (cold)   649ms   5 Real-Debrid calls
    second (warm)   416ms   0 Real-Debrid calls

Same file both times. A stored link is checked before it is trusted, because
the player is detached and an expired link would fail where laev can no longer
retry — one HEAD against the download host, which counts against no rate
limit. Read carefully, too: the host serves the file for any filename as long
as the id is good, so what separates a live link from a dead one is the length
it reports, not the status code. A miss resolves from scratch exactly as
before. `LAEV_RD_LINK_CACHE=off` turns it off.

### Waiting on the provider asks fewer times

Polling backs off (500ms, doubling, capped at 3s) instead of asking once a
second. The window is exactly what it was, so nothing is given up on sooner
than it used to be, and waiting out a source that never comes up costs seven
requests instead of ten. An honest trade rather than a free win: fewer looks
means a coarser answer later in the window, and the five-second window the
probes use costs what it always did.

### Building

The runtime the standalone binaries bundle is pinned to the newest OTP the BEAM
Machine CDN actually carries (29.1), rather than to whatever the build machine
was last updated to: building on 29.1.1 fetched a 404 for both targets.

## 0.1.49

**Pressing play checks one source, not eight.**

Auto-pick probed a page of eight releases and then played the best of them.
But the pick is `hd(usable)` — the highest-ranked source that resolved, within
the resolution ceiling, not a cam rip — so probing in rank order and stopping
at the first answer chooses the same release. The other seven probes could
never change what played.

What they cost, measured rather than guessed. Each resolve is six Real-Debrid
requests, so a page was around forty-eight; and because the page was only as
quick as its slowest member, it was *slower* as well as dearer. Two trending
films, the same sources, both paths:

    Primetime                 30143ms  55 requests  →   470ms   5 requests
    Apocalypse Z: New World   16509ms  55 requests  →  1729ms   3 requests

Same pick in both cases. Across nine titles, eight resolved on the first
attempt, between 516ms and 2444ms.

It is not simply sequential, because failures stack: one title's first two
sources failed in 1.5s and 1.3s and its third hung for 11.8s, which served one
at a time is fifteen seconds of nothing. So if the best source has not answered
within 2.5 seconds a second is started *beside* it, up to three at once, and
the best-ranked of whatever answers wins. That case went from 31868ms and 30
requests to 13794ms and 18.

Where this can pick differently: only when the leader is slow enough to be
hedged and a lower-ranked release answers first. That is the trade on purpose —
a good source now against a marginally better one later — and it cannot happen
at all on a play where the first source answers in time, which is most of them.

Asking for another source still gets the whole list, probed at that point
rather than on the chance that somebody might ask. The quality-diverse page of
eight is what the picker is still made of.

`Laev.Providers.resolve_best/2` takes `hedge_after:` (default 2500ms),
`max_in_flight:` (3) and `resolver:` for testing.

## 0.1.48

**`laev tmdb import-imdb <ratings.csv>`** — a watch history with its dates.

TMDB's rated endpoints carry no rating date, so `import_from_tmdb/1` can say
only that something was watched. An account with a decade of IMDb ratings
copied into TMDB therefore imported five hundred titles with no history at all.
The dates live in IMDb's own export, and `Laev.Ratings.import_imdb_csv/2` reads
it: resolve each `Const` through `Laev.Tmdb.find_imdb/1`, mark the title
watched, and date it by the day it was rated. Episode rows are left to the shows
they belong to and counted as skipped rather than quietly dropped.

A claimed date is kept deliberately apart from one laev measured. The other two
sources prove themselves — a tick-log session was observed, a long measurement
was measured — and this is somebody else's record, so it is written as exactly
that, under `dated/<key>`, and never as a forged measurement or a tick claiming
time nobody counted. Stats still treats such a title as time *assumed*, which
is what it is, and now knows which day to put it on. `Laev.Position`:
`set_watched_on/2`, `watched_on/1`, `claimed_dates/0`. Synced as its own
collection.

Read in that order wherever a date is wanted — a session, then laev's own play
history, then a claimed date — on the shelf, on the Completed page and in the
stats windows, which previously left an imported catalogue in "all time" and in
none of the others.

**`Laev.Csv`**: enough RFC 4180 to read an export — quoted fields with commas,
doubled quotes, a byte-order mark. Not a dependency, because a terminal
application should not grow one for twenty lines.

Worth knowing for anyone who imported before this: an undated mark has read as
undated rather than as today since 0.1.47, so the symptom is already gone; this
is what puts the real dates back.

## 0.1.47

**A resume stamp is no longer read as a watch date.** `Laev.Shelf`'s
`last_watched_at` read a resume entry's `updated_at`, which is stamped the
moment a source resolves, before a frame plays — so pressing play and closing
the player five seconds later told every screen you had watched that title
today. Witch Hat Atelier, watched on MyAnimeList years before laev existed,
had six measured seconds from a browser test, and its eight imported marks —
three hours of them — sat in the last seven days.

The question is answered by what was measured, in order of how much each source
knows: a session in the tick log, which exists precisely to say when; failing
that, a measurement of at least two minutes, which vouches for the stamp for
anything recorded before the log existed; otherwise undated, because the stamp
knows only that a player was opened. Anime is dated by MyAnimeList's own
timestamp, which is what it should always have been.

`updated_at` keeps its meaning and keeps being stamped at resolution — it is
what orders "continue watching", and that is the reason one field could not
serve both.

On the account this was found on, five titles lost a date and all five had
earned it: 0, 0, 0, 1 and 7 seconds of measurement between them.

**Elixir 1.19 is enough.** The requirement said `~> 1.20` because that was the
version to hand, not because anything needed it — the whole suite passes on
1.19.6. Relaxed, so a 1.19 toolchain stops warning on every compile.

## 0.1.46

**A tick log, and the sessions it folds into.** `ticks/<device>.log`, synced as
its own collection, one line per sample:

    1793000120 movie-27324 5

Unix seconds, the key the position files already use, and the seconds that
sample measured. `Laev.Stints.ticks/0` reads every device's; `sessions/1` folds
them into bounded periods of activity, so "what was I watching on Tuesday
evening" has an answer. Session ends are inferred from the silence rather than
reported, because players are killed and laptops close and nothing can be
relied on to say stop. Written from `Laev.Position.record/2`, which every
player funnels through, so the mpv script, the VLC poller and a browser all
land in the same record.

The log folds as it is written: a tick that carries straight on from the line
at the end of the file replaces it rather than appending. A two-hour film is
one line instead of fourteen hundred — which matters because a directory syncs
as one record holding the whole file, and a year of unfolded ticks would pass
the sync document's five megabyte ceiling on its own. Only where the watching
is continuous, though: merging a tick that came after a pause would move the
session's start forward by the length of the pause, since a start is read back
as `at - seconds`. A pause writes a second line.

**A finished mark is no longer undercut by a sliver of measurement.**
`Laev.Stats` preferred the `played/` figure whenever one existed, which is
right for a play the mpv script followed and wrong for the ordinary browser
case: a position of `done` beside four minutes of measurement. Avengers:
Endgame read as 254 seconds. Where the mark says finished and the measurement
is under half the runtime, the runtime is counted and the difference is
*assumed* rather than measured — the bucket a mark made by hand already lands
in, because that is what it is. A title with no known runtime is left alone and
a real measurement keeps its own figure. On the account this was found on: 34
entries and **28h 15m** recovered.

## 0.1.45

**Fifty-nine anime franchises.** TMDB files a franchise's parts as unrelated
things — Bleach is one show and its four films are a collection; Naruto,
Shippuden and Boruto are three shows; Fate is nine — so opening any of them
showed that part alone. Ranked by MyAnimeList membership with each franchise's
entries summed, and generated by `tools/build_anime_franchises.py`, which holds
queries rather than ids: each is resolved against TMDB, checked for type and
year, and anything that does not resolve is reported instead of guessed.
One Piece, Naruto, Dragon Ball, Detective Conan, Pokémon, Yu-Gi-Oh! and Gundam
are tiered into Series and Movies.

- `Laev.Franchises.all_for_title/1` names each list once. A series is listed a
  season at a time, so a seven-season show used to answer "Star Wars" seven
  times — invisible through `for_title/1`, wrong for anything listing the lists
  a title is in.

**What roki was working around**

- **Remux start.** The worker ran four ffprobe processes, each re-opening the
  same remote URL: 5.7 seconds before the first segment against 1.4 for one
  call, measured. `Laev.Remux.Worker.probe_streams/1` reads every stream's
  kind, codec and language in one go.
- **`Laev.Scope.with_overrides/2`** runs work with some settings replaced
  without touching what anyone saved — one film in French for somebody learning
  French. Carried by `async/1`, `async_stream/3` and `spawn/1`, which is the
  point: the work that finds sources happens in other processes.
- **`Laev.Sources.audio_in?/2`** and `rank/2` with `strict_audio:` and
  `max_resolution:`. The language has to be in the *audio* — a French subtitle
  on a Japanese dub is not French speech — and the limit applies before releases
  are checked rather than after. A release whose tracks were never read answers
  `nil` rather than `false`, so filtering cannot discard everything unexamined.
- **`Laev.Anime.Parts`** learns the episode lengths it is missing, from
  MyAnimeList and then Kitsu, instead of reading only the current user's list.
  Bleach season 2 is four cours of thirteen; with the third missing from an
  account, episode 30 placed itself in the fourth. Also `Parts.ready?/2`.
- **`Laev.Tmdb.recommendations/3`** and `similar/3`, in the same card shape as
  `trending/2` — recommendations first, topped up from similars, posterless
  results and the title itself dropped.
- **`Laev.Ratings.score_words/0`** and `score_word/1`, so the ten words exist
  once. Takes integers and floats alike; the float-only version crashed on a
  stored 7.
- **`Laev.Sources.search/2` takes `backend_timeout:`** — an anime search waits
  about sixteen seconds on Nyaa while four other sites answered in two. With a
  deadline it returns what arrived and says how many are still thinking;
  without one, nothing changes.
- **`Laev.Config.normalise_lang/1`**: "fr", "FR", "fre", "fra", "French" and
  "français" are one code now, so a setting typed in a terminal means what a
  dropdown means. `lang/0` and `subs_lang/0` normalise.
- **`Laev.AnimeMap.consistent?/2`** says when a show's MAL entries point
  somewhere else, and `Parts` warns once per show rather than answering
  quietly. The Bleach case that prompted it turned out to be the list being
  right.

## 0.1.44

- **A Completed page**, beside Search: everything you have finished, newest
  first, a hundred rows at a time. Enter watches something again, ctrl-o opens
  its page. The Watchlist says what you are in the middle of and this says what
  you are done with — films, series and anime together, including the ones
  imported from MyAnimeList and the ones ticked off by hand, which the play
  history alone does not know about.
- The order is when, not what, because the question it answers is "what was I
  watching around then". A sync rewrites every mark file, so their timestamps
  all read as today; the dates come from laev's own history, and from
  MyAnimeList for anime, which survives a reinstall. What has no real date sits
  after what does rather than leading, and says nothing rather than today.
- Names come from the history as well as the name cache, which had two thousand
  titles in it and not Meet the Parents — whose name was sitting in the history
  all along.

## 0.1.43

- **ctrl-w marks a whole anime entry.** Anime has no season picker — a TMDB
  season is not what MyAnimeList counts, so the "which season/entry?" list is
  where a season is chosen, and it took every key except the one that marks a
  season off. Finishing Cowboy Bebop's 26 episodes, watched years ago
  elsewhere, meant opening it and ticking twenty-six rows. One press now marks
  the entry through, a second clears it, and the progress goes up to
  MyAnimeList so the site agrees with the terminal.
- **Ticking episodes tells MyAnimeList.** It didn't: a series ticked through in
  the terminal sat on the site saying "watching, 3 of 26". The marks now go up
  with the episode total beside them, so the last one completes the entry
  rather than leaving it watching forever — and where laev doesn't know the
  total it asks, since without one the last episode looks like any other.
- **ctrl-o opens the entry under the cursor.** It only worked on the row
  outside the entry list, which resolves to a single entry for the whole show,
  so from a list naming season one and season two there was no way to open
  season two. Cyberpunk: Edgerunners and Edgerunners 2 are different pages and
  now open as such.
- **A key that exists on a Mac.** "Mark everything through here" was alt-w, and
  macOS terminals send Option as a composed character rather than as Meta
  unless somebody has changed a setting — so it never reached fzf and the hint
  named a key that did nothing. ctrl-g does the same thing; both are bound
  everywhere, and the hint names whichever works on the platform it is read on.

## 0.1.42

Fixes reported by a second application using laev as a library, so the
terminal gets them too.

**Picking the right episode out of a pack.** `Laev.FilePick.choose/4` fell back
to the largest file when nothing in a pack named the episode, and called it
playable: a pack named "(13-25)" answered a request for episode 2 with episode
13. It returns `{:error, :no_file_for_episode}` now; a caller that wants the old
behaviour asks for `fallback: :largest`. A film, where the largest file is the
right answer, is unchanged.

- `13v2` is the second cut of episode 13, not episode 2. Version markers are
  stripped before matching.
- New `Laev.Episodes`: a release named with a range that starts above one
  numbers its files across the whole TMDB season, so it is asked for the TMDB
  number rather than the one inside its own cour. `Laev.Providers.probe_sources/2`
  takes `ctx:` and groups releases by the number each uses.
- What a provider hands back is checked against what was asked for: a file
  saying `S02E01` is not season 1 episode 2, however well it plays.
- Probing runs four at a time rather than two.

**Anime that TMDB has merged.** New `Laev.Anime.Parts`: where two MyAnimeList
cours share one TMDB season — twelve plus thirteen as a season of 25 — the
entries are laid end to end, so episode 13 of the season is episode 1 of the
second entry. Without it half a season was searched for, and marked, under the
wrong anime. `Laev.Anime.page_url/4` and `entry_for/3` make the MyAnimeList
entry of a season public, for per-season links and per-season ratings.

**ffmpeg no longer takes the host down.** A 4K H.265 release was re-encoded at
source resolution with no speed preset: it never reached real time and took
every core trying, and four of them put a host near a load average of 150.

- A fast preset per encoder, output capped at 1080p, 8-bit 4:2:0. Measured on a
  4K HEVC source: 76s of wall time for 60s of video before, 45s after.
- `Laev.Playback.ready/3` stops the conversion when the wait times out, instead
  of leaving it running for its full two hours.
- `Laev.Remux.Reaper` stops conversions nobody has asked for in ten minutes;
  whatever serves the segments calls `Laev.Remux.touch/1`.
- `Laev.Playback.heavy?/1` and `allowed?/2` let a caller refuse a re-encode
  above a height, or when enough are already running.

**Subtitles.**

- `Laev.SubtitleFetch.candidates/3` lists what is on offer rather than only
  laev's pick, and `download/1` keeps each file for good — a free OpenSubtitles
  account has a small daily quota.
- `Laev.OpenSubtitles.verify_login/2` says what the service meant: its 400 is
  "that is an email address, not a username", which nothing in the raw reply
  conveys. `state/0` distinguishes no key, key-only (search works, downloads
  need the login) and both.
- `OPENSUBTITLES_USERNAME` and `OPENSUBTITLES_PASSWORD` are settings now,
  validated against the service. They were in the config all along with no way
  to manage them.
- `Laev.Jimaku.candidates/4` offers the plausible Japanese files with the
  release's own group first, rather than the first file found — which is often a
  streaming cut running half a minute off a rip.
- `Laev.Subtitles.to_vtt/2` reads Latin-1 and UTF-16 files instead of mangling
  them, which is most French releases.

**Also**

- New `Laev.Setup.first_run/1`: check every key against its service, make a
  laev key, connect, save, sync — and leave nothing behind on failure. The
  terminal's wizard and a web form now do the same thing.
- New `Laev.SyncServer`: the merge rules a host needs to serve the sync API,
  so the two copies of them can become one. Storage and routing stay the
  host's; see the module docs for why the HTTP layer is not here.
- The cross-id anime map was cached in one place for every user, so a scope
  without one answered out of another's.

## 0.1.41

- Hosted sync moved to `roki.ee/api/laev`. The old address
  (`sasha.don.ee/laev`) still forwards and keeps working, so nothing needs
  doing; a config file holding exactly that old address is brought forward
  once, while a server you run yourself is left alone.
- The CLI no longer keeps its own copy of the hosted address, so the two
  cannot drift apart again.

## 0.1.40

- First release usable as a library: `Laev.Scope` (a user is a directory plus
  their keys), `Laev.Shelf` (the Watchlist as rows and counts),
  `Laev.Playback` (play in a page, in mpv, or in VLC), `Laev.Settings`, and
  `Laev.Sync.connect/2`.
- A user who had never connected a laev key read the machine owner's.
  Identity is no longer inherited; a key a server deliberately shares still is.
- `Sync.check/0` reported an account holding thousands as empty.
- A missing TMDB key raised instead of returning an error.

## 0.1.39

- Published to Hex as `laev`. The application was renamed from `:laev_app`,
  and Burrito became optional so a library consumer doesn't pull a
  binary-packaging tool.
