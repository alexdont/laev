defmodule Laev.DaysTest do
  use ExUnit.Case, async: false

  alias Laev.Days

  setup do
    dir = Path.join(System.tmp_dir!(), "laev-days-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    previous = Application.get_env(:laev, :data_dir)
    Application.put_env(:laev, :data_dir, dir)

    on_exit(fn ->
      File.rm_rf(dir)
      if previous, do: Application.put_env(:laev, :data_dir, previous), else: Application.delete_env(:laev, :data_dir)
    end)

    {:ok, dir: dir}
  end

  defp log(dir, lines) do
    path = Laev.Position.log_file()
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, Enum.join(lines, "\n") <> "\n")
    _ = dir
    path
  end

  # Another machine's log, which the calendar has to count too.
  defp other_device_log(dir, lines) do
    path = Path.join([dir, "watched", "aa11bb22.log"])
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, Enum.join(lines, "\n") <> "\n")
  end

  # The single file laev kept before the log had to survive syncing.
  defp legacy_log(dir, lines), do: File.write!(Path.join(dir, "watched.log"), Enum.join(lines, "\n") <> "\n")

  test "the appended lines add up per day", %{dir: dir} do
    log(dir, ["2026-09-24 300", "2026-09-24 240", "2026-09-25 300", "2026-09-25 5"])

    assert Days.totals() == %{~D[2026-09-24] => 540, ~D[2026-09-25] => 305}
  end

  test "junk in the log is skipped, not fatal", %{dir: dir} do
    log(dir, ["2026-09-25 300", "", "not a line", "2026-13-45 60", "2026-09-25 abc", "2026-09-25 5"])

    assert Days.totals() == %{~D[2026-09-25] => 305}
  end

  test "no log at all is simply nothing watched" do
    assert Days.totals() == %{}
  end

  test "recent fills in the quiet days, because a heatmap needs the gaps", %{dir: dir} do
    today = Days.today()
    log(dir, ["#{Date.add(today, -2)} 600", "#{today} 1200"])

    assert [{d0, 600}, {d1, 0}, {d2, 1200}] = Days.recent(3)
    assert d0 == Date.add(today, -2)
    assert d1 == Date.add(today, -1)
    assert d2 == today
  end

  test "recent is oldest first and ends today", %{dir: dir} do
    log(dir, [])
    days = Days.recent(10)

    assert length(days) == 10
    assert {Days.today(), 0} == List.last(days)
    assert Enum.map(days, &elem(&1, 0)) == Enum.sort_by(days, &Date.to_erl(elem(&1, 0))) |> Enum.map(&elem(&1, 0))
  end

  test "today is the local day, because that is what the player stamps" do
    assert Days.today() == NaiveDateTime.local_now() |> NaiveDateTime.to_date()
  end

  describe "streaks" do
    test "the longest run of days with something watched" do
      assert Days.streak([{~D[2026-09-20], 10}, {~D[2026-09-21], 0}, {~D[2026-09-22], 10}, {~D[2026-09-23], 10}]) == 2
    end

    test "a quiet stretch has no streak" do
      assert Days.streak([{~D[2026-09-20], 0}, {~D[2026-09-21], 0}]) == 0
    end

    test "every day counts as one long streak" do
      assert Days.streak(Enum.map(1..5, &{Date.add(~D[2026-09-01], &1), 60})) == 5
    end
  end

  test "the calendar counts every device, not just this one", %{dir: dir} do
    # The reason stats differed between machines: hours measured on one of them
    # were invisible on the other.
    log(dir, ["2026-09-25 600"])
    other_device_log(dir, ["2026-09-25 1200", "2026-09-24 300"])

    assert Days.totals() == %{~D[2026-09-25] => 1800, ~D[2026-09-24] => 300}
  end

  test "a log from before the split still counts", %{dir: dir} do
    log(dir, ["2026-09-25 600"])
    legacy_log(dir, ["2026-09-20 900"])

    assert Days.totals() == %{~D[2026-09-25] => 600, ~D[2026-09-20] => 900}
  end

  test "this machine has its own log, kept apart from the others", %{dir: dir} do
    _ = dir
    assert Path.dirname(Laev.Position.log_file()) |> Path.basename() == "watched"
    assert Laev.Position.log_file() =~ ~r/[0-9a-f]{8}\.log$/
  end

  test "a long log is folded into one line per day, with the same totals", %{dir: dir} do
    # A line every five seconds adds up; this is about a day and a half of them.
    lines = for i <- 1..5_200, do: "2026-09-#{rem(i, 20) + 1 |> Integer.to_string() |> String.pad_leading(2, "0")} 5"
    log(dir, lines)
    _ = dir

    before = Days.totals()
    folded = Laev.Position.log_file() |> File.read!() |> String.split("\n", trim: true)

    assert length(folded) == 20, "one line per day after folding"
    assert Days.totals() == before, "folding must not change what was watched"
  end

  describe "folding, now that the log is a thing laev sends" do
    test "a long log folds on request, not only when Stats is opened" do
      # Folding used to happen inside `totals/0` alone, so a device whose owner
      # never opened Stats kept every five-second line for ever: 22,447 of them
      # across 52 days on the machine this was found on. That file goes into
      # the sync document whole, on every sync, and the server refused it.
      lines = for n <- 1..6_000, do: "2026-12-#{rem(n, 28) + 1 |> Integer.to_string() |> String.pad_leading(2, "0")} 5"
      log(nil, lines)
      path = Laev.Position.log_file()

      # `totals/0` folds as it reads, so it cannot be called first here: doing
      # that would fold the log and leave `compact_own/0` with nothing to do,
      # and the test would pass whatever `compact_own/0` did. The expected
      # total is counted from what was written instead — 6,000 lines of five
      # seconds.
      was = File.read!(path) |> String.split("\n", trim: true) |> length()

      Days.compact_own()

      now = File.read!(path) |> String.split("\n", trim: true) |> length()

      assert was == 6_000
      assert now <= 28, "folded to one line a day, got #{now}"
      assert Days.totals() |> Map.values() |> Enum.sum() == 6_000 * 5, "folding lost seconds"
    end

    test "a short one is left exactly as it is" do
      # Rewriting a file nobody is struggling with is only a chance to damage
      # it, and the log is append-only for a reason.
      log(nil, ["2026-12-01 60", "2026-12-01 60", "2026-12-02 30"])
      path = Laev.Position.log_file()
      before = File.read!(path)

      Days.compact_own()

      assert File.read!(path) == before
    end

    test "and another device's log is never touched" do
      # Folding in days laev did not record here would duplicate them the next
      # time both files are read.
      log(nil, ["2026-12-01 60"])
      other = Path.join(Path.dirname(Laev.Position.log_file()), "ffffffff.log")
      lines = for _n <- 1..6_000, do: "2026-11-01 5"
      File.write!(other, Enum.join(lines, "\n") <> "\n")

      Days.compact_own()

      assert File.read!(other) |> String.split("\n", trim: true) |> length() == 6_000
    end
  end

end
