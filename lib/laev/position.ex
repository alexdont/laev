defmodule Laev.Position do
  @moduledoc """
  Exact playback-position memory, crash-safe.

  A tiny Lua script (mpv has a built-in Lua engine — no dependencies) writes
  the current second to a file every 5 seconds while mpv plays, so the
  position survives player crashes and power loss. The file is keyed by
  title + episode — NOT by stream URL — so switching to a different source
  of the same episode resumes from the same spot.

  Positions under 30s aren't kept (no point), and finishing a title (>95%)
  clears it so a rewatch starts from the beginning.
  """

  @min_resume 30

  @script """
  -- laev position tracker: persists time-pos so playback survives crashes,
  -- and remembers the selected subtitle/audio tracks per source.
  -- Written by laev on every launch; do not edit.
  local options = require "mp.options"
  local opts = { file = "", tracks = "", played = "", log = "", ticks = "", key = "" }
  options.read_options(opts, "laev")

  -- Time actually watched, as opposed to time the playhead covered. The
  -- timer fires every 5s, so a sample that moved the playhead about 5s is
  -- playback and a sample that moved it minutes is a seek. Speed is folded
  -- in (at 2x a real 5s tick advances 10s), and rewinds count as neither —
  -- they are re-watching, already paid for. Totals accumulate across
  -- sessions, so resuming an episode tomorrow adds to today.
  local watched = 0
  local skipped = 0
  local last_pos = nil

  -- How much of `watched` each log has been told about. Declared here, above
  -- everything that assigns them: `load_played` used to set `logged` before
  -- the `local` existed, which in Lua writes a *global* of that name while
  -- the functions below read the local. It stayed 0 for every resume, so the
  -- first save re-logged the whole of a film's earlier sessions onto today —
  -- a 40-minute resume added 40 minutes to the wrong day, every time.
  local logged = 0
  local ticked = 0

  local function write_played()
    if opts.played == "" then return end
    local f = io.open(opts.played, "w")
    if f then
      f:write(string.format("%d %d", math.floor(watched), math.floor(skipped)))
      f:close()
    end
  end

  local function load_played()
    watched, skipped = 0, 0
    last_pos = nil
    if opts.played == "" then return end
    local f = io.open(opts.played, "r")
    if f then
      local w, s = f:read("*a"):match("(%d+)%s+(%d+)")
      f:close()
      if w then watched = tonumber(w) skipped = tonumber(s) end
    end

    -- Everything loaded was logged on the day it happened.
    logged = watched
    ticked = watched
  end

  -- A day-by-day record of what was actually watched, appended as it happens:
  -- one "<date> <seconds>" line per save. Written by the player rather than by
  -- laev, so it survives laev being closed, mpv being killed, or the machine
  -- losing power mid-film — none of which the escript would live through to
  -- record. Dates are local, because a heatmap of your evenings should agree
  -- with the calendar on your wall.
  -- A log that does not end in a newline would have the next line appended
  -- onto the end of the last one, and two entries in one line parse as
  -- neither. Older laevs wrote such files (sync trimmed them); this is how
  -- they stop being a problem rather than a growing one.
  local function terminated(path)
    local f = io.open(path, "rb")
    if not f then return true end
    local size = f:seek("end")
    if size == 0 then f:close() return true end
    f:seek("set", size - 1)
    local last = f:read(1)
    f:close()
    return last == "\\n"
  end

  local function append(path, text)
    local f = io.open(path, "a")
    if not f then return false end
    if not terminated(path) then f:write("\\n") end
    f:write(text)
    f:close()
    return true
  end

  local function log_watched()
    if opts.log == "" then return end
    local delta = math.floor(watched - logged)
    if delta < 1 then return end
    if append(opts.log, os.date("%Y-%m-%d") .. " " .. delta .. "\\n") then
      logged = logged + delta
    end
  end

  -- The same seconds with a timestamp and the key on them: the day log says
  -- how much a day held, this says what filled it. Written here for the same
  -- reason the day log is — laev itself is usually gone long before a film
  -- ends, and until now that meant **every mpv play was missing from the tick
  -- log entirely**, while the day log had it. Days of watching with no trace
  -- of what was watched.
  --
  -- A minute at a time, rather than every save: a tick is a stretch of
  -- watching, not a sample, and a crash can cost at most the last minute.
  -- `force` flushes what is left when playback ends.
  local function log_tick(force)
    if opts.ticks == "" or opts.key == "" then return end
    local delta = math.floor(watched - ticked)
    if delta < 1 then return end
    if not force and delta < 60 then return end
    if append(opts.ticks, os.time() .. " " .. opts.key .. " " .. delta .. "\\n") then
      ticked = ticked + delta
    end
  end

  local function accumulate()
    local pos = mp.get_property_number("time-pos")
    if not pos then return end
    if last_pos then
      local delta = pos - last_pos
      local speed = mp.get_property_number("speed") or 1
      -- what one second of real playback can advance the playhead by
      local budget = speed * 1.5 + 0.5
      if delta > 0 and delta <= budget then
        watched = watched + delta
      elseif delta > budget then
        skipped = skipped + delta
      end
    end
    last_pos = pos
  end

  -- Per-series track memory: when the user switches audio/subtitle track,
  -- remember the LANGUAGE (not the track id — ids differ between releases,
  -- languages carry across every episode/season). Saved as "ALANG SLANG"
  -- (slang "off" = subtitles disabled). laev applies it to the whole series
  -- via --alang/--slang, overriding the global default just for this show.
  -- A 2s settle window after load ignores mpv's own initial auto-selection
  -- so only a real manual change is recorded.
  local ready = false
  local settled = false

  mp.register_event("file-loaded", function()
    ready = true
    settled = false
    load_played()
    mp.add_timeout(2, function() settled = true end)
  end)
  mp.register_event("end-file", function() ready = false end)

  local function save_tracks()
    if opts.tracks == "" or not ready or not settled then return end
    local alang = mp.get_property("current-tracks/audio/lang")
    local slang = mp.get_property("current-tracks/sub/lang")
    -- No selected sub track = subtitles off (the user disabled them).
    if slang == nil then slang = "off" end
    -- Untagged audio has no language to remember — skip rather than store junk.
    if alang == nil or alang == "" then return end
    local f = io.open(opts.tracks, "w")
    if f then
      f:write(alang .. " " .. slang)
      f:close()
    end
  end

  mp.observe_property("sid", "native", save_tracks)
  mp.observe_property("aid", "native", save_tracks)

  local function write(n)
    if opts.file == "" then return end
    local f = io.open(opts.file, "w")
    if f then
      f:write(string.format("%d", n))
      f:close()
    end
  end

  -- "done" is the watched marker (Up Next / grayed ✓ in pickers); it parses
  -- as no-resume, so a rewatch starts over. An episode counts as watched at
  -- 90% — you stop before the credits/ED. Guard against live-ish streams
  -- (HLS transcode) where duration just tracks position and 90% is always
  -- true: only trust the percentage once we've actually seen the playhead
  -- in the first half (real duration), which never happens when dur≈pos.
  local saw_early = false

  local function mark_done()
    if opts.file == "" then return end
    local f = io.open(opts.file, "w")
    if f then f:write("done") f:close() end
  end

  local function save()
    local pos = mp.get_property_number("time-pos")
    if not pos then return end
    write_played()
    log_watched()
    log_tick(false)
    local dur = mp.get_property_number("duration")

    if dur and dur > 0 and pos < dur * 0.5 then saw_early = true end

    if saw_early and dur and dur > 0 and pos >= dur * 0.85 then
      mark_done()
      return
    end

    if pos < 30 then pos = 0 end
    write(math.floor(pos))
  end

  mp.add_periodic_timer(1, accumulate)
  mp.add_periodic_timer(5, save)

  -- Playback is over: whatever is left of the minute is written now, since
  -- there is no next save to carry it.
  local function finish(e)
    log_tick(true)
    if e and e.reason == "eof" then mark_done() end
  end

  mp.register_event("shutdown", function() save() log_tick(true) end)
  mp.register_event("end-file", finish)
  """

  @doc """
  mpv arguments for position tracking + resume, as `{args, resume_at}`
  where `resume_at` is a human-readable time when resuming, else nil.
  Best-effort: any failure returns `{[], nil}` — never breaks playback.
  """
  def mpv_args(ctx, _filename \\ nil) do
    case key(ctx) do
      nil ->
        {[], nil}

      key ->
        file = position_file(key)
        # Track memory is per-SERIES (not per-episode/file): a language
        # choice on one episode applies to every episode and season.
        tracks = tracks_file(series_key(ctx))
        played = played_file(key)

        # -append: a plain --script-opts= would replace the whole list and
        # wipe other scripts' opts (e.g. the skip windows).
        args =
          [
            "--script=#{script_path()}",
            "--script-opts-append=laev-file=#{file}",
            "--script-opts-append=laev-tracks=#{tracks}",
            "--script-opts-append=laev-played=#{played}",
            "--script-opts-append=laev-log=#{log_file()}",
            # The tick log and the key to write into it. Without these the
            # script keeps the day log and nothing else, which is how every
            # mpv play came to be missing from the per-title timeline.
            "--script-opts-append=laev-ticks=#{Laev.Stints.log_file()}",
            "--script-opts-append=laev-key=#{key}"
          ] ++ track_args(tracks)

        case read(file) do
          nil -> {args, nil}
          secs -> {args ++ ["--start=#{secs}"], format(secs)}
        end
    end
  rescue
    _ -> {[], nil}
  end

  # Apply the series' remembered languages as --alang/--slang, overriding the
  # global default just for this show. Stored as "ALANG SLANG" (slang "off" =
  # subtitles disabled). Languages carry across releases; track ids don't.
  defp track_args(tracks_path) do
    with {:ok, contents} <- File.read(tracks_path),
         [alang, slang] <- contents |> String.trim() |> String.split(" ", parts: 2) do
      audio = if alang in ["", "no", "off"], do: [], else: ["--aid=auto", "--alang=#{Laev.Player.lang_codes(alang)}"]

      subs =
        case slang do
          s when s in ["off", "no", ""] -> ["--sid=no"]
          s -> ["--sid=auto", "--slang=#{Laev.Player.lang_codes(s)}", "--sub-auto=fuzzy"]
        end

      audio ++ subs
    else
      _ -> []
    end
  end

  # Series-level key for track memory: type + tmdb id, no season/episode.
  defp series_key(%{type: type, tmdb_id: id}) when type in ["movie", "tv"] and not is_nil(id),
    do: "#{type}-#{id}"

  defp series_key(_), do: "unknown"

  defp tracks_file(key) do
    dir = Path.join(data_dir(), "tracks")
    File.mkdir_p!(dir)
    Path.join(dir, key)
  end

  @doc "True when this title/episode was watched to the end (mpv hit eof)."
  def finished?(ctx) do
    with key when is_binary(key) <- key(ctx),
         {:ok, body} <- File.read(position_file(key)) do
      # "done" is written by playback reaching the end; "seen" by hand. Both
      # mean watched here — the difference only matters to the stats, which
      # must not bill you for hours it never saw you spend.
      String.trim(body) in ["done", "seen"]
    else
      _ -> false
    end
  rescue
    _ -> false
  end

  @doc """
  True when this episode counts as watched: marked "done", OR — when the
  episode runtime (seconds) is known — the saved position is past 85% of it.
  The runtime check retroactively catches episodes watched before the 85%
  marker existed (their position is a plain number, not "done").
  """
  def watched?(ctx, runtime_s \\ nil) do
    finished?(ctx) or
      (is_number(runtime_s) and runtime_s > 0 and
         case saved_seconds(ctx) do
           n when is_integer(n) -> n >= runtime_s * 0.85
           _ -> false
         end)
  rescue
    _ -> false
  end

  @doc """
  Mark a title or episode watched by hand, or clear the mark.

  Writes "seen" rather than the "done" playback leaves behind: it says you
  have watched this, not that laev watched you watch it, so the stats can
  count it as watched without adding a runtime it never measured.
  """
  def set_watched(ctx, true) do
    with key when is_binary(key) <- key(ctx), do: Laev.Atomic.write(position_file(key), "seen")
    :ok
  rescue
    _ -> :ok
  end

  def set_watched(ctx, false) do
    with key when is_binary(key) <- key(ctx), do: File.rm(position_file(key))
    :ok
  rescue
    _ -> :ok
  end

  @doc """
  Promote a numeric position to "done" — played through, by the 85% rule.

  `watched?/2` has always treated a saved position past 85% of the runtime as
  watched, which retroactively covers episodes finished before the mpv script
  wrote "done" at the end. But that answer lived only at read time, wherever a
  runtime happened to be in hand: the season picker showed ✓ while the counters
  that scan the directory saw a number — "everything is watched" on one screen,
  "7 of 10" on the next. Writing the word down makes every screen read the same
  file the same way.

  Only ever promotes a number; "done", "seen" and short positions stay put.
  """
  def promote_finished(ctx, runtime_s) when is_number(runtime_s) and runtime_s > 0 do
    with key when is_binary(key) <- key(ctx),
         {:ok, body} <- File.read(position_file(key)),
         {seconds, _} <- Integer.parse(String.trim(body)),
         true <- seconds >= runtime_s * 0.85 do
      Laev.Atomic.write(position_file(key), "done")
      :promoted
    else
      _ -> :ok
    end
  rescue
    _ -> :ok
  end

  def promote_finished(_ctx, _runtime_s), do: :ok

  @doc """
  The same, swept across the whole directory with whatever runtimes are already
  known — `runtime_of` maps a position file name to that title's typical episode
  (or film) length in seconds, or nil where nothing knows. Returns how many were
  promoted. Conservative by construction: a title with no cached runtime is left
  for the episode list to reconcile with the real one.
  """
  def promote_watched(runtime_of) do
    dir = Path.join(data_dir(), "positions")

    case File.ls(dir) do
      {:ok, names} ->
        Enum.count(names, fn name ->
          with seconds when is_integer(seconds) and seconds > 0 <- runtime_of.(name),
               {:ok, body} <- File.read(Path.join(dir, name)),
               {at, _} <- Integer.parse(String.trim(body)),
               true <- at >= seconds * 0.85 do
            Laev.Atomic.write(Path.join(dir, name), "done") == :ok
          else
            _ -> false
          end
        end)

      _ ->
        0
    end
  rescue
    _ -> 0
  end

  @doc """
  Carry a saved position from one key to another, once.

  Anime used to be filed under its TMDB show and is now filed under its
  MyAnimeList entry; an episode somebody was seven minutes into should still be
  seven minutes in. Copies only when there is something to copy and nothing
  already there, so it is safe to call on every play.
  """
  def adopt(from_ctx, to_ctx) do
    with old when is_binary(old) <- key(from_ctx),
         new when is_binary(new) <- key(to_ctx),
         true <- old != new,
         false <- File.exists?(position_file(new)),
         {:ok, body} <- File.read(position_file(old)) do
      Laev.Atomic.write(position_file(new), body)
      File.rm(position_file(old))
      :moved
    else
      _ -> :ok
    end
  rescue
    _ -> :ok
  end

  @doc """
  Every watched episode mark, grouped as `%{{type, id} => %{season => count}}`.

  One directory read for a whole screen: a list of twenty rows each asking after
  its own show would otherwise scan a thousand files twenty times. An episode
  numbered absolutely (anime) lands under season 0, where it is still countable
  without pretending to know which season it belongs to.
  """
  def episode_marks do
    dir = Path.join(data_dir(), "positions")

    case File.ls(dir) do
      {:ok, names} ->
        names
        |> Enum.flat_map(&parse_episode_key(&1, dir))
        |> Enum.group_by(fn {key, _season} -> key end, fn {_key, season} -> season end)
        |> Map.new(fn {key, seasons} -> {key, Enum.frequencies(seasons)} end)

      _ ->
        %{}
    end
  rescue
    _ -> %{}
  end

  @doc """
  Say that something was watched on a given day, according to a record kept
  somewhere else — an IMDb ratings export, say.

  A claimed date, and deliberately its own thing. The other two sources of a
  date each prove themselves: a tick-log session was observed, and a long
  measurement was measured. This is neither; it is somebody's word for it, and
  the one honest place for it is a file that says exactly that rather than a
  forged measurement or a tick claiming time nobody counted. Stats keeps
  treating such a title as time assumed rather than measured — which it is —
  and now knows which day to put it on.

  Written as a unix timestamp per position key, under `dated/`, and synced like
  the marks themselves.
  """
  def set_watched_on(ctx, at) when is_integer(at) and at > 0 do
    with key when is_binary(key) <- key(ctx) do
      path = dated_file(key)
      File.mkdir_p!(Path.dirname(path))
      Laev.Atomic.write(path, Integer.to_string(at))
    end

    :ok
  rescue
    _ -> :ok
  end

  def set_watched_on(_ctx, _at), do: :ok

  @doc "The claimed date for one title, or nil."
  def watched_on(ctx) do
    with key when is_binary(key) <- key(ctx),
         {:ok, body} <- File.read(dated_file(key)),
         {at, _rest} <- Integer.parse(String.trim(body)) do
      at
    else
      _ -> nil
    end
  end

  @doc """
  Every claimed date, by the title it belongs to: `%{"movie-603" => 1793000000}`.

  Grouped the way the tick log groups, so a show's episodes answer for the show,
  and read once by callers that would otherwise ask per row.
  """
  def claimed_dates do
    dir = Path.join(data_dir(), "dated")

    case File.ls(dir) do
      {:ok, names} ->
        Enum.reduce(names, %{}, fn name, acc ->
          case claimed_in(dir, name) do
            at when is_integer(at) -> Map.update(acc, Laev.Stints.item(name), at, &max(&1, at))
            _ -> acc
          end
        end)

      _ ->
        %{}
    end
  rescue
    _ -> %{}
  end

  defp claimed_in(dir, name) do
    with {:ok, body} <- File.read(Path.join(dir, name)),
         {at, _rest} <- Integer.parse(String.trim(body)) do
      at
    else
      _ -> nil
    end
  end

  defp dated_file(key), do: Path.join([data_dir(), "dated", key])

  @doc """
  How many seconds were measured for each title: `%{"movie-603" => 5400, …}`.

  Summed per title rather than per key, so a show's episodes add up to the show
  — the same grouping the tick log uses. One directory read, for callers that
  would otherwise ask per row.
  """
  def measured_by_item do
    dir = Path.join(data_dir(), "played")

    case File.ls(dir) do
      {:ok, names} ->
        Enum.reduce(names, %{}, fn name, acc ->
          case measured_in(dir, name) do
            seconds when is_integer(seconds) and seconds > 0 ->
              Map.update(acc, Laev.Stints.item(name), seconds, &(&1 + seconds))

            _ ->
              acc
          end
        end)

      _ ->
        %{}
    end
  rescue
    _ -> %{}
  end

  defp measured_in(dir, name) do
    with {:ok, body} <- File.read(Path.join(dir, name)),
         [watched | _rest] <- String.split(String.trim(body), " "),
         {seconds, _} <- Integer.parse(watched) do
      seconds
    else
      _ -> 0
    end
  end

  @doc """
  Everything finished, with when it was finished: a list of
  `%{type: "movie" | "tv" | "mal", id: integer, at: posix}`, newest first.

  Read from the marks rather than from the play history, because the history
  only holds what laev itself played — a list of what somebody has seen that
  left out three hundred anime imported from MyAnimeList, and everything ever
  ticked off by hand, would be answering a different question.

  `at` is when the mark was written, which for an import is the import and for
  everything else is when it was watched. A caller with something better — what
  MyAnimeList says about an entry, say — should prefer that.
  """
  def finished_titles do
    dir = Path.join(data_dir(), "positions")

    case File.ls(dir) do
      {:ok, names} ->
        names
        |> Enum.flat_map(&finished_title(&1, dir))
        |> Enum.sort_by(& &1.at, :desc)

      _ ->
        []
    end
  rescue
    _ -> []
  end

  defp finished_title(name, dir) do
    with %{} = title <- whole_title_key(name),
         true <- marked?(dir, name) do
      [Map.put(title, :at, mark_time(dir, name))]
    else
      _ -> []
    end
  end

  # Only the whole-title marks: an episode mark says an episode was watched,
  # not that the show was finished.
  defp whole_title_key(name) do
    cond do
      match = Regex.run(~r/^movie-(\d+)$/, name) -> %{type: "movie", id: elem_int(match)}
      match = Regex.run(~r/^tv-(\d+)$/, name) -> %{type: "tv", id: elem_int(match)}
      match = Regex.run(~r/^mal-(\d+)$/, name) -> %{type: "mal", id: elem_int(match)}
      true -> nil
    end
  end

  defp elem_int([_, id]), do: String.to_integer(id)

  defp mark_time(dir, name) do
    case File.stat(Path.join(dir, name), time: :posix) do
      {:ok, %{mtime: mtime}} -> mtime
      _ -> 0
    end
  end

  @doc """
  Watched anime episodes, as `%{mal_id => count}`.

  Kept apart from the show marks above rather than mixed in with them: anime is
  counted by MyAnimeList entry and finished according to MyAnimeList, so a shelf
  that counts TMDB shows must not find 300 anime in the same bag and call them
  all unfinished series.
  """
  def anime_marks do
    dir = Path.join(data_dir(), "positions")

    case File.ls(dir) do
      {:ok, names} ->
        names
        |> Enum.flat_map(fn name ->
          with [_, id] <- Regex.run(~r/^mal-(\d+)-e\d+$/, name),
               true <- marked?(dir, name) do
            [String.to_integer(id)]
          else
            _ -> []
          end
        end)
        |> Enum.frequencies()

      _ ->
        %{}
    end
  rescue
    _ -> %{}
  end

  @doc "Every anime marked finished, as a list of MAL ids."
  def anime_finished do
    dir = Path.join(data_dir(), "positions")

    case File.ls(dir) do
      {:ok, names} ->
        Enum.flat_map(names, fn name ->
          with [_, id] <- Regex.run(~r/^mal-(\d+)$/, name),
               true <- marked?(dir, name) do
            [String.to_integer(id)]
          else
            _ -> []
          end
        end)

      _ ->
        []
    end
  rescue
    _ -> []
  end

  defp marked?(dir, name) do
    case File.read(Path.join(dir, name)) do
      {:ok, body} -> String.trim(body) in ["done", "seen"]
      _ -> false
    end
  end

  defp parse_episode_key(name, dir) do
    with [_, id, season] <- Regex.run(~r/^tv-(\d+)-(?:s(\d+))?e\d+$/, name) |> pad_season(),
         {:ok, body} <- File.read(Path.join(dir, name)),
         true <- String.trim(body) in ["done", "seen"] do
      [{{"tv", String.to_integer(id)}, String.to_integer(season)}]
    else
      _ -> []
    end
  end

  # An absolutely-numbered episode has no season in its key; call it season 0.
  defp pad_season([all, id, ""]), do: [all, id, "0"]
  defp pad_season([all, id]), do: [all, id, "0"]
  defp pad_season(other), do: other

  @doc """
  What laev knows about this title or episode: `:none`, `:watched` (played
  through or marked by hand), or `{:partial, seconds}` — somewhere in the middle.

  Asked before writing a mark on someone's behalf, so an import can tell the
  difference between a gap it should fill and a position it must not stamp over.
  """
  def mark_state(ctx) do
    with key when is_binary(key) <- key(ctx),
         {:ok, body} <- File.read(position_file(key)) do
      case String.trim(body) do
        marked when marked in ["done", "seen"] -> :watched
        digits -> with {n, _} <- Integer.parse(digits), do: {:partial, n}, else: (_ -> :none)
      end
    else
      _ -> :none
    end
  rescue
    _ -> :none
  end

  @doc """
  Erase every saved position and play record for a title — the title's own
  file and each of its episodes. Returns how many files went.

  This is the destructive half of removing something from your history: those
  files are the watched marks and the only record of time spent, so a show
  forgotten here leaves the stats too.
  """
  def forget(type, tmdb_id) do
    prefix = "#{type}-#{tmdb_id}"

    Enum.reduce(["positions", "played"], 0, fn sub, count ->
      dir = Path.join(data_dir(), sub)

      case File.ls(dir) do
        {:ok, names} ->
          names
          # `-` guarded, or forgetting movie-15 would take movie-150 with it.
          |> Enum.filter(&(&1 == prefix or String.starts_with?(&1, prefix <> "-")))
          |> Enum.reduce(count, fn name, count ->
            case File.rm(Path.join(dir, name)) do
              :ok -> count + 1
              _ -> count
            end
          end)

        _ ->
          count
      end
    end)
  end

  @doc """
  The saved spot in seconds, or nil — the same number `--start=` is built from.
  """
  def saved_position(ctx), do: saved_seconds(ctx)

  @doc """
  Record a sample of playback: where the playhead is, how much has been watched
  and skipped, and whether that counts as finished.

  What the mpv Lua script does from inside the player, available from outside
  it, so a player laev cannot put a script into can still be followed. The
  rules are the script's own: a position under `floor` is the beginning rather
  than a place to come back to, finishing writes the watched marker instead of
  a number, and the day's log grows by `log_seconds` — whatever the caller has
  watched since it last said so.
  """
  def record(ctx, %{position: position, watched: watched, skipped: skipped} = sample) do
    with key when is_binary(key) <- key(ctx) do
      Laev.Atomic.write(played_file(key), played_line(watched, skipped, sample[:reported]))
      log_seconds(sample[:log_seconds])
      # The same seconds, with a timestamp and the key on them: the day log
      # says how much a day held and this says what filled it. Every player
      # funnels through here, so the mpv script, the VLC poller and a browser
      # all write the same record.
      Laev.Stints.tick(key, sample[:log_seconds] || 0)

      cond do
        sample[:finished] ->
          Laev.Atomic.write(position_file(key), "done")

        position < (sample[:floor] || 30) ->
          Laev.Atomic.write(position_file(key), "0")

        true ->
          Laev.Atomic.write(position_file(key), "#{trunc(position)}")
      end
    end

    :ok
  rescue
    _ -> :ok
  end

  # The heatmap's day-by-day log, appended to as it is earned. How much to add
  # is the caller's to know: it is the only one holding what the last sample
  # said, and keeping that here would mean global state outliving the play it
  # belongs to.
  defp log_seconds(seconds) when is_integer(seconds) and seconds >= 1 do
    File.write(log_file(), "#{Laev.Days.today()} #{seconds}\n", [:append])
    :ok
  end

  defp log_seconds(_seconds), do: :ok

  # "watched skipped" as it always was, with the last reported position after
  # it when a caller has one. A player that keeps its own running total — the
  # mpv script, the VLC poller — has no use for the third number; a browser
  # posting one position per request has nothing else to measure from, since
  # the position it reads back is floored to zero at the start of a film.
  defp played_line(watched, skipped, nil), do: "#{trunc(watched)} #{trunc(skipped)}"
  defp played_line(watched, skipped, reported), do: "#{trunc(watched)} #{trunc(skipped)} #{trunc(reported)}"

  defp saved_seconds(ctx) do
    with key when is_binary(key) <- key(ctx),
         {:ok, body} <- File.read(position_file(key)),
         {n, _} <- Integer.parse(String.trim(body)) do
      n
    else
      _ -> nil
    end
  end

  @doc """
  When the position file was last written (posix seconds), or nil. The Lua
  tracker saves every 5s while mpv runs — a stale mtime means mpv is gone.
  """
  def last_saved_at(ctx) do
    with key when is_binary(key) <- key(ctx),
         {:ok, %{mtime: mtime}} <- File.stat(position_file(key), time: :posix) do
      mtime
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  @doc "Human-readable stored position for a play context, or nil."
  def resume_at(ctx) do
    with key when is_binary(key) <- key(ctx),
         secs when is_integer(secs) <- read(position_file(key)) do
      format(secs)
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  # Anime is kept as MyAnimeList keeps it: one entry per anime, episodes numbered
  # from one within it. That is also how laev plays it — the Kitsu entry it
  # matches *is* the MAL entry — so the mark, the scrobble and the list all agree
  # without anything having to be translated into seasons of a TMDB show.
  defp key(%{mal_id: mal_id} = ctx) when is_integer(mal_id) do
    if ctx[:episode], do: "mal-#{mal_id}-e#{ctx[:episode]}", else: "mal-#{mal_id}"
  end

  defp key(%{type: type, tmdb_id: id} = ctx) when type in ["movie", "tv"] and not is_nil(id) do
    base = "#{type}-#{id}"

    cond do
      ctx[:season] && ctx[:episode] -> "#{base}-s#{ctx[:season]}e#{ctx[:episode]}"
      ctx[:episode] -> "#{base}-e#{ctx[:episode]}"
      true -> base
    end
  end

  defp key(_ctx), do: nil

  defp read(file) do
    with {:ok, body} <- File.read(file),
         {secs, _} when secs >= @min_resume <- Integer.parse(String.trim(body)) do
      secs
    else
      _ -> nil
    end
  end

  defp format(secs) do
    h = div(secs, 3600)
    m = div(rem(secs, 3600), 60)
    s = rem(secs, 60)

    if h > 0,
      do: "#{h}:#{pad(m)}:#{pad(s)}",
      else: "#{m}:#{pad(s)}"
  end

  defp pad(n), do: String.pad_leading("#{n}", 2, "0")

  # Rewritten on every launch so it always matches this app version.
  @doc false
  # Exposed so the test suite can run the real script under a Lua interpreter:
  # a script that dies on its first event is invisible to any Elixir test.
  def script_source, do: @script

  defp script_path do
    File.mkdir_p!(data_dir())
    path = Path.join(data_dir(), "position.lua")
    Laev.Atomic.write!(path, @script)
    path
  end

  @doc """
  When the play counter was last written (posix seconds), or nil.

  The mpv script rewrites it every 5 seconds while the player is up, so this
  is a heartbeat: recent means mpv is still there. Unlike the position file
  it is never touched by a sync pull, so a sync can't fake one.
  """
  def heartbeat_at(ctx) do
    with key when is_binary(key) <- key(ctx),
         {:ok, %{mtime: mtime}} <- File.stat(played_file(key), time: :posix) do
      mtime
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  @doc """
  How much of this title was actually watched, and how much was skipped past,
  in seconds — `nil` for anything played before laev started measuring. Only
  the mpv script writes it, so it covers real playback and nothing else.
  """
  def played(ctx) do
    with key when is_binary(key) <- key(ctx),
         {:ok, body} <- File.read(played_file(key)),
         [watched, skipped | rest] <- String.split(String.trim(body), " "),
         {watched, _} <- Integer.parse(watched),
         {skipped, _} <- Integer.parse(skipped) do
      %{watched: watched, skipped: skipped, reported: reported(rest)}
    else
      _ -> nil
    end
  end

  defp reported([value | _]) do
    case Integer.parse(value) do
      {n, _} -> n
      _ -> nil
    end
  end

  defp reported(_rest), do: nil

  @doc """
  Where this machine's day-by-day watch log lives.

  One file per device, because the log is append-only and the calendar is the
  sum of all of them. A single shared file could only ever be merged by letting
  one device's history overwrite another's; a file per device merges exactly,
  since nothing but this machine ever writes to this one.
  """
  def log_file do
    dir = Path.join(data_dir(), "watched")
    File.mkdir_p(dir)
    path = Path.join(dir, "#{device_id()}.log")

    # The log laev kept before it was per-device becomes this machine's, once:
    # it was written here, and under watched/ it finally syncs with everything
    # else the stats are made of.
    legacy = Path.join(data_dir(), "watched.log")
    if not File.exists?(path) and File.exists?(legacy), do: File.rename(legacy, path)

    path
  end

  @doc """
  A short id for this machine, made once and kept. Deliberately not synced —
  every device needs its own, or they would all write to the same log.
  """
  def device_id do
    path = Path.join(data_dir(), "device")

    case File.read(path) do
      {:ok, id} when byte_size(id) > 0 ->
        String.trim(id)

      _ ->
        id = Base.encode16(:crypto.strong_rand_bytes(4), case: :lower)
        File.mkdir_p(data_dir())
        Laev.Atomic.write(path, id)
        id
    end
  rescue
    _ -> "local"
  end

  defp played_file(key) do
    dir = Path.join(data_dir(), "played")
    File.mkdir_p(dir)
    Path.join(dir, key)
  end

  defp position_file(key) do
    dir = Path.join(data_dir(), "positions")
    File.mkdir_p!(dir)
    Path.join(dir, key)
  end

  defp data_dir do
    Laev.Scope.dir()
  end
end
