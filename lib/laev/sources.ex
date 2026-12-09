defmodule Laev.Sources do
  @moduledoc """
  Torrent source discovery. Two backends feed a common source struct:

    * `:apibay` — ThePirateBay JSON API, for movies and live-action TV.
    * `:nyaa`   — Nyaa.si RSS, where practically all anime torrents live
                  (fansub-group releases with absolute episode numbers).

  Both go through the same release-name parsing, ranking, and magnet building,
  so the rest of the app (probe / resolve / play) doesn't care which found it.

  ## AnimeTosho, which used to be the second half of anime search

  It was a third indexer and, more usefully, the one keyed by **AniDB id** —
  ask for a show by number and get that show's releases, with no same-name
  spinoffs and no faith in release-name parsing.

  It is gone. Anime Tosho announced its own shutdown (news of 2026-02-05, "will
  begin shutting down permanently in May 2026"), stopped taking new torrents on
  2026-05-09, and the `feed.animetosho.org` host it served every feed and API
  call from was removed from DNS around 2026-10-26 — NXDOMAIN from the zone's
  own nameservers, while the site itself still runs as an archive and still
  documents that host. There is nothing to repoint at: the paths on the apex
  answer 404, and the `animetosho.net` and `animetosho.xyz` domains that search
  results offer as the migration are referenced nowhere on the real site and sit
  on unrelated infrastructure. Sending somebody's search queries to a lookalike
  of a dead tracker is not a fix, so laev does not.

  What it cost: a title-keyed indexer that mostly duplicated Nyaa, and the
  id-keyed path — which `torrentio_anime/2` already provides by Kitsu id, and
  which ran beside AnimeTosho all along.
  """

  @apibay "https://apibay.org/q.php"
  @nyaa "https://nyaa.si/"
  @torrentio "https://torrentio.strem.fun"
  @empty_hash "0000000000000000000000000000000000000000"

  # How long a search may take, and how a retry has to fit inside it.
  #
  # Every indexer runs as a task and they are all collected together; a task
  # that outlives `@gather_ms` is given up on. So an HTTP retry is only worth
  # configuring if *every* attempt plus the waits between them still fits in
  # that, or the retry would be spent on a request nobody is listening to any
  # more — which is how a retry makes a search worse rather than better.
  #
  #     attempts * attempt_ms + (attempts - 1) * @retry_delay_ms <= @gather_ms
  #
  # Nyaa: 2 * 9_000 + 500 = 18_500. Apibay: 2 * 11_000 + 500 = 22_500.
  # `request_budget/0` states it and a test does the arithmetic.
  #
  # The per-attempt windows are shorter than the single 15 s try they replace,
  # and that is the trade: both sites answer in well under a second when they
  # answer at all (measured, 2026-12-04: nyaa 0.25–1.05 s over eight requests,
  # apibay 0.04–0.32 s over six), while a Nyaa failure takes eight to sixteen
  # seconds to arrive. Waiting the full fifteen for one of those buys nothing;
  # asking a second time does.
  # The language anime is made in. Donghua and Korean animation are on
  # MyAnimeList too, and for them this is wrong in name — but it is right in
  # what it is used for, which is "the audio a release has when it does not say
  # otherwise, and the one a dub replaces". Up here because it is read from
  # both the ranking and the filtering, and a module attribute read above its
  # own definition is nil — which is how an untagged anime release briefly
  # stopped being the original at all.
  @original "ja"

  @gather_ms 25_000
  @retry_delay_ms 500
  @max_retries 1
  @nyaa_attempt_ms 9_000
  @apibay_attempt_ms 11_000

  @doc """
  The numbers above, so the arithmetic between them can be checked rather than
  believed. A retry that outlives the wait for its own task is worse than no
  retry at all.
  """
  def request_budget do
    %{
      gather_ms: @gather_ms,
      retry_delay_ms: @retry_delay_ms,
      attempts: @max_retries + 1,
      nyaa_attempt_ms: @nyaa_attempt_ms,
      apibay_attempt_ms: @apibay_attempt_ms
    }
  end

  @doc """
  How an indexer request asks again. One place, so the retry cannot be on in
  the arithmetic and off in the request.
  """
  def indexer_options(attempt_ms) do
    [
      retry: :transient,
      max_retries: @max_retries,
      retry_delay: @retry_delay_ms,
      receive_timeout: attempt_ms
    ]
  end

  defp indexer_req(url, params, attempt_ms),
    do: Req.new([url: url, params: params] ++ indexer_options(attempt_ms))

  @trackers [
    "udp://tracker.opentrackr.org:1337/announce",
    "udp://open.demonii.com:1337/announce",
    "udp://tracker.torrent.eu.org:451/announce",
    "udp://exodus.desync.com:6969/announce"
  ]

  @doc """
  Search for torrents. `opts[:backend]` is `:apibay` (default) or `:nyaa`.
  Returns `{:ok, [source]}` sorted best-first.

  With `report: true` a successful answer comes back as
  `{:ok, [source], late: n, failed: [reason]}` instead, so a caller can say
  which site was missing from a short list rather than leaving it unexplained.
  Without it the shape is unchanged. Either way, finding nothing while a site
  failed is reported as that failure — see `outcome/4`.

  With `early_ms: ms` the answer comes back as soon as that window is up with
  whatever has arrived, and `on_late:` receives what the slower sites send
  afterwards — see `early_round/3`.

  `progress:` — a `Laev.Progress` — reports the searching stage and what it
  came to, so a caller showing progress does not have to time the call itself.
  """
  def search(query, opts \\ []) do
    progress = Keyword.get(opts, :progress)

    indexers =
      case Keyword.get(opts, :backend, :apibay) do
        :anime -> [fn -> search_nyaa(query) end]
        :apibay -> [fn -> search_apibay(query) end]
        :nyaa -> [fn -> search_nyaa(query) end]
      end

    # Jackett/Prowlarr (Torznab) augments every context when configured — it
    # fronts dozens of indexers, so it helps both anime and movie/TV coverage.
    # Torrentio (public, no key) aggregates many public trackers by IMDb id — a
    # big coverage boost for movies/TV — added when `opts[:torrentio]` is given.
    indexers = indexers ++ torznab_indexer(query) ++ torrentio_indexer(opts)

    Laev.Progress.stage(progress, :searching, indexers: length(indexers), query: query)

    answer = merge_search(indexers, Keyword.take(opts, [:backend_timeout, :report, :early_ms, :on_late]))

    found(progress, answer)
  end

  # What a search came to, for whoever is watching: how many releases, and how
  # many sites are still answering — which is the difference between a short
  # list and a short list *so far*.
  defp found(nil, answer), do: answer

  defp found(progress, answer) do
    case answer do
      {:ok, releases} ->
        Laev.Progress.event(progress, :found, releases: length(releases), late: 0)

      {:ok, releases, report} ->
        Laev.Progress.event(progress, :found,
          releases: length(releases),
          late: Keyword.get(report, :late, 0),
          failed: Keyword.get(report, :failed, [])
        )

      {:error, reason} ->
        Laev.Progress.failed(progress, :searching, reason)
    end

    answer
  end

  @doc "True when a Jackett/Prowlarr Torznab endpoint is configured."
  def torznab_configured?, do: jackett_url() not in [nil, ""] and jackett_key() not in [nil, ""]

  defp torznab_indexer(query) do
    if torznab_configured?(), do: [fn -> search_torznab(query) end], else: []
  end

  # Torrentio needs the IMDb id (+ season/episode for TV), not a text query — so
  # it's requested via `opts[:torrentio]` rather than the query string.
  defp torrentio_indexer(opts) do
    case Keyword.get(opts, :torrentio) do
      {:movie, imdb} when is_binary(imdb) -> [fn -> torrentio_movie(imdb) end]
      {:series, imdb, s, e} when is_binary(imdb) -> [fn -> torrentio_series(imdb, s, e) end]
      _ -> []
    end
  end

  # Run indexers concurrently, merge, dedup by infohash keeping the best-scored
  # copy. As long as one indexer answers we return its (possibly empty) results;
  # only error if every indexer failed. More distinct hashes = better odds one
  # is cached & un-DMCA'd on Real-Debrid.
  defp merge_search(indexers, opts) do
    {oks, errors, late} =
      case Keyword.get(opts, :early_ms) do
        nil -> gather(indexers, Keyword.get(opts, :backend_timeout))
        early_ms when is_integer(early_ms) -> early_round(indexers, early_ms, opts)
      end

    outcome(oks, errors, late, Keyword.get(opts, :report, false))
  end

  # How long to wait for a coordinator's one message once its window is up. It
  # has nothing left to do but send it, so waiting longer would not help.
  @coordinator_grace_ms 2_000
  # A late answer is already seconds old; a quarter of a second to notice it is
  # nothing, and it keeps the coordinator from spinning.
  @late_poll_ms 250

  @doc """
  Answer with whatever the indexers have within `early_ms`, and keep
  collecting.

  A search is as slow as its slowest site. Measured on one server: for a title
  Nyaa was slow on, "found" came 17.1 s after Play while everything after the
  search took 2.5 s — the search was 85% of the wait, and the releases that
  would have played were in hand after one second.

  So the caller gets what has arrived, with `late:` saying how many sites are
  still answering, and each later answer goes to `on_late` — refined the same
  way the early ones were, and with anything the caller has already seen left
  out. Without `on_late` the stragglers are simply not waited for: their
  requests are in flight, so the next search finds the answers cached.

  `on_late` is called in a process of laev's own, so it should send a message
  rather than block; a callback that raises is dropped rather than taken as a
  reason to stop collecting.
  """
  def early_round(indexers, early_ms, opts \\ []) do
    caller = self()
    tag = make_ref()
    on_late = Keyword.get(opts, :on_late)
    refine = Keyword.get(opts, :refine, &default_refine/1)
    budget = Keyword.get(opts, :backend_timeout) || @gather_ms
    mode = Keyword.get(opts, :unanswered, :count)

    # Spawned rather than a task of the caller's: it goes on working after the
    # caller has its answer, and it must not leave a reply in a mailbox nobody
    # is reading any more.
    Laev.Scope.spawn(fn ->
      tasks = Enum.map(indexers, &Task.async(safely(&1)))

      {done, pending} =
        tasks
        |> Task.yield_many(early_ms)
        |> Enum.split_with(fn {_task, answer} -> answer != nil end)

      {oks, errors} =
        done
        |> Enum.map(fn {_task, answer} -> answered_with(answer) end)
        |> Enum.split_with(&match?({:ok, _}, &1))

      pending = for {task, nil} <- pending, do: task

      send(caller, {:laev_early, tag, oks, errors, late_count(pending, mode)})

      if on_late && pending != [] do
        seen = MapSet.new(for {:ok, list} <- oks, release <- list, do: release.hash)
        watch_late(pending, on_late, refine, seen, budget - early_ms)
      end
    end)

    receive do
      {:laev_early, ^tag, oks, errors, late} -> {oks, errors, late}
    after
      early_ms + @coordinator_grace_ms -> {[], [{:error, :no_answer}], 0}
    end
  end

  # Unanswered: stragglers to ask about again, or — where the caller set no
  # early window of its own — the last word on the search. See
  # `unanswered_mode/1`.
  defp late_count(pending, :count), do: length(pending)
  defp late_count(_pending, :fail), do: 0

  # An indexer that raises is that site failing, not the search coming down.
  # Its task is linked to whoever is collecting, so without this one bad
  # response — a parse that trips over a malformed feed, say — would take the
  # whole play with it. `Laev.Hedge` makes the same bargain for a probe.
  defp safely(indexer) do
    fn ->
      try do
        indexer.()
      rescue
        error -> {:error, {:indexer_crashed, error}}
      catch
        kind, value -> {:error, {:indexer_crashed, {kind, value}}}
      end
    end
  end

  defp answered_with({:ok, {:ok, _list} = ok}), do: ok
  defp answered_with({:ok, {:error, reason}}), do: {:error, reason}
  defp answered_with({:ok, other}), do: {:error, {:indexer_returned, other}}
  defp answered_with({:exit, reason}), do: {:error, {:indexer_crashed, reason}}
  defp answered_with(_other), do: {:error, :no_answer}

  defp default_refine(releases) do
    releases |> Enum.sort_by(&score/1, :desc) |> Enum.uniq_by(& &1.hash)
  end

  defp watch_late([], _on_late, _refine, _seen, _left), do: :ok
  defp watch_late(_tasks, _on_late, _refine, _seen, left) when left <= 0, do: :ok

  defp watch_late(tasks, on_late, refine, seen, left) do
    slice = min(left, @late_poll_ms)

    {done, pending} =
      tasks
      |> Task.yield_many(slice)
      |> Enum.split_with(fn {_task, answer} -> answer != nil end)

    arrived =
      for {_task, answer} <- done,
          {:ok, list} <- [answered_with(answer)],
          release <- list,
          not MapSet.member?(seen, release.hash),
          do: release

    seen =
      case arrived do
        [] ->
          seen

        _ ->
          hand_over(on_late, refine, arrived)
          Enum.reduce(arrived, seen, &MapSet.put(&2, &1.hash))
      end

    watch_late(for({task, nil} <- pending, do: task), on_late, refine, seen, left - slice)
  end

  # A caller's callback is the caller's business, including when it raises.
  defp hand_over(on_late, refine, releases) do
    case refine.(releases) do
      [] -> :ok
      kept -> on_late.(kept)
    end
  rescue
    _ -> :ok
  catch
    _kind, _value -> :ok
  end

  @doc """
  What a round of indexers adds up to: the releases, or the reason there are
  none.

  Nothing found while a site failed is **not** an empty result. It is the
  failure, and saying "no sources found for …" there tells somebody a film does
  not exist because Nyaa answered 504 — which is how a 504 on one of two
  episode queries came to read as a missing episode. `both_torrentios/1` has
  always done this with its own two answers; this is the same rule for the
  indexers around it.

  Releases *and* a failure is a success, because what came back is worth having
  and worth showing now. The failure is not dropped either: with `report: true`
  it is handed back beside them, so a caller can say which site was missing
  from a short list. Without it the shape is the plain `{:ok, releases}` every
  caller already matches on.

  Every indexer answering with nothing is still `{:ok, []}`: nobody having a
  film is a real answer, and the only thing that turns it into an error is a
  site having failed to give one.

  `late` is the stragglers a deadline left behind — see `gather/2`.
  """
  def outcome(oks, errors, late, report?) do
    merged =
      oks
      |> Enum.flat_map(fn {:ok, list} -> list end)
      |> Enum.sort_by(&score/1, :desc)
      |> Enum.uniq_by(& &1.hash)

    cond do
      # Someone is still answering. Whatever is in hand is the answer for now,
      # with the count and anything that failed beside it — a caller that set
      # its own deadline is going to ask again, and "no sources" would be a
      # verdict on a search that has not finished.
      late > 0 -> {:ok, merged, late: late, failed: Enum.map(errors, &reason/1)}
      oks == [] -> Enum.at(errors, 0, {:error, :no_sources})
      merged == [] and errors != [] -> Enum.at(errors, 0)
      report? -> {:ok, merged, late: 0, failed: Enum.map(errors, &reason/1)}
      true -> {:ok, merged}
    end
  end

  defp reason({:error, reason}), do: reason
  defp reason(other), do: other

  # Everything the sites gave, and how many were still thinking.
  #
  # Without a deadline this waits for the slowest: an anime search sits on Nyaa
  # for about sixteen seconds while four other sites answered in two, and
  # nothing could be shown until it finished. With one, what arrived is
  # returned and the stragglers are counted, so a caller can show results now
  # and ask again rather than holding the page.
  #
  # The default is no deadline, because the terminal would rather wait than
  # offer a short list — only a caller that has somewhere to put "still
  # checking" should pass one.
  # No deadline: wait up to the whole budget, and an indexer that has still
  # not answered by then is a failure rather than a straggler. It has to be
  # one or the other, and here it is the last word on the search — "still
  # checking" would be a promise to a caller that is about to be told what it
  # got. It is also the difference between a slow indexer being reported and
  # it crashing the search: `Task.await_many/2` raises when its time is up,
  # and that exit used to take the whole search down with it.
  defp gather(indexers, nil), do: collect(indexers, @gather_ms, unanswered_mode(nil))

  # With a deadline the unanswered are stragglers, counted so the caller can
  # say "still checking" and ask again.
  defp gather(indexers, deadline) when is_integer(deadline),
    do: collect(indexers, deadline, unanswered_mode(deadline))

  @doc """
  What an indexer that has not answered counts as: a failure when the search
  has run out of time altogether, a straggler when a caller set its own
  deadline and will ask again.

  It decides the shape of the answer, which is why it is a function and not
  two literals: without a deadline the result has to stay the two-element
  `{:ok, releases}` that every caller matches on, and a straggler count would
  make it three.
  """
  def unanswered_mode(nil), do: :fail
  def unanswered_mode(deadline) when is_integer(deadline), do: :count

  # Public only so a test can hand it plain functions instead of a tracker:
  # the property that matters — a slow indexer is reported rather than taking
  # the search down — cannot be asserted over HTTP.
  @doc false
  def collect(indexers, waiting_ms, unanswered) do
    tasks = Enum.map(indexers, &Task.async(safely(&1)))
    answers = Task.yield_many(tasks, waiting_ms)

    {done, late} =
      Enum.split_with(answers, fn
        {_task, {:ok, _result}} -> true
        _ -> false
      end)

    # A task still running is left running rather than killed: its request is
    # already in flight, and the next search will find its answer cached.
    # One that died is shut down to collect it.
    for {task, nil} <- late, do: Task.shutdown(task, :brutal_kill)

    {oks, errors} =
      done
      |> Enum.map(fn {_task, {:ok, result}} -> result end)
      |> Enum.split_with(&match?({:ok, _}, &1))

    case unanswered do
      :count -> {oks, errors, length(late)}
      :fail -> {oks, errors ++ Enum.map(late, fn _ -> {:error, :no_answer} end), 0}
    end
  end

  # ── query builders ────────────────────────────────────────────────

  @doc "Query for a live-action TV episode: `Title S01E02`."
  def episode_query(show_title, season, episode) do
    "#{show_title} S#{pad(season)}E#{pad(episode)}"
  end

  @doc """
  Query for an anime episode. Nyaa releases use absolute episode numbers and
  fansub naming (`[SubsPlease] Frieren - 12`), so we drop any `:` subtitle and
  append the (zero-padded) episode number as a plain search term.
  """
  def anime_episode_query(title, episode) do
    "#{anime_title(title)} #{pad(episode)}"
  end

  @doc """
  Query for an anime episode in `Title S01E02` form. The streaming-rip groups
  (ToonsHub, AnoZu, Yameii...) name episodes that way, and a bare `Title 02`
  query barely matches them — for a show carried by those groups this is the
  difference between one result and nine.
  """
  def anime_sxe_query(title, episode) do
    "#{anime_title(title)} S#{pad(wanted_season(title))}E#{pad(episode)}"
  end

  @doc "Query for an anime movie — just the cleaned title."
  def anime_movie_query(title), do: anime_title(title)

  @doc """
  Search for an anime episode, combining per-episode releases *and* whole-series
  batch/season packs (older shows like GTO exist mostly as batches). Per-episode
  results rank first (exact file); batches follow (RD selects the episode file).
  Deduped by infohash.

  Returns `{:ok, sources, :episode | :series | :mixed}`, or, with
  `report: true`, `{:ok, sources, scope, failed: [reason]}` — every site that
  did not answer, Torrentio included. A short list of releases is worth
  explaining: before this, a Nyaa 504 took both episode queries with it and
  left the caller to decide between "this episode does not exist" and
  "something broke", with nothing to tell them apart.
  """
  def anime_episode_search(title, episode, opts \\ []) do
    # How long the whole round of indexers may take, and how much of it the
    # caller is willing to wait before it gets an answer. `search/2` has always
    # taken `backend_timeout` and `collect/3` has always honoured it, but this
    # path never passed it on — so a caller asking for six seconds got however
    # long Nyaa felt like, which roki measured at 17.1 s and 30.0 s on two
    # titles. Nil is "wait for them", which is what the terminal wants.
    budget = Keyword.get(opts, :backend_timeout)
    early_ms = Keyword.get(opts, :early_ms)

    # This path's own stage, reported here rather than by the three text
    # searches inside it: one play is one search, whatever it takes to make.
    progress = Keyword.get(opts, :progress)

    # The season to hold releases to: the caller's when it knows (TMDB's, when
    # that season is this entry), else what the entry's own title says.
    wanted = Keyword.get(opts, :season) || wanted_season(Keyword.get(opts, :search_title))

    # Everything an episode is looked for with, as one round: Torrentio by
    # Kitsu id — the only anime path that reaches the big public and Russian
    # trackers, and since AnimeTosho shut down the only one keyed by an id
    # rather than a title — beside the three text queries.
    #
    # One round rather than a task and a three-way merge, because the whole
    # question here is which of them has answered yet.
    indexers = [
      fn -> torrentio_anime(Keyword.get(opts, :kitsu_id), episode) end,
      fn -> search(anime_episode_query(title, episode), backend: :anime) end,
      fn -> search(anime_sxe_query(title, episode), backend: :anime) end,
      fn -> search(anime_movie_query(title), backend: :anime) end
    ]

    refine = fn releases -> keep_for(releases, episode, wanted) end

    Laev.Progress.stage(progress, :searching, indexers: length(indexers), query: title)

    {oks, errors, late} =
      early_round(indexers, early_ms || budget || @gather_ms,
        backend_timeout: budget,
        on_late: Keyword.get(opts, :on_late),
        refine: refine,
        unanswered: if(early_ms, do: :count, else: :fail)
      )

    sources = refine.(for {:ok, list} <- oks, release <- list, do: release)

    report = [late: late, failed: Enum.map(errors, &reason/1)]

    Laev.Progress.event(progress, :found,
      releases: length(sources),
      late: late,
      failed: Enum.map(errors, &reason/1)
    )

    # Always an answer, never an error: this has only ever returned `{:ok, …}`
    # and both callers match on it. A site that failed is in `failed:` instead
    # — the terminal says so above the list, and roki draws it on the page.
    if Keyword.get(opts, :report, false),
      do: {:ok, sources, scope_of(sources), report},
      else: {:ok, sources, scope_of(sources)}
  end

  # The releases worth offering for this episode of this season, best first.
  # Applied to the early answer and to every late arrival alike, so a release
  # that reaches a caller through the back door has passed the same tests.
  defp keep_for(releases, episode, wanted) do
    releases
    |> Enum.filter(&episode_ok?(&1.name, episode))
    |> for_season(wanted)
    |> Enum.sort_by(&score/1, :desc)
    |> Enum.uniq_by(& &1.hash)
    |> Enum.take(40)
  end

  @doc """
  Whether what came back is per-episode releases, whole-series packs, or both.

  Read off the releases themselves rather than from which query found them:
  the same answer, and it survives a late arrival, which the query it came
  from does not.
  """
  def scope_of(releases) do
    {packs, singles} = Enum.split_with(releases, &batch?(&1.name))

    cond do
      packs == [] -> :episode
      singles == [] -> :series
      true -> :mixed
    end
  end

  # Reject releases that clearly belong to a different single episode than the
  # one being watched — the fuzzy title search and even id-scoped feeds
  # occasionally leak franchise-wide. A batch/range (contains the episode, RD
  # extracts it) or a release naming *this* episode is fine.
  defp episode_ok?(name, episode) do
    batch?(name) or release_has_episode?(name, episode) or not names_single_episode?(name)
  end

  @doc """
  The releases to keep for the season wanted — all of them if that would be
  none.

  Nothing left for that season, while something was there, says the season we
  worked out is not the one these releases are named with: an entry title read
  wrong, or a show whose releases ignore seasons altogether. A guess must not
  be allowed to turn a found episode into "no sources", so the guess is the
  thing that gets dropped. What plays is still checked against what was asked
  for — `Laev.Episodes` holds that line — so this costs a few probes, never a
  wrong episode played.
  """
  def for_season(sources, wanted) when is_list(sources) and is_integer(wanted) do
    case Enum.filter(sources, &season_ok?(&1.name, wanted)) do
      [] -> sources
      kept -> kept
    end
  end

  @doc """
  Does this release name the season wanted — or at least not another one?

  A release that names no season at all is kept when it names one episode: the
  fansub naming of a single episode ("[Group] Show - 03") says nothing about a
  season, and it is very often the only way an episode exists.

  One that names neither — "[Cunnysseur] Cyberpunk Edgerunners [Dual-Audio]" —
  is a pack of some whole thing, and when a later season is wanted it is no
  evidence of holding that season. The cost of keeping it is silent: every
  season's files are numbered from one, so it hands over the *first* season's
  episode 3 under the name of this season's, which is what happened to
  *Cyberpunk: Edgerunners 2*. If it turns out to be all there is, `for_season/2`
  keeps it anyway.
  """
  def season_ok?(name, wanted) when is_binary(name) and is_integer(wanted) do
    case release_seasons(name) do
      [] -> wanted == 1 or names_single_episode?(name)
      seasons -> wanted in seasons
    end
  end

  # Every season a release name claims: "S02E03" → [2], a bare "S03" → [3],
  # "Season 2"/"2nd Season" → [2], a roman numeral carried over from the title
  # ("Overlord IV") → [4], and a range ("S01-S03", "[S01-02]") → all of them,
  # because a multi-season pack really does hold the episode and FilePick is
  # given the season to find it with.
  #
  # The numeral matters more than it looks: of the season-4 Overlord packs on
  # nyaa only one is named "S04" and the rest are "[ASW] Overlord IV (Batch)",
  # so reading S-forms alone would have thrown away every one of them.
  #
  # Capitals only. A numeral is written in capitals in a release name, while a
  # lowercase "v", "vi" or "ix" standing alone is as likely to be a word or a
  # group's tag — and the cost of reading one wrong is a pack dropped.
  defp release_seasons(name) do
    ranges =
      Regex.scan(~r/\bs0*(\d+)\s*[-~–]\s*s?0*(\d+)\b/i, name)
      |> Enum.flat_map(fn [_, from, to] ->
        from = String.to_integer(from)
        to = String.to_integer(to)
        if from <= to and to - from <= 20, do: Enum.to_list(from..to), else: []
      end)

    singles =
      [
        ~r/\bs(?:eason)?\s*0*(\d+)\s*e\d/i,
        ~r/\bseason\s*0*(\d+)\b/i,
        ~r/\b(\d+)(?:st|nd|rd|th)\s+season\b/i,
        ~r/\bs0*(\d+)\b/i
      ]
      |> Enum.flat_map(fn re ->
        case Regex.run(re, name) do
          [_, season] -> [String.to_integer(season)]
          _ -> []
        end
      end)

    romans =
      Regex.scan(~r/\b(I{2,3}|IV|IX|VI{0,3})\b/, name)
      |> Enum.map(fn [_, numeral] -> roman(numeral) end)

    Enum.uniq(ranges ++ singles ++ romans)
  end

  @doc """
  The season a picked anime entry's own title claims, or nil.

  MyAnimeList and Kitsu give each cour its own entry, and the entry's title is
  where its season number lives: "Season 2", "2nd Season", or just a trailing
  "2" or "II" — *Cyberpunk: Edgerunners 2*, *Overlord IV*. Reading only the
  first two was how a sequel came out as season 1 and played season 1's files.

  A bare trailing number counts only from 2 to 9. Anime entries are not named
  "Season 12", and a title that simply ends in a bigger number — *Area 88* — is
  named that, not numbered: taking 88 for a season would drop every release
  there is and find nothing at all.
  """
  @spec season_hint(String.t() | nil) :: pos_integer() | nil
  def season_hint(title) when is_binary(title) do
    title = String.trim(title)

    cond do
      m = Regex.run(~r/\bseason\s*(\d+)\b/i, title) -> String.to_integer(Enum.at(m, 1))
      m = Regex.run(~r/\b(\d+)(?:st|nd|rd|th)\s+season\b/i, title) -> String.to_integer(Enum.at(m, 1))
      m = Regex.run(~r/\s([2-9])$/, title) -> String.to_integer(Enum.at(m, 1))
      m = Regex.run(~r/\s(I{2,3}|IV|IX|VI{0,3})$/, title) -> roman(Enum.at(m, 1))
      true -> nil
    end
  end

  def season_hint(_title), do: nil

  defp roman(numeral) do
    case String.upcase(numeral) do
      "II" -> 2
      "III" -> 3
      "IV" -> 4
      "V" -> 5
      "VI" -> 6
      "VII" -> 7
      "VIII" -> 8
      "IX" -> 9
    end
  end

  # The season a search should hold releases to: what the caller knows, else
  # what the entry's title says, else the first — a base entry is season 1.
  defp wanted_season(nil), do: 1
  defp wanted_season(title), do: season_hint(title) || 1

  @doc """
  Does this release name look like a season pack rather than one episode?

  "Complete", "Season 2", a bare S01 with no episode after it, a 01-24 range.
  """
  def pack?(name) when is_binary(name), do: batch?(name)
  def pack?(_name), do: false

  defp batch?(name) do
    Regex.match?(~r/\bbatch|complete|\bseason\b|\bS\d+\b(?!E)|\d+\s*[-~]\s*\d+|\bvol\b/i, name)
  end

  # Does the name pin a single episode number (S01E12 / E12 / - 12 / _12_) at
  # all? The SxxExx form needs its own alternative: `\be` can't match the E in
  # "S01E07", where the preceding character is a digit and so no word boundary
  # exists — which used to make every streaming-rip release look episode-less
  # and sail through the wrong-episode filter.
  defp names_single_episode?(name) do
    Regex.match?(~r/\bs\d{1,2}e\d{1,3}\b|\be\d{1,3}\b|(?:^|[\s_\-\[])\d{1,3}(?:$|[\s_\-\]v])/i, name)
  end


  # Torrentio runs beside the text search, so a budget has to cover it too or
  # the option would mean nothing. A task past its time is left running, not
  # killed: the request is already in flight and the next search finds its
  # answer cached — the same bargain `collect/3` makes.
  @doc false
  def await_torrentio(task, nil), do: Task.await(task, 25_000)

  def await_torrentio(task, budget) when is_integer(budget) do
    case Task.yield(task, budget) do
      {:ok, answer} -> answer
      _ -> {[], [:no_answer]}
    end
  end

  # Does the release name mention this episode number as a standalone token
  # ("SAO - 01" yes; "S01" batch or "2012" no)?
  defp release_has_episode?(name, episode) do
    ep = Integer.to_string(episode)
    padded = String.pad_leading(ep, 2, "0")

    name
    |> String.downcase()
    |> then(&Regex.split(~r/[\s_\-.\[\]()]+/, &1))
    |> Enum.any?(fn tok ->
      tok in [ep, padded, "e#{ep}", "e#{padded}"] or Regex.match?(~r/^s\d+e0*#{episode}$/, tok)
    end)
  end

  defp anime_title(title) do
    title
    |> String.split(":", parts: 2)
    |> hd()
    |> String.trim()
  end

  # ── apibay (movies / live-action TV) ──────────────────────────────

  defp search_apibay(query) do
    case Req.get(indexer_req(@apibay, [q: query], @apibay_attempt_ms)) do
      {:ok, %{status: 200, body: body}} when is_list(body) ->
        {:ok,
         body
         |> Enum.reject(&(&1["info_hash"] == @empty_hash))
         |> Enum.map(fn t ->
           build_source(%{
             name: t["name"],
             provider: "ThePirateBay",
             hash: t["info_hash"],
             seeders: to_int(t["seeders"]),
             size: to_int(t["size"])
           })
         end)
         |> Enum.sort_by(&score/1, :desc)}

      {:ok, %{status: status}} ->
        {:error, {:apibay, status}}

      {:error, exception} ->
        {:error, exception}
    end
  end

  # ── nyaa (anime) ──────────────────────────────────────────────────

  defp search_nyaa(query) do
    # c=1_2 is "Anime - English-translated"; sort by seeders server-side.
    params = [page: "rss", q: query, c: "1_2", f: "0", s: "seeders", o: "desc"]

    # Retried, because one refusal used to lose the whole text search: both
    # episode queries go through here, and an anime search then falls back to
    # Torrentio alone — which for a show Torrentio has not got reads to the
    # user as "no sources" rather than "a site failed".
    case Req.get(indexer_req(@nyaa, params, @nyaa_attempt_ms)) do
      {:ok, %{status: 200, body: body}} when is_binary(body) ->
        {:ok, body |> parse_nyaa_rss() |> Enum.sort_by(&score/1, :desc)}

      {:ok, %{status: status}} ->
        {:error, {:nyaa, status}}

      {:error, exception} ->
        {:error, exception}
    end
  end

  # Nyaa's RSS is small and regular; pull each item's fields directly rather
  # than take on an XML dependency. infoHash/seeders/size live in the
  # `nyaa:` namespace.
  @doc """
  Nyaa's RSS, as releases. Every one of them is marked anime, because nyaa is
  an anime tracker — and that mark travels on the release itself rather than
  being passed down from the caller.
  """
  def parse_nyaa_rss(xml) do
    ~r/<item>(.*?)<\/item>/s
    |> Regex.scan(xml, capture: :all_but_first)
    |> Enum.map(fn [item] ->
      %{
        name: item |> field(~r{<title>(.*?)</title>}s) |> unescape(),
        provider: "Nyaa",
        hash: field(item, ~r{<nyaa:infoHash>(.*?)</nyaa:infoHash>}s),
        seeders: item |> field(~r{<nyaa:seeders>(.*?)</nyaa:seeders>}s) |> to_int(),
        size: item |> field(~r{<nyaa:size>(.*?)</nyaa:size>}s) |> parse_size()
      }
    end)
    |> Enum.reject(&(&1.hash == ""))
    |> Enum.map(&(&1 |> build_source() |> mark_anime()))
  end

  # ── torrentio (public aggregator; fronts many trackers, keyed by IMDb id) ──

  @doc "Torrentio sources for a movie, by IMDb id (e.g. \"tt2364582\")."
  def torrentio_movie(imdb_id), do: fetch_torrentio("movie/#{imdb_id}")

  @doc "Torrentio sources for a TV episode, by IMDb id + season + episode."
  def torrentio_series(imdb_id, season, episode), do: both_torrentios("series/#{imdb_id}:#{season}:#{episode}")

  @doc """
  Torrentio anime sources by Kitsu id — the anime-native path Torrentio
  supports (kitsu:ID:EPISODE, absolute numbering). This is what brings the
  big public/Russian trackers (Rutor etc.) into the anime flow that Nyaa and
  AnimeTosho don't carry. `{:ok, [source]}`; `{:ok, []}` when no kitsu id.
  """
  def torrentio_anime(nil, _episode), do: {:ok, []}

  def torrentio_anime(kitsu_id, episode),
    do: fetch_torrentio("series/kitsu:#{kitsu_id}:#{episode}") |> anime_results()

  @doc "Torrentio anime movie by Kitsu id."
  def torrentio_anime_movie(nil), do: {:ok, []}
  def torrentio_anime_movie(kitsu_id), do: fetch_torrentio("movie/kitsu:#{kitsu_id}") |> anime_results()

  # Anime is marked on the release itself, where it is found, rather than
  # passed down from whoever is watching: nyaa is an anime tracker and these
  # two Torrentio paths are keyed by a Kitsu id, so there is nothing to get
  # wrong. The mark then travels with the release into ranking, the picker and
  # the post-probe ordering without any caller having to carry it — which
  # matters because how a release's audio should be read depends on it.
  defp anime_results({:ok, sources}), do: {:ok, Enum.map(sources, &mark_anime/1)}
  defp anime_results(other), do: other

  defp mark_anime(source), do: Map.put(source, :anime, true)

  # Both of Torrentio's answers, merged.
  #
  # Asked through a debrid token it reports what that debrid can serve now;
  # asked plainly it reports everything there is, including torrents nobody has
  # cached yet — which laev can still play, because probing adds the magnet and
  # waits. Superjail's first season is eleven releases plainly and eight through
  # the token, and the three in between are three more chances for an episode
  # that would otherwise come up empty.
  #
  # It is also the retry: these are two requests to one service that throttles
  # when it is asked for a whole season in a row, and a run of them failing is
  # what left that show with no sources at all — the only other place laev looks
  # for a 2008 cartoon is a text search that finds one release.
  defp both_torrentios(path) do
    plain = Laev.Scope.async(fn -> fetch_torrentio(path, @torrentio) end)
    debrid = fetch_torrentio(path, torrentio_base())

    merged =
      [debrid, Task.await(plain, 30_000)]
      |> Enum.flat_map(fn
        {:ok, sources} -> sources
        _ -> []
      end)
      # The debrid answer comes first, so where both know a release it is the
      # one that keeps its cached flag.
      |> Enum.uniq_by(& &1.hash)

    case {merged, debrid} do
      # Nothing from either, and the debrid one had a reason: pass the reason
      # on rather than an empty list, which reads as "this does not exist".
      {[], {:error, _} = error} -> error
      {sources, _} -> {:ok, sources}
    end
  end

  defp fetch_torrentio(path, base \\ nil) do
    url = "#{base || torrentio_base()}/stream/#{path}.json"
    # Three tries, not one: it throttles under a run of requests — somebody
    # working through a season — and one refusal used to mean no sources.
    req = Req.new(url: url, retry: :transient, max_retries: 3, receive_timeout: 20_000)

    case Req.get(req) do
      {:ok, %{status: 200, body: %{"streams" => streams}}} when is_list(streams) ->
        {:ok, streams |> Enum.map(&torrentio_source/1) |> Enum.reject(&is_nil/1)}

      {:ok, %{status: status}} ->
        {:error, {:torrentio, status}}

      {:error, exception} ->
        {:error, exception}
    end
  end

  # With a debrid token, Torrentio's server pre-marks hashes it knows are
  # cached on the account's provider ("[RD+]" vs "[RD download]") — the same
  # signal Stremio users see. Those sources are near-guaranteed instant plays,
  # so they get ranked to the top.
  defp torrentio_base do
    case Laev.Scope.get(:rd_token) do
      token when is_binary(token) and token != "" -> "#{@torrentio}/realdebrid=#{token}"
      _ -> @torrentio
    end
  end

  # A Torrentio stream's `title` is "<release name>\n👤 <seeders> 💾 <size> ⚙️ <tracker>".
  defp torrentio_source(%{"infoHash" => hash} = s) when is_binary(hash) and hash != "" do
    parse_torrentio(s, hash, false)
  end

  # Debrid-configured Torrentio omits infoHash; the hash is in the resolve URL.
  defp torrentio_source(%{"url" => url} = s) when is_binary(url) do
    case Regex.run(~r"/realdebrid/[^/]+/([0-9a-fA-F]{40})", url) do
      [_, hash] -> parse_torrentio(s, hash, String.starts_with?(s["name"] || "", "[RD+"))
      _ -> nil
    end
  end

  defp torrentio_source(_), do: nil

  defp parse_torrentio(s, hash, cached) do
    title = s["title"] || s["name"] || ""
    name = title |> String.split("\n") |> List.first() |> String.trim()

    provider =
      case Regex.run(~r/⚙️\s*([^\n]+)/u, title) do
        [_, p] -> "Torrentio/" <> String.trim(p)
        _ -> "Torrentio"
      end

    build_source(%{
      name: if(name == "", do: hash, else: name),
      provider: provider,
      hash: hash,
      seeders: torrentio_int(title, ~r/👤\s*(\d+)/u),
      size: torrentio_size(title)
    })
    |> Map.put(:cached, cached)
    |> Map.put(:langs, torrentio_langs(title))
  end

  # Torrentio's third title line carries audio languages as flag emoji
  # ("🇬🇧 / 🇮🇹") — parsed server-side from the actual file/track lists, so
  # it's more reliable than filename regexes. Flags are regional-indicator
  # pairs; map country → language code.
  @flag_langs %{
    "GB" => "en", "US" => "en", "IT" => "it", "ES" => "es", "MX" => "es",
    "FR" => "fr", "DE" => "de", "RU" => "ru", "JP" => "ja", "KR" => "ko",
    "CN" => "zh", "TW" => "zh", "BR" => "pt", "PT" => "pt", "PL" => "pl",
    "NL" => "nl", "SE" => "sv", "NO" => "no", "DK" => "da", "FI" => "fi",
    "GR" => "el", "TR" => "tr", "SA" => "ar", "AE" => "ar", "IL" => "he",
    "IN" => "hi", "TH" => "th", "VN" => "vi", "UA" => "uk", "RO" => "ro",
    "BG" => "bg", "RS" => "sr", "HR" => "hr", "CZ" => "cs", "SK" => "sk",
    "HU" => "hu", "ID" => "id", "MY" => "ms", "PH" => "tl", "LT" => "lt",
    "LV" => "lv", "EE" => "et"
  }

  defp torrentio_langs(title) do
    ~r/[\x{1F1E6}-\x{1F1FF}]{2}/u
    |> Regex.scan(title)
    |> Enum.map(fn [flag] ->
      country = flag |> String.to_charlist() |> Enum.map(&(&1 - 0x1F1E6 + ?A)) |> List.to_string()
      Map.get(@flag_langs, country, String.downcase(country))
    end)
    |> Enum.uniq()
  end

  defp torrentio_int(title, regex) do
    case Regex.run(regex, title) do
      [_, n] -> to_int(n)
      _ -> 0
    end
  end

  defp torrentio_size(title) do
    case Regex.run(~r/💾\s*([\d.]+)\s*(GB|MB|GiB|MiB|KB|KiB)/u, title) do
      [_, num, unit] ->
        {value, _} = Float.parse(num)
        trunc(value * unit_multiplier(unit))

      _ ->
        0
    end
  end

  # ── torznab (Jackett / Prowlarr; fronts many indexers) ────────────

  defp search_torznab(query) do
    url = "#{String.trim_trailing(jackett_url(), "/")}/api/v2.0/indexers/#{jackett_indexer()}/results/torznab/api"
    params = [apikey: jackett_key(), t: "search", q: query]

    case Req.get(Req.new(url: url, params: params, retry: false, receive_timeout: 25_000)) do
      {:ok, %{status: 200, body: body}} when is_binary(body) ->
        {:ok, parse_torznab(body)}

      {:ok, %{status: status}} ->
        {:error, {:torznab, status}}

      {:error, exception} ->
        {:error, exception}
    end
  end

  # Torznab is RSS with `<torznab:attr name=".." value=".."/>` extras. Parse it
  # the same regex way as Nyaa; the infohash comes from an attr or the magnet.
  defp parse_torznab(xml) do
    ~r/<item>(.*?)<\/item>/s
    |> Regex.scan(xml, capture: :all_but_first)
    |> Enum.map(fn [item] ->
      %{
        name: item |> field(~r{<title>(.*?)</title>}s) |> unescape(),
        provider: "Jackett",
        hash: torznab_hash(item),
        seeders: item |> torznab_attr("seeders") |> to_int(),
        size: torznab_size(item)
      }
    end)
    |> Enum.reject(&(&1.hash == ""))
    |> Enum.map(&(&1 |> build_source() |> mark_anime()))
  end

  defp torznab_hash(item) do
    case torznab_attr(item, "infohash") do
      "" -> item |> torznab_attr("magneturl") |> extract_btih()
      hash -> normalize_infohash(hash)
    end
  end

  defp extract_btih(magnet) do
    case Regex.run(~r/urn:btih:([0-9A-Za-z]+)/, magnet) do
      [_, hash] -> normalize_infohash(hash)
      _ -> ""
    end
  end

  defp torznab_attr(item, name) do
    case Regex.run(~r/<torznab:attr\s+name="#{name}"\s+value="([^"]*)"/, item) do
      [_, value] -> value
      _ -> ""
    end
  end

  defp torznab_size(item) do
    case Regex.run(~r/<size>(\d+)<\/size>/, item) do
      [_, n] -> to_int(n)
      _ -> item |> torznab_attr("size") |> to_int()
    end
  end

  # Normalize an infohash to lowercase hex so hashes dedup across indexers
  # (some Torznab indexers emit base32 magnet hashes).
  defp normalize_infohash(hash) do
    hash = String.trim(hash)

    cond do
      Regex.match?(~r/^[0-9a-fA-F]{40}$/, hash) ->
        String.downcase(hash)

      Regex.match?(~r/^[A-Za-z2-7]{32}$/, hash) ->
        case Base.decode32(String.upcase(hash), padding: false) do
          {:ok, bin} -> Base.encode16(bin, case: :lower)
          :error -> String.downcase(hash)
        end

      true ->
        String.downcase(hash)
    end
  end

  defp field(text, regex) do
    case Regex.run(regex, text, capture: :all_but_first) do
      [value] -> String.trim(value)
      _ -> ""
    end
  end

  defp unescape(text) do
    text
    |> String.replace("&amp;", "&")
    |> String.replace(["&#39;", "&apos;"], "'")
    |> String.replace(["&#34;", "&quot;"], "\"")
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
  end

  defp parse_size(str) do
    case Regex.run(~r/([\d.]+)\s*(GiB|MiB|KiB|GB|MB|KB|B)/i, str) do
      [_, num, unit] ->
        {value, _} = Float.parse(num)
        trunc(value * unit_multiplier(unit))

      _ ->
        0
    end
  end

  defp unit_multiplier(unit) do
    case String.upcase(unit) do
      "GIB" -> 1_073_741_824
      "GB" -> 1_000_000_000
      "MIB" -> 1_048_576
      "MB" -> 1_000_000
      "KIB" -> 1_024
      "KB" -> 1_000
      _ -> 1
    end
  end

  # ── shared: build / rank / parse ──────────────────────────────────

  defp build_source(%{name: name, hash: hash, seeders: seeders, size: size} = attrs) do
    %{
      name: name,
      provider: attrs[:provider],
      hash: String.downcase(hash),
      magnet: magnet(hash, name),
      seeders: seeders,
      size: size,
      size_human: human_size(size),
      resolution: detect(name, resolution_patterns()),
      codec: detect(name, codec_patterns()),
      source: detect(name, source_patterns()),
      audio: detect(name, audio_patterns()),
      lang: detect_lang(name),
      cached: false
    }
  end

  @doc """
  Which of a title's other names are safe to accept, given its primary one.

  Regional titles are mostly a gift — a film uploaded as "Corredora" or
  "Le Fabuleux Destin d'Amélie Poulain" is still the film. But TMDB lists
  "The Runner" as the US title of a *Greek* 2026 film called Runner, and
  accepting that hands back every release of the other 2026 film called The
  Runner — the exact confusion this is all here to end.

  So an alternative name that is the primary one plus or minus a leading
  article is dropped. It cannot be told apart from the neighbouring title,
  and the primary name is the one the user picked.
  """
  def acceptable_titles(primary, others) when is_binary(primary) and is_list(others) do
    base = article_stripped(primary)

    kept =
      Enum.reject(others, fn other ->
        compact(other) != compact(primary) and article_stripped(other) == base
      end)

    [primary | kept]
  end

  @articles ~w(the a an le la les el los las il lo der die das)

  defp article_stripped(title) do
    case String.split(normalize_title(title), " ", parts: 2) do
      [first, rest] when first in @articles -> String.replace(rest, " ", "")
      _ -> compact(title)
    end
  end

  @doc "The resolution a release name claims, or nil when it doesn't say."
  def resolution_of(name) when is_binary(name), do: detect(name, resolution_patterns())
  def resolution_of(_name), do: nil

  @doc """
  Highest picture first — the ladder a resolution ceiling is measured against.
  """
  def resolutions, do: ["2160p", "1080p", "720p", "480p"]

  @doc """
  Is this release at or below `cap`?

  An untagged release passes. Most of a real list carries no resolution in the
  name, and a missing tag is not evidence of 4K — refusing them would throw
  away more than it protects.
  """
  def resolution_at_most?(_resolution, nil), do: true
  def resolution_at_most?(nil, _cap), do: true

  def resolution_at_most?(resolution, cap) do
    ladder = resolutions()

    case {Enum.find_index(ladder, &(&1 == resolution)), Enum.find_index(ladder, &(&1 == cap))} do
      {nil, _} -> true
      {_, nil} -> true
      {res, ceiling} -> res >= ceiling
    end
  end

  @doc "The sources at or below `cap`, order untouched."
  def at_most(sources, cap), do: Enum.filter(sources, &resolution_at_most?(&1.resolution, cap))

  @doc """
  A title spelled the way indexers spell it: accents folded to plain letters
  and anything still outside ASCII dropped, because that is what uploaders
  type — "Amélie" is uploaded as "Amelie", and searching the accented form
  finds none of it. Falls back to the title unchanged when folding leaves
  nothing, as it does for a title written in another script.
  """
  def query_title(title) when is_binary(title) do
    folded =
      title
      |> String.normalize(:nfd)
      |> String.replace(~r/[\x{0300}-\x{036f}]/u, "")
      |> String.replace(~r/[^\x00-\x7f]/u, " ")
      |> String.replace(~r/\s+/, " ")
      |> String.trim()

    if folded == "", do: title, else: folded
  end

  def query_title(title), do: title

  @doc """
  Does this release name actually name this title?

  2026 gave us both *Runner* and *The Runner*, and a text indexer asked for
  one hands back the other — every public source for "Runner 2026" is in fact
  The Runner. So the test is exact: the part of the name before the release
  year (or the SxxEyy tag, for a show) must BE the title. A leading article
  makes it a different film, not a near-enough match, which is the point.

  `titles` is every name the title legitimately goes by — TMDB's own, plus
  its original-language one, since a foreign release is named in its own
  language and is still the right film. Any of them matching is a match.

  Anything the name gives no grounds to judge is let through: no year or
  season tag in it, or titles that all normalise to nothing, as a Japanese
  one does. This is here to tell two titles apart, not to police naming.
  """
  def release_ok?(name, titles, year, kind \\ :movie)

  def release_ok?(name, titles, year, kind) when is_binary(name) and is_list(titles) do
    wanted = titles |> Enum.map(&compact/1) |> Enum.reject(&(&1 == ""))
    candidates = release_titles(name, kind)

    cond do
      wanted == [] -> true
      candidates == [] -> true
      Enum.any?(candidates, fn {cand, y} -> compact(cand) in wanted and year_close?(y, year) end) -> true
      true -> multi_title?(name, wanted, year, kind)
    end
  end

  def release_ok?(name, title, year, kind) when is_binary(title),
    do: release_ok?(name, [title], year, kind)

  def release_ok?(_name, _titles, _year, _kind), do: true

  # Releases that carry a show's name in several languages at once, separated
  # by slashes: "Супертюрьма! / Тюряга / Superjail! / Сезон: 1 / Серии: 1-10".
  # The title is in there exactly, just not first, and reading only the start
  # of the name threw away every Russian release of an English show — three or
  # four per episode on a catalogue where those are most of what exists.
  #
  # Each segment is read as a release name of its own and has to match exactly,
  # the same test as before, so this cannot turn "The Runner" into "Runner":
  # that name has no slashes and one segment, which is where it already failed.
  defp multi_title?(name, wanted, year, kind) do
    name
    |> String.split("/")
    |> Enum.drop(1)
    |> Enum.any?(fn segment ->
      segment = String.trim(segment)

      # A segment that is nothing but the title carries no year or season to
      # read a boundary from, so it is compared as it stands. Exactly, which
      # is what keeps this from accepting a name that merely contains another.
      compact(segment) in wanted or
        segment
        |> release_titles(kind)
        |> Enum.any?(fn {cand, y} -> compact(cand) in wanted and year_close?(y, year) end)
    end)
  end

  # Where the title stops in a release name. A film's name is followed by its
  # year; a show's by a season/episode tag, a year, or both — so every
  # boundary is tried, which is what lets "Doctor Who 2005 S01E01" read as
  # "doctor who" as well as "doctor who 2005".
  @movie_boundary ~r/\b(?:19|20)\d{2}\b/
  @tv_boundary ~r/\b(?:(?:19|20)\d{2}|s\d{1,2}(?:e\d{1,3})?|season[\s.]*\d{1,2})\b/i

  # Country tags belong to the release, not the title: "The Office US" is
  # still The Office, and TMDB doesn't carry the suffix.
  @country_tags ~w(us uk gb au ca nz ie)

  defp release_titles(name, kind) do
    cleaned = strip_site_tags(name)
    boundary = if kind == :tv, do: @tv_boundary, else: @movie_boundary

    boundary
    |> Regex.scan(cleaned, return: :index)
    |> Enum.flat_map(fn [{at, len}] ->
      candidate = normalize_title(String.slice(cleaned, 0, at))
      year = year_int(String.slice(cleaned, at, len))

      [{candidate, year} | without_country_tag(candidate, year)]
    end)
    |> Enum.reject(fn {cand, _year} -> cand == "" end)
    |> Enum.uniq()
  end

  defp without_country_tag(candidate, year) do
    case String.split(candidate, " ") do
      parts when length(parts) > 1 ->
        if List.last(parts) in @country_tags,
          do: [{parts |> Enum.drop(-1) |> Enum.join(" "), year}],
          else: []

      _ ->
        []
    end
  end

  # Trackers stamp their own name on the front: "www.Tracker.com - Runner
  # 2026". Strip those before reading the title, or every one of them looks
  # like a different title.
  @site_tag ~r/\A\s*(?:www\.[^\s]+\s*[-–—]?\s*|\[[^\]]*\]\s*|\{[^}]*\}\s*)/i

  defp strip_site_tags(name) do
    case Regex.replace(@site_tag, name, "") do
      ^name -> name
      stripped -> strip_site_tags(stripped)
    end
  end

  defp normalize_title(text) when is_binary(text) do
    text
    # Decompose, then drop the combining marks: "Amélie" and a release that
    # calls it "Amelie" have to land on the same letters.
    |> String.normalize(:nfd)
    |> String.replace(~r/[\x{0300}-\x{036f}]/u, "")
    |> String.downcase()
    |> String.replace("&", " and ")
    |> String.replace(~r/[^a-z0-9]+/u, " ")
    |> String.trim()
  end

  defp normalize_title(_text), do: ""

  # Compared without spaces at all, because release names disagree about
  # them: "d'Amélie" is written "d.Amelie", "Spider-Man" is "Spider.Man",
  # "WALL·E" is "WALL-E". Words still can't be added or dropped, so "The
  # Runner" and "Runner" stay different titles.
  defp compact(text), do: text |> normalize_title() |> String.replace(" ", "")

  # Release years drift by one against TMDB (festival vs wide release), but
  # not by five: a same-named film a decade apart is a different film. A
  # season tag carries no year, and judges nothing.
  defp year_close?(nil, _year), do: true

  defp year_close?(release_year, year) do
    case year_int(year) do
      nil -> true
      wanted -> abs(release_year - wanted) <= 1
    end
  end

  defp year_int(year) when is_integer(year), do: year

  defp year_int(year) when is_binary(year) do
    case Integer.parse(year) do
      {n, _} when n >= 1900 and n <= 2099 -> n
      _ -> nil
    end
  end

  defp year_int(_year), do: nil

  @doc "Wrap a torrent already downloaded in the debrid account as a top-ranked source."
  def account_source(%{name: name, hash: hash, size: size}) do
    build_source(%{name: name, hash: hash, seeders: 0, size: size})
    |> Map.put(:cached, :library)
  end

  # More than one audio language. "Dual-Audio", "Dual Audio", "DualAudio",
  # "MULTi", a bare "DUAL" — all of them say the dub is in the file beside the
  # original.
  #
  # What it must *not* read is "Multi-Subs", which says the opposite: that the
  # audio is one language and the subtitles are many. Nearly every release that
  # carries a dub says so twice ("[Dual-Audio][Multi-Subs]"), so the subtitle
  # form was free to be read as audio, and a sub-only release ranked as if it
  # held a dub.
  @multi_audio ~r/\b(?:multi|dual)[\s._-]?audio\b|\b(?:multi|dual)\b(?![\s._-]*subs?\b)/i

  # A dub, named as one: "[English Dub]", "Dubbed", a bare "Dub".
  @dub ~r/\bdub(?:bed|s)?\b/i

  # Release-name language tags. `nil` means untagged, which in practice means
  # English on the indexers we query; "multi" covers dual-audio releases.
  @lang_detect [
    {"it", ~r/\b(ita|italian)\b/i},
    {"es", ~r/\b(spanish|espanol|castellano|latino|esp)\b/i},
    {"fr", ~r/\b(french|truefrench|vostfr|vff|vfq|vf)\b/i},
    {"de", ~r/\b(german|deutsch)\b/i},
    # MVO/AVO/DVO are Russian voice-over markers; LostFilm/NewStudio/HDRezka
    # are the big Russian dub groups (their releases often have no Cyrillic
    # in the filename).
    {"ru", ~r/\b(rus|russian|lostfilm|newstudio|hdrezka|mvo|avo|dvo)\b/i},
    {"hi", ~r/\b(hindi)\b/i},
    {"multi", @multi_audio}
  ]
  @english ~r/\b(eng|english)\b/i

  defp detect_lang(name) do
    found = Enum.find_value(@lang_detect, fn {code, re} -> Regex.match?(re, name) && code end)

    cond do
      # Cyrillic-titled releases (Rutracker etc.) usually default to a Russian
      # dub even when the name mentions "Eng" tracks — treat as Russian.
      Regex.match?(~r/\p{Cyrillic}/u, name) -> "ru"
      found == nil -> nil
      found == "multi" -> "multi"
      Regex.match?(@english, name) -> "multi"
      true -> found
    end
  end

  @doc "True when the browser can decode this audio codec directly (no transcode needed)."
  def browser_audio?(%{audio: audio}), do: audio in [nil, "AAC", "Opus", "FLAC"]

  defp magnet(info_hash, name) do
    trackers = Enum.map_join(@trackers, &"&tr=#{URI.encode_www_form(&1)}")
    "magnet:?xt=urn:btih:#{info_hash}&dn=#{URI.encode_www_form(name)}#{trackers}"
  end

  # Seeders dominate; nudge toward 1080p, browser-friendly h264, and
  # audio Chrome can actually decode (DTS/TrueHD play silently in-browser).
  # Ordering, best-first (the way Stremio/Torrentio present sources):
  #   1. torrents already in the user's debrid account (instant, guaranteed)
  #   2. hashes Torrentio confirms as provider-cached (near-guaranteed)
  #   3. resolution tier (2160p > 1080p > 720p), bigger file breaking ties
  #      (size is the honest bitrate signal; seeders don't matter for playback
  #      once a debrid provider has the file)
  # Releases tagged with a language other than the preferred one (default
  # English; dual/multi audio is fine) sink below everything else.
  @doc """
  Pick one page of sources to probe, sampled across resolution tiers.

  Strictly taking the top of the ranking gives a wall of 2160p — someone
  who wants 1080p would have to probe (and rate-limit) through every 4K
  release before the first 1080p is even checked. Each page instead takes
  the best few from each tier (3× 2160p, 3× 1080p, 1× 720p), backfilling
  the remaining slots by overall rank. Returns `{page, rest}`; the page
  keeps the overall ranking order, so cached/library releases still lead.
  """
  @page_quotas [{"2160p", 3}, {"1080p", 3}, {"720p", 1}]

  def probe_page(sources, size) do
    by_tier = Enum.group_by(sources, & &1.resolution)

    quota =
      @page_quotas
      |> Enum.flat_map(fn {tier, n} -> by_tier |> Map.get(tier, []) |> Enum.take(n) end)
      |> MapSet.new(& &1.hash)

    backfill =
      sources
      |> Enum.reject(&MapSet.member?(quota, &1.hash))
      |> Enum.take(max(size - MapSet.size(quota), 0))
      |> MapSet.new(& &1.hash)

    chosen = MapSet.union(quota, backfill)
    {page, rest} = Enum.split_with(sources, &MapSet.member?(chosen, &1.hash))
    {page, rest}
  end

  @doc false
  def rank(sources), do: rank(sources, [])

  @doc """
  Rank releases, best first, with the filtering a caller wants done *before*
  anything is checked rather than after.

    * `max_resolution:` — drop anything above it. A browser on a laptop cannot
      play a 4K re-encode in real time, and probing forty releases to then
      discard the big ones wastes the probing.
    * `strict_audio:` — keep only releases that could carry *audio* in that
      language. Subtitles do not count: somebody learning French needs French
      speech, and a French subtitle track on a Japanese dub is not that.

      "Could" is the operative word, and it is `maybe_audio_in?/2`: a release
      whose tracks have not been read is kept when its name leaves the question
      open, and dropped when the name settles it. For anime that is the
      difference between a list worth probing and three rounds that cannot
      succeed — an untagged anime release is the original, so where a dub is
      wanted, nothing about it is unknown. One traced play spent 40 seconds and
      16 probes on releases that could not have been the dub.
    * `anime: true` — read these releases as anime: untagged audio is the
      original rather than English, and a dub or a dual-audio release outranks
      it when a dub is what was asked for. Releases laev found through its own
      anime paths carry this already; the option is for a caller holding
      releases from somewhere else, or ones rebuilt from storage.

  A film whose tracks have not been read is kept: untagged means English on
  these indexers, so there is nothing to go on and throwing it away would leave
  nothing to examine. An anime release is read differently — see
  `maybe_audio_in?/2`.
  """
  def rank(sources, opts) when is_list(opts) do
    sources
    |> marked_anime(Keyword.get(opts, :anime, false))
    |> filter_resolution(Keyword.get(opts, :max_resolution))
    |> filter_audio(Keyword.get(opts, :strict_audio))
    |> Enum.sort_by(&score/1, :desc)
  end

  defp filter_resolution(sources, nil), do: sources
  defp filter_resolution(sources, cap), do: at_most(sources, cap)

  defp filter_audio(sources, nil), do: sources
  defp filter_audio(sources, lang), do: Enum.filter(sources, &maybe_audio_in?(&1, lang))

  @doc """
  Does this release's audio carry `lang`?

  `true`, `false`, or `nil` when nothing is known about its tracks yet — and
  that third answer is the point. A release laev has not opened has no track
  list, and treating that as "no" would reject everything before anything could
  be examined; treating it as "yes" would promise a language nobody has
  checked. The caller decides which risk it wants.
  """
  def audio_in?(source, lang) when is_binary(lang) do
    wanted = Laev.Config.normalise_lang(lang)

    case audio_langs(source) do
      [] -> nil
      langs -> Enum.any?(langs, &(&1 == wanted))
    end
  end

  def audio_in?(_source, _lang), do: nil

  @doc """
  *Could* this release carry audio in `lang`?

  `audio_in?/2` answers from what is known — the file's tracks, the indexer's
  list — and says `nil` when nothing is. That third answer is the one worth
  reading for anime, where the name very often says what the indexer did not:
  "[English Dub]", "Dual-Audio", "MULTi", a list like "ENG.ITA.JAP".

  So: `true` when the audio is known to carry it, `false` when the audio is
  known not to — the name cannot overrule a file that has been opened — and
  otherwise whether the name leaves it open. An untagged anime release is the
  Japanese original, so for a dub that is `false`, which is the point: it is
  what tells a caller that probing more of the same list cannot find one.
  Before this, roki carried a copy of laev's `@multi_audio` and `@dub` regexes
  to work that out.

      iex> Laev.Sources.maybe_audio_in?(%{name: "[Yameii] Show - S01E06 [English Dub]"}, "en")
      true

      iex> Laev.Sources.maybe_audio_in?(%{name: "[Group] Show - 06 (1080p)", anime: true}, "en")
      false

      iex> Laev.Sources.maybe_audio_in?(%{name: "Heat.1995.1080p.BluRay.x264"}, "en")
      true
  """
  @spec maybe_audio_in?(map(), String.t()) :: boolean()
  def maybe_audio_in?(source, lang) when is_binary(lang) do
    wanted = Laev.Config.normalise_lang(lang)

    case audio_in?(source, wanted) do
      true ->
        true

      false ->
        false

      nil ->
        could_by_name?(source, wanted)
    end
  end

  def maybe_audio_in?(_source, _lang), do: false

  # Nothing read: does the *name* leave it open? An anime release is held to
  # the original when it says nothing, a film to nothing at all — see
  # `audio_claims/2`. Either way a name claiming several languages leaves it
  # open, and a name claiming one other language does not.
  defp could_by_name?(source, wanted) do
    untagged = if Map.get(source, :anime), do: [@original], else: []
    {claims, multi?} = audio_claims(source, untagged)

    multi? or claims == [] or wanted in claims
  end

  # The languages of a release's audio, normalised. `tracks` is what a probe of
  # the file itself found; `langs` is what the indexer claimed, which is about
  # the release and not only about its audio — so it is only consulted when
  # nothing better exists.
  defp audio_langs(%{tracks: %{audio: audio}}) when is_list(audio) and audio != [] do
    audio
    |> Enum.map(&Laev.Config.normalise_lang(&1[:lang] || &1["lang"] || ""))
    |> Enum.reject(&(&1 in [nil, ""]))
  end

  defp audio_langs(%{langs: langs}) when is_list(langs) and langs != [],
    do: langs |> Enum.map(&Laev.Config.normalise_lang/1) |> Enum.reject(&(&1 in [nil, ""]))

  defp audio_langs(_source), do: []

  defp marked_anime(sources, true), do: Enum.map(sources, &mark_anime/1)
  defp marked_anime(sources, _false), do: sources

  @doc """
  Order already-probed `{source, stream}` pairs, best first. Takes `anime:`
  like `rank/2`.
  """
  def rank_playable(pairs, opts \\ []) do
    anime? = Keyword.get(opts, :anime, false)

    Enum.sort_by(
      pairs,
      fn {source, _stream} -> score(if anime?, do: mark_anime(source), else: source) end,
      :desc
    )
  end

  defp score(source) do
    tier =
      case source.resolution do
        "2160p" -> 3
        "1080p" -> 2
        "720p" -> 1
        _ -> 0
      end

    cached_boost =
      case Map.get(source, :cached) do
        :library -> 2_000_000_000_000_000
        true -> 1_000_000_000_000_000
        _ -> 0
      end

    # A cam is never the pick when a proper release exists at the same
    # resolution: half-tier penalty sinks cams below every proper release
    # in their tier (still above the tier below — a 4K cam beats nothing
    # into 1080p territory it doesn't deserve, and cams stay selectable).
    cam_penalty = if source.source == "CAM", do: -600_000_000_000_000, else: 0

    # ~1PB per tier step keeps tiers dominant over any real file size.
    cached_boost + lang_score(source) + cam_penalty +
      tier * 1_000_000_000_000_000 + (source.size || 0)
  end

  # Wrong-language releases sink far below everything. With a non-English
  # preference (LAEV_LANG=ru etc.), releases explicitly tagged with that
  # language get a half-tier boost — dubs float above untagged (≈ English)
  # releases inside each resolution tier — and multi/dual gets half that.
  # An English preference keeps the neutral behavior: untagged already is
  # English in practice, so there's nothing to boost over.
  # Boosts are whole-tier-sized (>= @tier so they can outrank resolution) —
  # when the user sets a non-English language, releases in that language (or
  # dual/multi, which contain it) should sort ABOVE a higher-res release that
  # doesn't have it. A dedicated single-language match beats multi; a release
  # in a *different* named language sinks far below everything.
  @tier 1_000_000_000_000_000
  @lang_exact 8 * @tier
  @lang_multi 6 * @tier
  @lang_wrong -10_000_000_000_000_000

  # Anime is its own case: a release that says nothing about its audio is the
  # Japanese original, not English. See `anime_lang_score/1`.
  defp lang_score(source) do
    if Map.get(source, :anime), do: anime_lang_score(source), else: film_lang_score(source)
  end

  defp film_lang_score(source) do
    preferred = Laev.Config.lang()
    langs = Map.get(source, :langs) || []
    # Real subtitle tracks (probed on RD). A file you can watch with your
    # subtitles isn't a wrong-language release — Japanese audio with English
    # subs is the normal anime case — so it stays neutral instead of sinking.
    subs_ok? = subs_match?(source)

    cond do
      preferred == "en" ->
        # English default: untagged (≈English) and multi are neutral, only a
        # wrong named language sinks — no boosting to reorder resolution.
        cond do
          langs != [] and "en" in langs -> 0
          langs != [] and subs_ok? -> 0
          langs != [] -> @lang_wrong
          Map.get(source, :lang) in [nil, "multi", "en"] -> 0
          true -> @lang_wrong
        end

      # Torrentio's parsed language list (or RD's real tracks) is
      # authoritative when present.
      langs != [] ->
        cond do
          preferred in langs and length(langs) == 1 -> @lang_exact
          preferred in langs -> @lang_multi
          subs_ok? -> 0
          true -> @lang_wrong
        end

      true ->
        case Map.get(source, :lang) do
          ^preferred -> @lang_exact
          "multi" -> @lang_multi
          nil -> 0
          _ -> @lang_wrong
        end
    end
  end

  # Half a tier: within a resolution, the original with subtitles you can read
  # beats one that has not been looked at. Not a whole tier, because an
  # untagged release almost always ships those subtitles too — the difference
  # is that this one has been opened and checked.
  @lang_subs div(@tier, 2)

  # Anime, where the untagged case is the opposite of a film's.
  #
  # An untagged film on these indexers is English. An untagged *anime* release
  # is the Japanese original with subtitles — so reading it as English made a
  # Japanese-audio release the equal of an "[English Dub]" one, and with
  # English preferred there was no boost for either, so resolution and seeders
  # decided. Of the 39 releases for Overgeared S01E06, eight said their audio
  # in the name and not one of them could outrank the release that said
  # nothing.
  #
  # So the audio is read from whatever is known — the file's own tracks, then
  # the indexer's list, then the name — and scored against what was asked for:
  #
  #   * exactly the language wanted (a dub, or the original to someone who
  #     wants the original) — the top boost;
  #   * the language wanted among others (dual-audio, multi) — below that, and
  #     still above any resolution;
  #   * the original when something else was wanted — not wrong, just not the
  #     dub: neutral, or half a tier up if its subtitles have been read and are
  #     the ones wanted;
  #   * some third language and nothing else — sunk, as for a film.
  defp anime_lang_score(source) do
    preferred = Laev.Config.lang()
    {claims, multi?} = anime_audio(source)

    cond do
      claims == [preferred] -> @lang_exact
      preferred in claims -> @lang_multi
      multi? -> @lang_multi
      claims == [@original] and subs_match?(source) -> @lang_subs
      claims == [@original] -> 0
      true -> @lang_wrong
    end
  end

  # What a release's audio is, and whether it claims to hold several languages.
  #
  # Read tracks and an indexer's list are about the audio and are taken as
  # they are. A name is read only when neither exists, and then a dub tag, a
  # dual/multi tag and a language tag are each worth more than the silence
  # that used to be read as English.
  defp anime_audio(source), do: audio_claims(source, [@original])

  # The same reading for a film, except in the one case that differs: a film
  # whose name says nothing about its audio tells us nothing — untagged means
  # English on these indexers, and English is what most callers want — while an
  # untagged *anime* release is positively the Japanese original.
  defp audio_claims(source, untagged) do
    name = Map.get(source, :name) || ""

    case audio_langs(source) do
      [] ->
        cond do
          lang = dub_lang(name) -> {[lang], false}
          multi_named?(name) -> {[@original, "en"], true}
          code = detect_lang(name) -> {[code], false}
          true -> {untagged, false}
        end

      known ->
        {known, false}
    end
  end

  # Does the name say the file holds more than one audio language? Either by
  # saying so ("Dual-Audio") or by listing them ("ENG.ITA.JAP", which
  # `detect_lang/1` already reduces to "multi").
  defp multi_named?(name) do
    Regex.match?(@multi_audio, name) or detect_lang(name) == "multi"
  end

  # The language a release says it is dubbed into. A named one if the name says
  # which ("ITA Dub"), and otherwise English: a bare "Dub" or "[Dubbed]" on the
  # trackers laev queries is the English dub — that is what Yameii, AnoZu and
  # ToonsHub publish. Nil for a dual-audio release that also says "dub", so it
  # is read as the dual-audio release it is.
  defp dub_lang(name) do
    if Regex.match?(@dub, name) do
      case detect_lang(name) do
        nil -> "en"
        "multi" -> nil
        code -> code
      end
    end
  end

  defp subs_match?(source) do
    case {Laev.Config.subs_lang(), Map.get(source, :subs)} do
      {nil, _} -> false
      {_, nil} -> false
      {want, subs} -> want in subs
    end
  end

  defp detect(name, patterns) do
    Enum.find_value(patterns, fn {label, regex} ->
      if Regex.match?(regex, name), do: label
    end)
  end

  defp resolution_patterns do
    [{"2160p", ~r/2160p|4k/i}, {"1080p", ~r/1080p/i}, {"720p", ~r/720p/i}, {"480p", ~r/480p/i}]
  end

  defp codec_patterns do
    [{"h265", ~r/x265|h\.?265|hevc/i}, {"av1", ~r/\bav1\b/i}, {"h264", ~r/x264|h\.?264|avc/i}]
  end

  defp audio_patterns do
    [
      {"TrueHD", ~r/true-?hd/i},
      {"DTS", ~r/\bdts\b|dts-?hd|dts-?x/i},
      {"Atmos", ~r/atmos/i},
      {"FLAC", ~r/\bflac\b/i},
      {"DDP", ~r/\bddp|dd\+|e-?ac-?3/i},
      {"AC3", ~r/\bac-?3\b|\bdd5\.1\b|\bdd\b/i},
      {"AAC", ~r/\baac/i},
      {"Opus", ~r/\bopus/i}
    ]
  end

  defp source_patterns do
    [
      {"BluRay", ~r/blu-?ray|bdrip|brrip|bd\b/i},
      {"WEB", ~r/web-?dl|webrip|\bweb\b/i},
      {"HDTV", ~r/hdtv/i},
      {"CAM", ~r/\bcam\b|camrip|hd-?cam|telesync|hd-?ts|\bts\b|telecine|hq-?cam/i}
    ]
  end

  defp human_size(bytes) when bytes >= 1_073_741_824, do: "#{Float.round(bytes / 1_073_741_824, 2)} GB"
  defp human_size(bytes) when bytes >= 1_048_576, do: "#{Float.round(bytes / 1_048_576, 1)} MB"
  defp human_size(bytes), do: "#{bytes} B"

  defp pad(n), do: n |> Integer.to_string() |> String.pad_leading(2, "0")

  defp to_int(value) when is_integer(value), do: value

  defp to_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, _} -> int
      :error -> 0
    end
  end

  defp to_int(_), do: 0

  defp jackett_url, do: Laev.Scope.get(:jackett_url)
  defp jackett_key, do: Laev.Scope.get(:jackett_api_key)
  defp jackett_indexer, do: Laev.Scope.get(:jackett_indexer) || "all"
end
