defmodule Laev.Sync do
  @moduledoc """
  Optional cross-device sync of user state to a self-hosted endpoint.

  laev is local-first: with no endpoint configured, nothing ever leaves the
  machine (today's behaviour). Set `LAEV_SYNC_URL` (+ optional
  `LAEV_SYNC_TOKEN`) and laev mirrors its user-state bundle to that URL so a
  second computer or a phone sees the same watchlist, history, resume points
  and watched flags.

  ## The contract with the server

  The server is a **dumb blob store** — it holds one opaque JSON document per
  `(token, doc-name)` pair and nothing more. laev owns *all* merge logic, so
  any client that speaks the same GET/PUT is automatically consistent. The
  token lives in the path; the last segment is a free-form doc name (laev
  keeps everything in one doc):

      GET  <base>/<token>/laev   -> 200 {bundle} (+ ETag), or 404 when empty
      PUT  <base>/<token>/laev   -> 200 (+ new ETag)
                 If-Match: "<etag>"   stale => 412 (no overwrite);
                 unknown token => 401; body > 5 MB => 413

  ## What is synced (and what is deliberately not)

  Synced: watchlist, resume/history, per-episode positions, holds, watched flags,
  and per-series audio/subtitle track choices. Optionally (`LAEV_SYNC_KEYS`)
  also the API keys, encrypted — see "Secrets" below. Never synced: MAL OAuth
  tokens (`mal.json`), because the refresh token rotates on every refresh and
  two machines sharing one would log each other out.

  ## Secrets

  A laev key is `laev_<token>.<secret>`. The token half is the path segment the
  server files the document under, so the server necessarily knows it; the
  secret half never leaves the machine, and is what the API keys are encrypted
  with (AES-256-GCM, key derived by PBKDF2). That split is the whole point: the
  server — or a stolen backup of one — holds ciphertext it has no way to open,
  while the user still has a single string to paste on a new machine.

  Which keys travel is `Laev.Config.syncable_keys/0`, i.e. everything laev
  knows about minus the sync settings themselves and the two machine-specific
  ones, so a provider added later is carried without touching this module.

  ## Merge model

  Everything is per-record **last-write-wins** by `updated_at`. Deletions are
  tombstones (`deleted: true`) so an unpin/unwatch on one device propagates
  instead of being resurrected on the next merge. A local sidecar
  (`sync.json`) remembers the last synced bundle so we can diff the flat data
  files into timestamped changes — including deletions — without every writer
  having to know about sync.

  Every function returns values; sync never raises into the caller.
  """

  # played and watched carry the stats: what laev measured while playing, and the
  # day-by-day log behind the calendar. Without them a second machine shows the
  # same watched marks and a different number of hours, which is the one thing a
  # synced account should never do.
  # What the shelves are counted from travels too, not just the marks.
  #
  # A device that had never run `mal import` or opened many shows had no
  # anime.json and no seasons.json, and without them it cannot tell an anime
  # you put on hold from one you are in the middle of, or a show you are caught
  # up on from one you are behind. So it counts them all as behind: the same
  # account read 27 on one machine and 69 on another, which is not a cache
  # being cold, it is two machines disagreeing about the same question.
  #
  # Both are facts about your account rather than this computer — what
  # MyAnimeList says about each anime, how many seasons of a show have aired —
  # so they belong with everything else that follows you around.
  @collections [:watchlist, :resume, :positions, :tracks, :played, :watched, :ticks, :dated, :holds, :anime, :seasons]

  # The whole bundle lives in one document per token. The server treats the
  # last path segment as a free-form doc name — `<base>/<token>/<doc>`.
  @doc_name "laev"

  # ── config ────────────────────────────────────────────────────────

  @doc "The configured base URL (for display), e.g. https://host/laev."
  def url, do: blank_to_nil(Laev.Scope.get(:sync_url))
  def enabled?, do: url() != nil and token() != nil

  @doc """
  The half of the laev key the server sees. A key is `laev_<token>.<secret>`;
  only the part before the dot ever goes on the wire, as the path segment that
  identifies the document. Keys issued before the secret existed have no dot
  and are returned whole.
  """
  def token do
    case raw_token() do
      nil -> nil
      raw -> raw |> String.split(".", parts: 2) |> hd() |> blank_to_nil()
    end
  end

  @doc """
  The half that never leaves this machine — it encrypts the API keys, so the
  server must not be able to derive it. `nil` for a key issued without one.
  """
  def secret do
    case raw_token() do
      nil ->
        nil

      raw ->
        case String.split(raw, ".", parts: 2) do
          [_, secret] -> blank_to_nil(secret)
          _ -> nil
        end
    end
  end

  @doc """
  Connect this user to a laev key, and prove it works before saying so.

  Everything a second device needs is in that one string, so this is the whole
  of setting one up: the key is saved, a sync is run, and what came back is
  reported. A key that cannot be reached or refuses the document leaves nothing
  configured, because a sync setting that silently does nothing is worse than
  an error — the first anyone would know of it is a watchlist that stopped
  following them.

  `{:ok, summary}` with what arrived, or `{:error, reason}`.
  """
  def connect(key, url \\ nil) when is_binary(key) do
    url = url || default_url()
    previous = {Laev.Scope.get(:sync_url), Laev.Scope.get(:sync_token)}

    with :ok <- validate_key(key),
         :ok <- validate_url(url) do
      Laev.Scope.set(:sync_url, url)
      Laev.Scope.set(:sync_token, key)

      case sync() do
        {:ok, summary} ->
          persist_sync(url, key)
          {:ok, summary}

        {:error, reason} ->
          restore(previous)
          {:error, reason}
      end
    end
  end

  @doc """
  Is the key this user already has still good?

  A read, never a write: it asks the server for the document and says what is
  in it, so a settings page can show "connected, 37 saved titles" rather than
  making somebody press sync to find out.
  """
  def check do
    cond do
      not enabled?() -> {:error, :not_configured}
      token() == nil -> {:error, :no_key}
      true -> fetch_summary()
    end
  end

  @doc "The key, as it would be pasted into another device."
  def key_for_sharing, do: raw_token()

  @doc """
  The maintainer-hosted endpoint, used when no other is given.

  Moved from sasha.don.ee/laev, which still forwards here and must keep doing
  so: an install that saved the old address goes on working, and this is only
  what a new one is offered.
  """
  def default_url, do: "https://roki.ee/api/laev"

  @doc false
  # The address this used to be. Kept so a saved copy of it can be recognised
  # as the hosted server rather than as somebody's own, and nothing else.
  def legacy_url, do: "https://sasha.don.ee/laev"

  # A laev key is `laev_<token>` or `laev_<token>.<secret>`. Checked before
  # anything is saved so a typo is an error here rather than a sync that
  # quietly never works.
  defp validate_key(key) do
    cond do
      not String.starts_with?(key, "laev_") -> {:error, {:bad_key, "a laev key starts with laev_"}}
      String.length(key) < 16 -> {:error, {:bad_key, "that key is too short to be one"}}
      true -> :ok
    end
  end

  defp validate_url(url) do
    case URI.parse(url) do
      %URI{scheme: scheme, host: host} when scheme in ["http", "https"] and is_binary(host) -> :ok
      _ -> {:error, {:bad_url, url}}
    end
  end

  defp persist_sync(url, key) do
    Laev.Config.write([{"LAEV_SYNC_URL", url}, {"LAEV_SYNC_TOKEN", key}])
    :ok
  rescue
    _ -> :ok
  end

  defp restore({url, token}) do
    Laev.Scope.set(:sync_url, url)
    Laev.Scope.set(:sync_token, token)
  end

  defp fetch_summary do
    case pull() do
      {:ok, body, _etag} ->
        # The same conversion the sync itself does: the server answers in
        # strings, and counting the raw body by atom keys reports nothing held
        # for an account holding thousands.
        bundle = normalize(body)

        {:ok,
         for coll <- @collections, into: %{} do
           {coll, bundle |> Map.get(coll, %{}) |> Enum.count(fn {_k, rec} -> not rec["deleted"] end)}
         end}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "Whether the laev key also carries the API keys (`LAEV_SYNC_KEYS`)."
  def keys_enabled? do
    secret() != nil and
      case Laev.Scope.get(:sync_keys) do
        v when is_binary(v) -> String.downcase(String.trim(v)) in ["on", "true", "yes", "1"]
        _ -> false
      end
  end

  @doc """
  The whole laev key as the user holds it — both halves. This is what gets
  shown, copied and pasted; `token/0` is the only part that goes to a server.
  """
  def laev_key, do: raw_token()

  defp raw_token, do: blank_to_nil(Laev.Scope.get(:sync_token))

  @doc """
  Whether laev syncs automatically (on launch, after each episode, after a
  change, and on exit).
  Off by default — with sync configured but auto off, state only moves when
  the user runs `laev sync` or the "sync now" menu action. `LAEV_SYNC_AUTO`.
  """
  def auto? do
    case Laev.Scope.get(:sync_auto) do
      v when is_binary(v) -> String.downcase(String.trim(v)) in ["on", "true", "yes", "1"]
      _ -> false
    end
  end

  @doc """
  Whether laev pushes each change the moment it happens (a pin, a watched
  flag, a resume point) as a small delta, rather than waiting for the next
  full sync. Off by default. `LAEV_SYNC_LIVE`.
  """
  def live? do
    case Laev.Scope.get(:sync_live) do
      v when is_binary(v) -> String.downcase(String.trim(v)) in ["on", "true", "yes", "1"]
      _ -> false
    end
  end

  @doc "Total per-collection changes (max of pulled/pushed) from a summary."
  def change_count(summary) do
    summary |> Map.values() |> Enum.map(fn s -> max(s.pulled, s.pushed) end) |> Enum.sum()
  end

  @doc """
  Push only what changed since the last sync as a delta — used for per-action
  "live" saving. Cheap: when nothing changed it makes no network call. Sends
  just the changed records to the server's merge endpoint; if the server has
  no delta endpoint yet, falls back to a full (safe) sync so nothing is lost.

  Fires when either switch is on. `live?` is the explicit "push every change"
  setting; `auto?` gets it too, because a mark that sits on one device until
  the session ends is exactly what auto-sync is meant to prevent — and a
  delta is cheaper than the full sync auto would otherwise do anyway.

  Returns `:skip` (disabled/off), `:ok` (nothing to send), `{:ok, n}` (n
  records pushed), a full-sync result, or `{:error, reason}`.
  """
  def live_push do
    if push_now?(), do: alone(&do_live_push/0), else: :skip
  end

  @doc """
  Whether a change made right now should leave this device right now. True
  with sync configured and either switch on. The gate `live_push/0` asks, so
  that what counts as "now" is one decision and a testable one.
  """
  def push_now?, do: enabled?() and (live?() or auto?())

  defp do_live_push do
    sidecar = load_sidecar()
    local = reconcile(read_local(), sidecar)
    delta = compute_delta(local, sidecar)

    if delta_empty?(delta) do
      :ok
    else
      case push_delta(delta) do
        :ok ->
          save_sidecar(merge(sidecar, delta))
          {:ok, count_delta(delta)}

        :unsupported ->
          # No merge endpoint on the server — fall back to a full, safe sync.
          sync()

        {:error, _} = e ->
          e
      end
    end
  end

  # Records where the local (reconciled) bundle differs from the last-synced
  # sidecar — i.e. exactly what this device changed.
  defp compute_delta(local, sidecar) do
    for coll <- @collections, into: %{} do
      lm = Map.get(local, coll, %{})
      sm = Map.get(sidecar, coll, %{})
      changed = for {k, rec} <- lm, rec != Map.get(sm, k), into: %{}, do: {k, rec}
      {coll, changed}
    end
  end

  defp delta_empty?(delta), do: Enum.all?(delta, fn {_c, m} -> map_size(m) == 0 end)
  defp count_delta(delta), do: delta |> Map.values() |> Enum.map(&map_size/1) |> Enum.sum()

  # The actual GET/PUT target. This server carries the token in the path;
  # when no token is set we fall back to the bare base (bearer-style server).
  defp endpoint do
    base = String.trim_trailing(url(), "/")

    case token() do
      nil -> base
      t -> "#{base}/#{t}/#{@doc_name}"
    end
  end

  defp blank_to_nil(v) when is_binary(v), do: if(String.trim(v) == "", do: nil, else: v)
  defp blank_to_nil(_), do: nil

  # ── public entry points ───────────────────────────────────────────

  @doc """
  Pull → merge → apply → push, once. Returns:

    * `:disabled`        — no endpoint configured
    * `{:ok, summary}`   — a map of per-collection change counts
    * `{:error, reason}` — network / server problem (local state untouched)
  """
  def sync do
    if enabled?(), do: alone(fn -> run() end), else: :disabled
  end

  @doc """
  Run `fun` with no other sync of this scope running beside it.

  Two of them at once is how a watched episode came back unwatched. A pull
  rewrites every file in `positions/` while the other sync is reading them to
  work out what changed; it reads one of them mid-write, and that used to be
  pushed as the newest truth. The writes are atomic now and an empty value is
  no longer taken for a change, so this is the third of three locks on the same
  door — but it is also the one that stops the two halves of a sync interleaving
  at all, which no amount of care per file would.
  
  A site has its own reasons to call this (a page-open pull, a push after an
  edit, an import), and roki had to wrap laev to get it. Keyed by the scope's
  directory, so two users on one server do not wait on each other.

  `:global.trans` is cluster-wide where there is a cluster and local where
  there is not. A lock that cannot be taken within the retries runs anyway
  rather than dropping the sync: being slow is better than being silent, and
  the other two guards still hold.
  """
  def alone(fun) when is_function(fun, 0) do
    case :global.trans({{__MODULE__, Laev.Scope.dir()}, self()}, fun, [node()], 60) do
      :aborted -> fun.()
      result -> result
    end
  end

  @doc "Sync, but only log a one-line result to stderr (used at startup/exit)."
  def sync_quiet(label) do
    case sync() do
      {:ok, summary} ->
        n = change_count(summary)
        if n > 0, do: note("↻ #{label}: #{n} change(s) synced")
        :ok

      {:error, reason} ->
        note("↻ #{label}: #{failure_note(reason)}")
        :error

      :disabled ->
        :disabled
    end
  end

  # ── orchestration ─────────────────────────────────────────────────

  defp run(retry \\ true) do
    with {:ok, remote, etag} <- pull() do
      sidecar = load_sidecar()
      local = reconcile(read_local(), sidecar)
      remote_b = normalize(remote)
      merged = merge(local, remote_b)

      apply_bundle(merged)

      {secrets, restored} = sync_secrets(remote["secrets"], sidecar_meta())
      if restored > 0, do: note("↓ restored #{restored} key(s) from your laev key")
      save_sidecar(merged, secrets_meta(secrets))

      case push(merged, secrets, etag) do
        :ok ->
          {:ok, summary(local, remote_b, merged)}

        {:conflict, _} when retry ->
          # Someone else pushed between our GET and PUT — merge their change in.
          run(false)

        {:conflict, _} ->
          {:error, :conflict}

        {:error, _} = e ->
          e
      end
    end
  end

  # ── HTTP (all the server needs to implement) ──────────────────────

  defp pull do
    case Req.get(endpoint(), headers: auth(), retry: false, receive_timeout: 15_000) do
      {:ok, %{status: 200, body: body} = resp} when is_map(body) ->
        {:ok, body, etag(resp)}

      {:ok, %{status: s}} when s in [204, 404] ->
        {:ok, %{}, nil}

      {:ok, %{status: 200, body: ""}} ->
        {:ok, %{}, nil}

      {:ok, %{status: s, body: b}} ->
        {:error, {:http, s, inspect_short(b)}}

      {:error, e} ->
        {:error, e}
    end
  end

  defp push(bundle, secrets, etag) do
    headers = if etag, do: [{"if-match", etag} | auth()], else: auth()

    wire = to_wire(bundle, secrets)

    case Req.put(endpoint(), headers: headers, json: wire, retry: false, receive_timeout: 15_000) do
      # One body the server will not take. The merge endpoint will take the
      # same records in several, and a merge of every record — tombstones
      # included, which is how a deletion travels — says what the whole
      # document says. So the sync that could not fit goes through in pieces
      # rather than failing at the door.
      {:ok, %{status: 413}} -> push_in_batches(bundle)
      {:ok, %{status: status, body: body}} -> push_outcome(status, body, wire_bytes(wire))
      {:error, e} -> {:error, e}
    end
  end

  # Roughly a quarter of the smallest limit worth designing for. Small enough
  # that a server refusing one batch is refusing something genuinely odd, big
  # enough that an account of this size goes in two or three requests.
  @batch_bytes 256 * 1024

  # The whole bundle through the merge endpoint, in bodies that fit.
  #
  # Merges are last-write-wins and idempotent, so a batch that fails can simply
  # be sent again, and a run that stops halfway leaves the server holding a
  # prefix of what it would have held — never a half-written record. The
  # document is only ever *more* up to date than it was.
  defp push_in_batches(bundle) do
    batches = batch(bundle, @batch_bytes)

    Enum.reduce_while(batches, :ok, fn part, _acc ->
      case push_delta(part) do
        :ok -> {:cont, :ok}
        # No merge endpoint and a body too big for a PUT: there is nothing left
        # to try, and saying so beats a silent half-sync.
        :unsupported -> {:halt, {:error, {:too_large, wire_bytes(to_wire(bundle))}}}
        {:error, _} = e -> {:halt, e}
      end
    end)
  end

  @doc """
  Split a bundle into merge-sized pieces, each under `limit` bytes.

  A record never spans two batches: the unit is one record, and a single
  record larger than the limit goes alone in its own batch rather than being
  dropped — it is still the best that can be done with it, and the server can
  then refuse that one thing rather than the whole sync.
  """
  def batch(bundle, limit) do
    bundle
    |> Enum.flat_map(fn {coll, map} -> for {key, rec} <- map, do: {coll, key, rec} end)
    |> Enum.reduce({[], empty_bundle(), 0}, fn {coll, key, rec}, {done, current, size} ->
      bytes = record_bytes(key, rec)

      if size > 0 and size + bytes > limit do
        {[current | done], put_in(empty_bundle(), [coll, key], rec), bytes}
      else
        {done, put_in(current, [coll, key], rec), size + bytes}
      end
    end)
    |> then(fn {done, current, size} -> if size > 0, do: [current | done], else: done end)
    |> Enum.reverse()
  end

  defp empty_bundle, do: for(coll <- @collections, into: %{}, do: {coll, %{}})

  defp record_bytes(key, rec) do
    byte_size(key) + wire_bytes(rec) + 8
  rescue
    _ -> 1_024
  end

  @doc """
  What an answer to a push means, given how big the body was.

  Both pushes read the same statuses and used to read them twice, in two
  slightly different lists. 413 is the one worth naming: the server read the
  request and refused its *size*, so nothing is wrong with the network, the
  connection or the key, and trying again changes nothing.
  """
  def push_outcome(status, body, bytes) do
    cond do
      status in 200..204 -> :ok
      status == 412 -> {:conflict, :etag}
      status == 409 -> {:conflict, :version}
      status == 413 -> {:error, {:too_large, bytes}}
      true -> {:error, {:http, status, inspect_short(body)}}
    end
  end

  @doc """
  The same, for the merge endpoint — where "this server has no such endpoint"
  is an answer rather than a failure, and means fall back to a full sync.

  A refused *delta* must not fall back to the full one: the full document is
  larger by definition and would be refused too, twice as slowly.
  """
  def delta_outcome(status, body, bytes) do
    if status in [404, 405, 501],
      do: :unsupported,
      else: push_outcome(status, body, bytes)
  end

  defp wire_bytes(wire) do
    byte_size(Jason.encode!(wire))
  rescue
    _ -> 0
  end

  @doc false
  # What a sync failure is, in a line, for the one-liner at startup and exit.
  def failure_note({:too_large, bytes}) when is_integer(bytes) and bytes > 0 do
    "too big to save (#{div(bytes, 1024)} KiB) — the server won't take a document this size"
  end

  def failure_note({:too_large, _bytes}), do: "too big to save — the server won't take a document this size"

  def failure_note({:http, status, body}), do: "server said #{status} (#{inspect_short(body)})"

  # Everything that is actually a network failure, which is what "offline" was
  # only ever meant to cover: it was printed for every error alike, so a server
  # refusing a 9 MB body read as a missing connection and sent anybody looking
  # at their wifi.
  def failure_note(reason), do: "offline (#{inspect_short(reason)})"

  # Send just the changed records to the server's merge endpoint. The server
  # applies them by last-write-wins into the stored doc — no If-Match needed,
  # since a merge can't clobber a concurrent change. A server without a merge
  # endpoint answers 404/405/501, which we treat as "fall back to full sync".
  defp push_delta(delta) do
    wire = to_wire(delta)

    req =
      Req.new(
        method: :patch,
        url: endpoint(),
        headers: auth(),
        json: wire,
        retry: false,
        receive_timeout: 15_000
      )

    case Req.request(req) do
      {:ok, %{status: status, body: body}} -> delta_outcome(status, body, wire_bytes(wire))
      {:error, e} -> {:error, e}
    end
  end

  defp auth do
    base = [{"content-type", "application/json"}]
    case token() do
      nil -> base
      t -> [{"authorization", "Bearer #{t}"} | base]
    end
  end

  defp etag(%{headers: headers}) do
    case headers do
      %{} = h -> h |> Map.get("etag") |> List.wrap() |> List.first()
      list when is_list(list) -> Enum.find_value(list, fn {k, v} -> if String.downcase(k) == "etag", do: v end)
      _ -> nil
    end
  end

  # ── reading local state into a flat map per collection ────────────
  #
  # Each collection becomes %{key => raw}, where raw is the entry map
  # (watchlist/resume) or the string contents (positions/tracks).

  @doc """
  The whole local bundle, as it would go on the wire — exposed so what reaches
  the document can be checked without a server to send it to.
  """
  def read_local do
    # Fold the day log before gathering it rather than only when Stats is
    # opened: an unfolded log is 22,447 lines where 52 say the same thing, and
    # every one of them goes into the document on every sync.
    Laev.Days.compact_own()

    %{
      watchlist: read_json_map(Path.join(data_dir(), "watchlist.json")),
      resume: read_json_map(Path.join(data_dir(), "resume.json")),
      positions: read_dir(Path.join(data_dir(), "positions")),
      tracks: read_dir(Path.join(data_dir(), "tracks")),
      played: read_dir(Path.join(data_dir(), "played")),
      watched: read_dir(Path.join(data_dir(), "watched")),
      ticks: read_dir(Path.join(data_dir(), "ticks")),
      dated: read_dir(Path.join(data_dir(), "dated")),
      holds: read_dir(Path.join(data_dir(), "holds")),
      anime: read_json_map(Path.join(data_dir(), "anime.json")),
      seasons: read_json_map(Path.join(data_dir(), "seasons.json"))
    }
  end

  defp read_json_map(path) do
    with {:ok, body} <- File.read(path),
         {:ok, map} when is_map(map) <- Jason.decode(body) do
      map
    else
      _ -> %{}
    end
  end

  @doc """
  Whether a file in a synced directory is one of laev's own records.

  `read_dir/1` took whatever was in the directory, so a `.log.bak` — the local
  copy `Laev.Days` keeps of a log before folding it, which exists so there is a
  way back from a bad fold and is meaningless anywhere else — went up with the
  rest, and down onto every other device. One of them was 665 KiB against a
  1.6 MiB document. A Mac's `.DS_Store` rode along the same way.

  The document is one body on one request, so what is in it decides whether the
  request is accepted at all: a server answering 413 refuses the whole sync,
  not the stray.
  """
  def own_record?(name) do
    not (String.starts_with?(name, ".") or
           String.ends_with?(name, ".bak") or
           String.ends_with?(name, ".tmp"))
  end

  defp read_dir(dir) do
    case File.ls(dir) do
      {:ok, all_names} ->
        names = Enum.filter(all_names, &own_record?/1)

        for name <- names, into: %{} do
          {name, File.read(Path.join(dir, name)) |> case(do: ({:ok, b} -> String.trim(b); _ -> ""))}
        end

      _ ->
        %{}
    end
  end

  # ── reconcile flat local state against the last-synced sidecar ─────
  #
  # Produces a timestamped bundle: %{collection => %{key => record}} where a
  # record is %{"data" => raw, "updated_at" => secs, "deleted" => bool}.

  defp reconcile(current, sidecar) do
    now = now()

    for coll <- @collections, into: %{} do
      cur = Map.get(current, coll, %{})
      old = get_in(sidecar, [coll]) || %{}
      keys = MapSet.union(MapSet.new(Map.keys(cur)), MapSet.new(Map.keys(old)))

      recs =
        for key <- keys, into: %{} do
          {key, reconcile_one(coll, key, Map.get(cur, key), Map.get(old, key), now)}
        end

      {coll, recs}
    end
  end

  # Caches, as against things you did.
  #
  # Unpinning a title is a decision, and a device that no longer has it is
  # saying so — that is what a tombstone is for. A device that has no
  # anime.json is not saying anything: it has never asked MyAnimeList, or the
  # file was cleared, and the only honest reading is "I don't have this", not
  # "this should go away everywhere". Tombstoning it would have the emptiest
  # machine win, which is how a laptop that had never imported anything could
  # erase the list for every other one.
  @caches [:anime, :seasons]

  @doc false
  # One record's fate, exposed because it is the rule that decides whether a
  # device missing a file erases it for every other one.
  def reconcile(coll, key, cur, old, now), do: reconcile_one(coll, key, cur, old, now)

  @doc "Everything that travels between devices."
  def collections, do: @collections

  defp reconcile_one(coll, key, cur, old, now) when coll in @caches do
    cond do
      # Absent locally says nothing: keep whatever is known. Never a deletion.
      is_nil(cur) -> old
      is_nil(old) -> %{"data" => cur, "updated_at" => initial_ts(coll, key, cur, now), "deleted" => false}
      # Having it again outranks a tombstone from before this rule existed.
      old["deleted"] -> %{"data" => cur, "updated_at" => now, "deleted" => false}
      cur == old["data"] -> old
      true -> %{"data" => cur, "updated_at" => now, "deleted" => false}
    end
  end

  defp reconcile_one(coll, key, cur, old, now) do
    cond do
      # A stray that should never have travelled — a `.log.bak`, a `.DS_Store`
      # — and is already in the document. Tombstoning it the ordinary way keeps
      # `old["data"]`, which for the 665 KiB copy of a folded log is the whole
      # problem rather than the fix, so this one is retired empty. Only names
      # `own_record?/1` rejects, which no device has any business holding.
      not own_record?(key) ->
        if old && old["deleted"] && blank?(old["data"]),
          do: old,
          else: %{"data" => "", "updated_at" => now, "deleted" => true}

      # An empty file where something was known. A position, a hold, a played
      # line is never legitimately empty — laev writes "seen", "done", a number
      # — so this is a file caught mid-write, and the answer is "I don't know",
      # not "it is nothing now". It used to be pushed as the newest truth, and
      # a watched episode came back unwatched on every device. The writes are
      # atomic now (`Laev.Atomic`); this is the belt to that brace, and it also
      # covers a file truncated by something that is not laev.
      blank?(cur) and not is_nil(old) and not old["deleted"] ->
        old

      # Present locally, unknown before → new record.
      not is_nil(cur) and is_nil(old) ->
        %{"data" => cur, "updated_at" => initial_ts(coll, key, cur, now), "deleted" => false}

      # Present locally, previously tombstoned → re-added.
      not is_nil(cur) and old["deleted"] ->
        %{"data" => cur, "updated_at" => now, "deleted" => false}

      # Present both → unchanged keeps its timestamp; edited bumps to now.
      not is_nil(cur) ->
        if cur == old["data"],
          do: old,
          else: %{"data" => cur, "updated_at" => now, "deleted" => false}

      # Gone locally but known before and not yet tombstoned → tombstone now.
      is_nil(cur) and old && not old["deleted"] ->
        %{"data" => old["data"], "updated_at" => now, "deleted" => true}

      # Gone locally, already tombstoned → keep the tombstone.
      true ->
        old
    end
  end

  # Seed a record's first timestamp from data it already carries, so first-time
  # sync between two machines with pre-existing history merges sensibly.
  defp initial_ts(:watchlist, _key, %{"added_at" => t}, _now) when is_integer(t), do: t
  defp initial_ts(:resume, _key, %{"updated_at" => t}, _now) when is_integer(t), do: t
  # Both carry when they were learned, which is a better first timestamp than
  # "whenever this machine happened to sync": two devices meeting for the first
  # time should keep the fresher answer, not the one that synced second.
  defp initial_ts(:seasons, _key, %{"at" => t}, _now) when is_integer(t), do: t
  defp initial_ts(:anime, _key, %{"updated" => t}, _now) when is_integer(t), do: t
  # An anime record with no timestamp of its own is one laev looked up rather
  # than one MyAnimeList described — it knows nothing about when it was true,
  # so it starts at the beginning of time rather than at this moment, where it
  # would outrank every record that does.
  defp initial_ts(:anime, _key, _data, _now), do: 0
  defp initial_ts(_coll, _key, _data, now), do: now

  # ── merge two timestamped bundles (last-write-wins) ───────────────

  defp merge(a, b) do
    for coll <- @collections, into: %{} do
      am = Map.get(a, coll, %{})
      bm = Map.get(b, coll, %{})
      keys = MapSet.union(MapSet.new(Map.keys(am)), MapSet.new(Map.keys(bm)))

      recs =
        for key <- keys, into: %{} do
          {key, pick(coll, Map.get(am, key), Map.get(bm, key))}
        end

      {coll, recs}
    end
  end

  @doc false
  # Which of two records survives, exposed because it is the rule that decides
  # whether a machine that knows nothing can overwrite one that does.
  def pick_record(coll, a, b), do: pick(coll, a, b)

  defp pick(_coll, nil, b), do: b
  defp pick(_coll, a, nil), do: a

  # The same rule the anime records have, for the same reason: between a record
  # that says something and one that says nothing, the one that knows wins
  # whatever the timestamps are. An empty position that reached the server from
  # an older laev must not take a real mark with it.
  defp pick(coll, a, b) when coll not in @caches do
    cond do
      blank?(a["data"]) and not blank?(b["data"]) and not b["deleted"] -> b
      blank?(b["data"]) and not blank?(a["data"]) and not a["deleted"] -> a
      true -> newer(a, b)
    end
  end

  # What MyAnimeList says about an anime, where one side may not have been
  # told. Asking MAL about an anime that isn't on your list answers with no
  # status at all, and such a record used to win on a timestamp and overwrite
  # the real one — twenty-one anime came back from "on hold" to "watching"
  # that way, on a machine that had never been told they were put down.
  #
  # So knowing beats not knowing, whatever the clock says. Between two records
  # that both know something, the newer one still wins.
  defp pick(:anime, a, b) do
    case {knows_status?(a), knows_status?(b)} do
      {true, false} -> a
      {false, true} -> b
      _ -> newer(a, b)
    end
  end

  defp pick(_coll, a, b), do: newer(a, b)

  # Higher updated_at wins; local (a) wins exact ties for determinism.
  defp newer(a, b), do: if(ts(a) >= ts(b), do: a, else: b)

  defp knows_status?(%{"data" => %{"status" => status}}) when is_binary(status) and status != "", do: true
  defp knows_status?(_record), do: false

  # A record that says nothing. Only strings: a watchlist entry or an anime
  # record is a map, and an empty map there is a different question.
  defp blank?(data) when is_binary(data), do: String.trim(data) == ""
  defp blank?(_data), do: false

  defp ts(%{"updated_at" => t}) when is_integer(t), do: t
  defp ts(_), do: 0

  # ── apply a merged bundle back to the flat local files ────────────

  defp apply_bundle(merged) do
    write_json_map(Path.join(data_dir(), "watchlist.json"), live(merged, :watchlist))
    write_json_map(Path.join(data_dir(), "resume.json"), live(merged, :resume))
    apply_dir(Path.join(data_dir(), "positions"), merged[:positions] || %{})
    apply_dir(Path.join(data_dir(), "tracks"), merged[:tracks] || %{})
    apply_dir(Path.join(data_dir(), "played"), merged[:played] || %{})
    apply_dir(Path.join(data_dir(), "watched"), merged[:watched] || %{}, :log)
    apply_dir(Path.join(data_dir(), "ticks"), merged[:ticks] || %{}, :log)
    # Nothing above may have shortened this machine's own logs; see `mine?/2`.
    apply_dir(Path.join(data_dir(), "dated"), merged[:dated] || %{})
    apply_dir(Path.join(data_dir(), "holds"), merged[:holds] || %{})
    write_json_map(Path.join(data_dir(), "anime.json"), live(merged, :anime))
    write_json_map(Path.join(data_dir(), "seasons.json"), live(merged, :seasons))

    # Watchlist and resume are cached in ETS at boot — without a reload the
    # continue page keeps showing pre-sync state, and the next put/persist
    # would write that stale table back over the synced files (turning the
    # pulled records into tombstones on the sync after that).
    Laev.Resume.reload()
    Laev.Watchlist.reload()
    :ok
  end

  # Non-deleted records of a collection as key => data.
  defp live(merged, coll) do
    for {k, rec} <- Map.get(merged, coll, %{}), not rec["deleted"], into: %{}, do: {k, rec["data"]}
  end

  defp write_json_map(path, map) do
    File.mkdir_p!(Path.dirname(path))
    Laev.Atomic.write(path, Jason.encode!(map))
  rescue
    _ -> :ok
  end

  @doc false
  # `shape` is `:log` for the collections that are append-only line logs
  # (`ticks/`, `watched/`) and `:record` for the ones that are a single value
  # per file (positions, tracks, played, dated, holds).
  #
  # The distinction is the whole bug. `read_dir/1` trims what it reads, so a
  # log arrives in the bundle without its final newline, and writing that back
  # verbatim leaves the file unterminated. The readers of those files only ever
  # append, so the next line fuses onto the last one:
  #
  #     1793460753 tv-110316-s2e1 1
  #     1793460764 tv-110316-s2e1 9
  #
  # became `1793450449 movie-1283515 11793460753 tv-110316-s2e1 1`, which is
  # one line that parses as neither. In `watched/` the damage was worse than a
  # dropped line: `Laev.Days` read `2026-10-31 12026-11-01 1` as 12,026 seconds
  # on the 31st, inflating a real account's day totals by 4,470 hours.
  #
  # So a log is written with exactly one trailing newline and a record is
  # written exactly as it arrived. Trimming on the way out stays: it means two
  # devices agree on a log's bytes whatever either one had at the end of it, so
  # this does not make every log look changed once.
  def apply_dir(dir, recs, shape \\ :record) do
    File.mkdir_p!(dir)

    for {key, rec} <- recs do
      path = Path.join(dir, key)

      cond do
        # A tombstone for this machine's own log is another device saying it
        # hasn't got a file only this one writes. That is not a deletion.
        rec["deleted"] -> unless mine?(key, shape), do: File.rm(path)
        keep_local?(path, key, rec, shape) -> :ok
        true -> Laev.Atomic.write(path, terminate(to_string(rec["data"]), shape))
      end
    end

    :ok
  rescue
    _ -> :ok
  end

  # This device's own log in a log collection — `ticks/<device>.log` and
  # `watched/<device>.log` are written by this machine and read by the others.
  defp mine?(key, :log), do: key == "#{Laev.Position.device_id()}.log"
  defp mine?(_key, _shape), do: false

  # A log only ever grows, and only its own device appends to it. So a pulled
  # copy of *this* machine's log can be behind but never ahead, and writing it
  # back would throw away whatever has been watched since it was pushed — the
  # remote copy is for the other devices to read, not for this one to be told
  # what it did.
  #
  # It is still applied when there is nothing here (a restored machine wants
  # its history back) or when the remote copy genuinely extends the local one,
  # which is the one case where it knows something this device does not.
  defp keep_local?(path, key, rec, shape) do
    with true <- mine?(key, shape),
         {:ok, local} <- File.read(path),
         false <- String.trim(local) == "" do
      not String.starts_with?(String.trim(to_string(rec["data"])), String.trim(local))
    else
      _ -> false
    end
  end

  @doc false
  def terminate("", _shape), do: ""
  def terminate(data, :record), do: data

  def terminate(data, :log) do
    if String.ends_with?(data, "\n"), do: data, else: data <> "\n"
  end

  # ── sidecar (last-synced bundle) ──────────────────────────────────

  defp sidecar_path, do: Path.join(data_dir(), "sync.json")

  defp load_sidecar do
    with {:ok, body} <- File.read(sidecar_path()),
         {:ok, map} when is_map(map) <- Jason.decode(body) do
      normalize(map)
    else
      _ -> %{}
    end
  end

  defp save_sidecar(bundle, meta \\ %{}) do
    File.mkdir_p!(data_dir())
    Laev.Atomic.write(sidecar_path(), Jason.encode!(Map.merge(to_wire(bundle), meta)))
  rescue
    _ -> :ok
  end

  # The sidecar as stored, including the secrets bookkeeping that normalize/1
  # (which only knows about collections) would drop.
  defp sidecar_meta do
    with {:ok, body} <- File.read(sidecar_path()),
         {:ok, map} when is_map(map) <- Jason.decode(body) do
      map
    else
      _ -> %{}
    end
  end

  # ── wire format helpers ───────────────────────────────────────────

  # JSON object keys come back as strings; normalize collection keys to atoms.
  defp normalize(bundle) when is_map(bundle) do
    for coll <- @collections, into: %{} do
      {coll, Map.get(bundle, Atom.to_string(coll)) || Map.get(bundle, coll) || %{}}
    end
  end


  defp to_wire(bundle, secrets \\ nil) do
    wire = Map.put(for(coll <- @collections, into: %{}, do: {Atom.to_string(coll), Map.get(bundle, coll, %{})}), "version", 1)

    if is_map(secrets), do: Map.put(wire, "secrets", secrets), else: wire
  end

  # ── secrets (the API keys, encrypted) ─────────────────────────────

  @aad "laev-secrets-v1"
  @kdf_iterations 100_000

  # Whole-blob last-write-wins, decided against the digest recorded at the last
  # sync: a digest that no longer matches means the keys were changed here, and
  # a stamp newer than the one we recorded means they were changed elsewhere.
  # Returns the blob to store and how many keys were applied locally.
  defp sync_secrets(remote_blob, meta) do
    if keys_enabled?() do
      resolve_secrets(Laev.Config.export(), decrypt_secrets(remote_blob), remote_blob, meta)
    else
      # Leave whatever is stored alone. A machine with the feature off, or
      # holding an older key with no secret half, must not blank out the keys
      # the other machines rely on.
      {remote_blob, 0}
    end
  end

  # Nothing readable came back. A blob that is *there* but won't open was
  # written with a different secret half, so it belongs to keys we can't see —
  # keep it exactly as it is. Replacing it with ours (or with nothing, on a
  # machine that has no keys yet) would destroy another device's only copy.
  defp resolve_secrets(local, nil, remote_blob, _meta) do
    cond do
      is_map(remote_blob) -> {remote_blob, 0}
      map_size(local) == 0 -> {nil, 0}
      true -> {encrypt_secrets(local), 0}
    end
  end

  defp resolve_secrets(local, remote, remote_blob, meta) do
    last_digest = meta["secrets_digest"]
    remote_ts = (is_map(remote_blob) && remote_blob["updated_at"]) || 0

    cond do
      # Never synced secrets on this machine — the restore path on a fresh
      # install. Adopt what is stored, keep anything only this machine has.
      is_nil(last_digest) ->
        {encrypt_secrets(Map.merge(local, remote)), Laev.Config.import_keys(remote)}

      # Changed here since the last sync: ours win, theirs fill the gaps.
      digest(local) != last_digest ->
        restored = Laev.Config.import_keys(Map.drop(remote, Map.keys(local)))
        {encrypt_secrets(Map.merge(remote, local)), restored}

      remote_ts > (meta["secrets_updated_at"] || 0) ->
        {remote_blob, Laev.Config.import_keys(remote)}

      true ->
        {remote_blob, 0}
    end
  end

  # Bookkeeping for the sidecar: what the key set looks like now, and the stamp
  # on the blob that says so.
  defp secrets_meta(blob) do
    %{
      "secrets_digest" => if(keys_enabled?(), do: digest(Laev.Config.export())),
      "secrets_updated_at" => (is_map(blob) && blob["updated_at"]) || 0
    }
  end

  defp encrypt_secrets(plain) when map_size(plain) == 0, do: nil

  defp encrypt_secrets(plain) do
    with secret when is_binary(secret) <- secret() do
      salt = :crypto.strong_rand_bytes(16)
      iv = :crypto.strong_rand_bytes(12)
      key = derive_key(secret, salt, @kdf_iterations)

      {ciphertext, tag} =
        :crypto.crypto_one_time_aead(:aes_256_gcm, key, iv, Jason.encode!(plain), @aad, true)

      %{
        "v" => 1,
        "kdf" => "pbkdf2-sha256",
        "iter" => @kdf_iterations,
        "salt" => Base.encode64(salt),
        "iv" => Base.encode64(iv),
        "tag" => Base.encode64(tag),
        "data" => Base.encode64(ciphertext),
        "updated_at" => now()
      }
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp decrypt_secrets(blob) when is_map(blob) do
    with secret when is_binary(secret) <- secret(),
         {:ok, ciphertext} <- Base.decode64(blob["data"] || ""),
         {:ok, iv} <- Base.decode64(blob["iv"] || ""),
         {:ok, tag} <- Base.decode64(blob["tag"] || ""),
         {:ok, salt} <- Base.decode64(blob["salt"] || ""),
         key = derive_key(secret, salt, blob["iter"] || @kdf_iterations),
         plain when is_binary(plain) <-
           :crypto.crypto_one_time_aead(:aes_256_gcm, key, iv, ciphertext, @aad, tag, false),
         {:ok, map} when is_map(map) <- Jason.decode(plain) do
      map
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp decrypt_secrets(_), do: nil

  # Deriving is the expensive part, so hold it for the session — in live mode a
  # sync runs after every action.
  defp derive_key(secret, salt, iterations) do
    cache = {:laev_sync_key, salt, iterations}

    case Process.get(cache) do
      nil ->
        key = :crypto.pbkdf2_hmac(:sha256, secret, salt, iterations, 32)
        Process.put(cache, key)
        key

      key ->
        key
    end
  end

  # Order-independent fingerprint of the key set, so "did this change here?"
  # never turns on map iteration order.
  defp digest(map) do
    map
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(&Tuple.to_list/1)
    |> Jason.encode!()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  # ── misc ──────────────────────────────────────────────────────────

  # Per-collection stats: `pulled` = records this device gained from the
  # server, `pushed` = records the server gained from us, `total` = live
  # (non-deleted) records now.
  defp summary(local, remote, merged) do
    for coll <- @collections, into: %{} do
      m = Map.get(merged, coll, %{})
      l = Map.get(local, coll, %{})
      r = Map.get(remote, coll, %{})

      pulled = Enum.count(m, fn {k, rec} -> rec != Map.get(l, k) end)
      pushed = Enum.count(m, fn {k, rec} -> rec != Map.get(r, k) end)

      {coll,
       %{
         pulled: pulled,
         pushed: pushed,
         total: live_count(m),
         local: live_count(l),
         server: live_count(r)
       }}
    end
  end

  # Live (non-deleted) records in a collection map.
  defp live_count(m), do: Enum.count(m, fn {_k, rec} -> rec["deleted"] != true end)

  defp data_dir do
    Laev.Scope.dir()
  end

  defp now, do: System.os_time(:second)

  # Dropped rather than printed while a picker owns the screen — see Laev.Quiet.
  # Sync notes arrive from a background process five seconds after a film ends,
  # which is exactly when the post-play menu is up.
  defp note(msg), do: Laev.Quiet.puts(IO.ANSI.format([:faint, "  #{msg}", :reset]))

  defp inspect_short(term) do
    term |> inspect() |> String.slice(0, 80)
  end
end
