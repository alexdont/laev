defmodule Laev.StatsTest do
  use ExUnit.Case, async: false

  alias Laev.Stats

  # Runtimes are pre-seeded into the cache so nothing here touches TMDB: an
  # entry already in `runtimes.json` is never looked up.
  setup do
    dir = Path.join(System.tmp_dir!(), "laev-stats-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "positions"))
    previous = Application.get_env(:laev, :data_dir)
    Application.put_env(:laev, :data_dir, dir)

    on_exit(fn ->
      File.rm_rf(dir)
      if previous, do: Application.put_env(:laev, :data_dir, previous), else: Application.delete_env(:laev, :data_dir)
    end)

    {:ok, dir: dir}
  end

  defp position(dir, name, body), do: File.write!(Path.join([dir, "positions", name]), body)
  defp played(dir, name, body) do
    File.mkdir_p!(Path.join(dir, "played"))
    File.write!(Path.join([dir, "played", name]), body)
  end

  defp runtimes(dir, map), do: File.write!(Path.join(dir, "runtimes.json"), Jason.encode!(map))

  test "a film marked watched by hand is worth its runtime, off laev", %{dir: dir} do
    position(dir, "movie-1122573", "seen")
    runtimes(dir, %{"movie-1122573" => 5820})

    stats = Stats.all_time()

    # The whole point: ctrl-w in search says you watched it, so the total moves.
    assert stats.seconds == 5820
    assert stats.off_laev == 5820
    assert stats.in_laev == 0
    assert stats.films == 1
    assert stats.marked == 1
    assert stats.unknown == 0
  end

  describe "a film finished here that was started somewhere else" do
    # Half of Beware Boiuna on a phone, in a player that reports nothing, then
    # finished on the computer by seeking to where it stopped. That split is
    # the ordinary one, and the phone's half used to vanish — on a cliff, too: a
    # second under half the runtime counted the whole film, a second over
    # counted only the measured part.
    test "counts the whole film, the unmeasured part as off laev", %{dir: dir} do
      position(dir, "movie-700", "done")
      # 90 minutes: 45 seeked past, 45 watched here.
      played(dir, "movie-700", "2700 2700")
      runtimes(dir, %{"movie-700" => 5400})

      stats = Stats.all_time()

      assert stats.seconds == 5400, "the film, not half of it"
      assert stats.in_laev == 2700, "what was measured here"
      assert stats.off_laev == 2700, "and what was not, said to be assumed"
    end

    test "a film watched through with a trim keeps its measured figure", %{dir: dir} do
      # A minute jumped over the credits is not part of a film watched
      # elsewhere, and reading it as one would add a few minutes to every film
      # anybody ever finished.
      position(dir, "movie-701", "done")
      played(dir, "movie-701", "5280 60")
      runtimes(dir, %{"movie-701" => 5400})

      stats = Stats.all_time()

      assert stats.seconds == 5280
      assert stats.off_laev == 0
    end

    test "a seek that does not span the film counts only what was watched", %{dir: dir} do
      # Twenty minutes watched and ten skipped, of ninety: most of the film was
      # never anywhere near the playhead, so nothing is assumed about it.
      position(dir, "movie-702", "done")
      played(dir, "movie-702", "3000 600")
      runtimes(dir, %{"movie-702" => 5400})

      assert Stats.all_time().seconds == 3000
    end

    test "and a mark with almost no measurement still counts the runtime", %{dir: dir} do
      # The older rule, which this must not undo: a browser that played a film
      # to the end wrote "done" and a handful of seconds, because nothing was
      # measuring — and Endgame read as four minutes.
      position(dir, "movie-703", "done")
      played(dir, "movie-703", "240 0")
      runtimes(dir, %{"movie-703" => 10_860})

      stats = Stats.all_time()

      assert stats.seconds == 10_860
      assert stats.off_laev == 10_860 - 240
    end
  end

  test "a finished play and a hand mark are worth the same, in different buckets", %{dir: dir} do
    position(dir, "movie-1", "done")
    position(dir, "movie-2", "seen")
    runtimes(dir, %{"movie-1" => 6000, "movie-2" => 6000})

    stats = Stats.all_time()

    assert stats.seconds == 12_000
    assert stats.in_laev == 6000
    assert stats.off_laev == 6000
    assert stats.in_laev + stats.off_laev == stats.seconds
  end

  test "a title watched here and later marked again keeps both parts apart", %{dir: dir} do
    position(dir, "tv-500-e1", "done")
    position(dir, "tv-500-e2", "seen")
    runtimes(dir, %{"tv-500" => 1440})

    assert [title] = Stats.all_time().titles
    assert title.seconds == 2880
    assert title.off == 1440
  end

  test "a part-watched entry is worth the seconds it reached, not its runtime", %{dir: dir} do
    position(dir, "movie-1", "900")
    runtimes(dir, %{"movie-1" => 6000})

    stats = Stats.all_time()
    assert stats.seconds == 900
    assert [%{started: 1, finished: 0}] = stats.titles
  end

  test "an entry with no runtime is watched but untimed, and says so", %{dir: dir} do
    position(dir, "movie-1", "seen")
    runtimes(dir, %{"movie-1" => "unknown"})

    stats = Stats.all_time()
    assert stats.seconds == 0
    assert stats.unknown == 1
  end

  test "marking a whole series counts its whole run, all of it off laev", %{dir: dir} do
    position(dir, "tv-1399", "seen")
    # Its own cache key: the length of every episode there is, not one of them.
    runtimes(dir, %{"tv-1399" => 3420, "series-1399" => 73 * 3420})

    stats = Stats.all_time()

    assert stats.seconds == 73 * 3420
    assert stats.off_laev == stats.seconds
    assert stats.in_laev == 0
  end

  test "episodes borrow their show's runtime and count their show once", %{dir: dir} do
    for e <- 1..3, do: position(dir, "tv-500-e#{e}", "done")
    position(dir, "tv-600-s1e1", "seen")
    runtimes(dir, %{"tv-500" => 1440, "tv-600" => 1440})

    stats = Stats.all_time()
    assert stats.seconds == 4 * 1440
    assert stats.in_laev == 3 * 1440
    assert stats.off_laev == 1440
    assert stats.episodes == 4
    assert stats.shows == 2
  end

  test "a measured play beats the runtime estimate, and reports what was skipped", %{dir: dir} do
    position(dir, "movie-1", "done")
    played(dir, "movie-1", "3000 600")
    runtimes(dir, %{"movie-1" => 6000})

    stats = Stats.all_time()
    assert stats.seconds == 3000, "measured seconds should win over the runtime"
    assert stats.in_laev == 3000
    assert stats.skipped == 600
    assert stats.measured == 1
  end

  test "duration reads as hours and minutes" do
    assert Stats.duration(43_440) == "12h 04m"
    assert Stats.duration(2880) == "48m"
    assert Stats.duration(0) == "0m"
  end
end
