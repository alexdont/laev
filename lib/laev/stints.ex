defmodule Laev.Stints do
  @moduledoc """
  A tick log of what was watched, when, and for how long — and the sessions it
  folds into.

  The day log beside this one (`watched/<device>.log`) says how many seconds a
  day held and nothing about what filled them; `played/<key>` says how long a
  title has had and nothing about when. Neither can answer "what was I watching
  on Tuesday evening", and a stats window over either has to carry a title's
  whole history in on the strength of one play.

  So every sample laev records writes a line here as well:

      1793000120 movie-27324 5

  Unix seconds, the key the position files already use, and the seconds that
  sample measured. One file per device — the same arrangement the day log
  settled on, and for the same reason: nothing but this machine writes to this
  file, so a file per device merges exactly while a shared one could only be
  merged by letting one device overwrite another.

  `sessions/1` folds the ticks into bounded periods of activity: ticks closer
  together than the gap belong to one session, a longer silence starts the
  next. Session *ends* cannot be observed — players are killed, laptops close,
  phones lock — so they are inferred from the silence rather than reported, and
  nothing has to remember to call a stop.

  ## Why the log folds as it is written

  A tick every five seconds is about seven hundred lines per film, and a year of
  watching is six megabytes of text. That matters here for a reason beyond
  disk: a directory syncs as one record per file, so the log is a single record
  whose content is the whole log — it would pass the sync document's five
  megabyte ceiling on its own, and re-upload entirely on every sync before it
  got there.

  So a tick that carries straight on from the line already at the end of the
  file — same key, beginning where that line ended — replaces it instead of
  appending: the timestamp moves to the latest tick and the seconds add up.
  Which is exactly what `sessions/1` would have computed from the unfolded
  lines, because a session's start is read back as `at - seconds` either way.

  Only where it carries straight on, and that condition is the whole of the
  correctness. A tick after a pause would also be inside the session, but
  merging it would move the start forward by the length of the pause and the
  session would claim to have begun later than it did. So a pause writes a
  second line, and a film watched straight through is one.
  """

  require Logger

  # Ticks this close together are one session.
  @gap 120

  # How much jitter still counts as "carried straight on". Folding is only safe
  # where the new tick begins where the last line ended, because a session's
  # start is read back as `at - seconds`: merging a tick that came after a
  # pause would move the start forward by the length of the pause, and the
  # session would claim to have begun later than it did. A paused film writes
  # two lines, which is the honest answer and still nothing next to the seven
  # hundred this is replacing.
  @slack 2

  @doc "Where this machine's tick log lives."
  def log_file do
    dir = Path.join(data_dir(), "ticks")
    File.mkdir_p(dir)
    Path.join(dir, "#{Laev.Position.device_id()}.log")
  end

  @doc """
  Record `seconds` of watching on `key` (`movie-603`, `tv-110316-s1e5`,
  `mal-1425-e12`).

  Called from `Laev.Position.record/2`, which every player goes through, so the
  mpv script, the VLC poller and a browser all land here. Nothing under a
  second is worth a line.
  """
  def tick(key, seconds, at \\ nil)

  def tick(key, seconds, at) when is_binary(key) and key != "" and is_integer(seconds) and seconds >= 1 do
    write(log_file(), {at || System.os_time(:second), key, seconds})
  end

  def tick(_key, _seconds, _at), do: :ok

  # Either extend the line at the end of the file or start a new one.
  #
  # Serialized on the path, because extending means read-the-tail, truncate,
  # write: two callers doing that at once (two progress reports from a page,
  # a poller and a page together) can have one read a tail the other is about
  # to replace, and the write that lands second wins. A lock nobody can take
  # falls through to appending, which is always safe.
  defp write(path, tick) do
    case :global.trans({{__MODULE__, path}, self()}, fn -> extend_or_append(path, tick) end, [node()], 20) do
      :aborted -> append(path, tick)
      result -> result
    end
  end

  defp extend_or_append(path, {at, key, seconds}) do
    case open_tail(path) do
      {:ok, {last_at, ^key, last_seconds}, offset} when at - seconds <= last_at + @slack ->
        # The same watching, carrying straight on from where the last line
        # ended: the line moves to now and the seconds add up. Only ever the
        # final line of a file this device alone writes, so nothing another
        # machine holds is being rewritten.
        replace_tail(path, offset, {max(at, last_at), key, last_seconds + seconds})

      _ ->
        append(path, {at, key, seconds})
    end

    :ok
  rescue
    error ->
      # A dropped tick used to be silent, and a silence is indistinguishable
      # from not having watched anything. It still must not take a playback
      # down, so it is recorded and swallowed rather than raised.
      Logger.warning("laev: a tick was lost writing #{path}: #{Exception.message(error)}")
      :ok
  end

  defp append(path, {_at, _key, _seconds} = tick) do
    File.write(path, line(tick), [:append])
    :ok
  end

  defp line({at, key, seconds}), do: "#{at} #{key} #{seconds}\n"

  # The last line of the log and the byte offset it starts at. Only the tail is
  # read — the file is never loaded to append to it.
  #
  # The offset used to be `size - byte_size(last) - 1`, where the `- 1` is the
  # newline after the line. That is right only for a file that ends in one.
  # For a file that doesn't — what sync used to write back, or what a process
  # killed mid-write leaves — it points one byte early, at the newline that
  # *ended the line before*. `replace_tail/3` then truncated there, and the
  # previous line and the rewritten one became a single unreadable one:
  #
  #     1793960473 tv-289517-s1e8 3511793960669 movie-1657630 4
  #
  # So the start of the last line is found rather than computed.
  defp open_tail(path) do
    with {:ok, %{size: size}} when size > 0 <- File.stat(path),
         read_from = max(size - 512, 0),
         {:ok, handle} <- :file.open(path, [:read, :binary]),
         {:ok, chunk} <- :file.pread(handle, read_from, size - read_from) do
      :file.close(handle)

      with {line, offset} <- last_line(chunk, read_from),
           [tick] <- parse(line) do
        {:ok, tick, offset}
      else
        _ -> :none
      end
    else
      _ -> :none
    end
  end

  # The final line of a chunk read from the end of a file, and where in the
  # file it starts. A chunk with no newline in it has either the whole file in
  # it (so the line starts at nothing) or a line that began before the window,
  # which cannot be located and is left alone.
  defp last_line(chunk, read_from) do
    body = String.trim_trailing(chunk, "\n")

    case :binary.matches(body, "\n") do
      [] when read_from == 0 and body != "" -> {body, 0}
      [] -> :none
      matches ->
        {at, _length} = List.last(matches)
        {binary_part(body, at + 1, byte_size(body) - at - 1), read_from + at + 1}
    end
  end

  defp replace_tail(path, offset, tick) do
    with {:ok, handle} <- :file.open(path, [:read, :write, :binary]),
         {:ok, _position} <- :file.position(handle, offset),
         :ok <- :file.truncate(handle),
         :ok <- :file.write(handle, line(tick)) do
      :file.close(handle)
      :ok
    else
      _ ->
        # Anything unexpected falls back to appending, which is always safe:
        # two lines of one session fold back together on the way out.
        File.write(path, line(tick), [:append])
    end
  end

  @doc """
  Every tick this account has, oldest first: `[{unix, key, seconds}]`.

  All devices' logs together, because a session is a fact about the account and
  the account is watched from more than one machine.
  """
  def ticks do
    dir = Path.join(data_dir(), "ticks")

    case File.ls(dir) do
      {:ok, names} ->
        names
        |> Enum.flat_map(&read_log(Path.join(dir, &1)))
        |> Enum.sort_by(fn {at, _key, _seconds} -> at end)

      _ ->
        []
    end
  end

  defp read_log(path) do
    case File.read(path) do
      {:ok, body} ->
        body |> String.split("\n", trim: true) |> Enum.flat_map(&parse/1) |> dedupe()

      _ ->
        []
    end
  end

  # The other half of the same damage, which splitting a fused line exposes
  # rather than causes.
  #
  # A fused line holds the line before it *and* the rewritten one, and the
  # rewritten one is the tail the next tick tried to extend — found unreadable,
  # so appended instead. The same tick is then on two lines:
  #
  #     1793401350 movie-1765072 5 | 1793450449 movie-1283515 1
  #                                  1793450449 movie-1283515 1 | 1793460753 …
  #
  # Reading both counts it twice. A time and a key identify a tick — the writer
  # extends a line rather than adding a second one for the same second and the
  # same title, so two of them are one thing seen twice, and the longer is the
  # one that was written last. Only within one device's log: two machines
  # cannot write the same second about the same title, and if they somehow did,
  # that would be two facts rather than one.
  defp dedupe(ticks) do
    ticks
    |> Enum.reduce(%{}, fn {at, key, seconds}, acc ->
      Map.update(acc, {at, key}, seconds, &max(&1, seconds))
    end)
    |> Enum.map(fn {{at, key}, seconds} -> {at, key, seconds} end)
    |> Enum.sort_by(fn {at, _key, _seconds} -> at end)
  end

  # A line laev did not write, or wrote half of when something was killed, is
  # skipped rather than allowed to end the parse: this log is only appended to
  # and never repaired.
  #
  # One kind of damage is worth repairing on the way in, because laev caused it
  # and it is unambiguous. A pulled log used to arrive without its final
  # newline (see `Laev.Sync.apply_dir/3`), so the next tick appended fused onto
  # the last line:
  #
  #     1793450449 movie-1283515 11793460753 tv-110316-s2e1 1
  #
  # Both entries were lost, because the line parses as neither. The seam is
  # exact: a tick's time is a ten-digit epoch, so in `11793460753` the last ten
  # digits are the next entry's time and the `1` before them is this entry's
  # seconds. Splitting there is only done when it leaves both halves whole;
  # anything else is skipped as before.
  defp parse(line) do
    line |> String.split(" ", trim: true) |> ticks_from([])
  end

  defp ticks_from([], acc), do: Enum.reverse(acc)

  defp ticks_from([at, key, tail | rest], acc) when key != "" do
    with {at, ""} <- Integer.parse(at),
         {:ok, seconds, rest} <- seconds_and_rest(tail, rest) do
      ticks_from(rest, [{at, key, seconds} | acc])
    else
      _ -> Enum.reverse(acc)
    end
  end

  # Anything that is not a whole entry ends the line, keeping whatever came
  # before it.
  defp ticks_from(_tokens, acc), do: Enum.reverse(acc)

  # The last field of an entry, which is either the seconds alone or the
  # seconds with the next entry's epoch stuck to the end of them.
  defp seconds_and_rest(tail, [] = rest) do
    case Integer.parse(String.trim(tail)) do
      {seconds, ""} -> {:ok, seconds, rest}
      _ -> :no
    end
  end

  defp seconds_and_rest(tail, rest) do
    case Regex.run(~r/^(\d+)(1[6-9]\d{8})$/, tail) do
      [_, seconds, next_at] -> {:ok, String.to_integer(seconds), [next_at | rest]}
      _ -> :no
    end
  end

  @doc """
  The ticks folded into sessions, oldest first:
  `[%{item:, started_at:, ended_at:, seconds:, keys:}]`.

  `item` is the title a session was of — a run of episodes in one evening is one
  session, as an evening is — and `keys` is every position key it touched, in
  order, so the episodes are still there to be listed.

  `gap` is the silence that separates two sessions, in seconds.
  """
  def sessions(gap \\ @gap) do
    ticks()
    |> Enum.group_by(fn {_at, key, _seconds} -> item(key) end)
    |> Enum.flat_map(fn {item, ticks} -> fold(item, ticks, gap) end)
    |> Enum.sort_by(& &1.started_at)
  end

  defp fold(item, ticks, gap) do
    ticks
    |> Enum.reduce([], fn {at, key, seconds}, acc ->
      case acc do
        [%{ended_at: ended} = open | rest] when at - ended <= gap ->
          [
            %{
              open
              | ended_at: max(at, ended),
                seconds: open.seconds + seconds,
                keys: if(key in open.keys, do: open.keys, else: open.keys ++ [key])
            }
            | rest
          ]

        _ ->
          # The first tick of a session is backdated by its own length, so a
          # session is never shorter than the watching it holds.
          [%{item: item, started_at: at - seconds, ended_at: at, seconds: seconds, keys: [key]} | acc]
      end
    end)
    |> Enum.reverse()
  end

  @doc """
  The title a position key belongs to: `tv-110316-s1e5` and `tv-110316-s2e1` are
  both `tv-110316`, because an evening of a show is one session however many
  episodes it ran to.
  """
  def item(key) when is_binary(key) do
    case Regex.run(~r/^(movie|tv|mal)-(\d+)/, key) do
      [matched, _type, _id] -> matched
      _ -> key
    end
  end

  def item(key), do: key

  @doc """
  The sessions of one day, in the machine's own timezone — which is what "what
  was I watching on Tuesday evening" means.
  """
  def sessions_on(%Date{} = date, gap \\ @gap) do
    Enum.filter(sessions(gap), fn session ->
      case DateTime.from_unix(session.started_at) do
        {:ok, moment} -> DateTime.to_date(moment) == date
        _ -> false
      end
    end)
  end

  defp data_dir, do: Laev.Scope.dir()
end
