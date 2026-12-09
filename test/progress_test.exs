defmodule Laev.ProgressTest do
  use ExUnit.Case, async: true

  alias Laev.Progress
  alias Laev.Progress.Line

  doctest Laev.Progress.Line, only: [render: 1]

  # Pressing play and waiting is four things in a row, and every caller used to
  # reconstruct them from different signals — so no two could describe the same
  # slow play in the same words, nor say which part was slow.

  describe "reporting" do
    test "a pid gets the stream in order, stamped" do
      progress = Progress.new(self())

      Progress.stage(progress, :searching, indexers: 4)
      Progress.event(progress, :found, releases: 8, late: 2)
      Progress.stage(progress, :checking, of: 8)
      Progress.failed(progress, :checking, :not_cached)

      assert_received {:laev_progress, %{event: :stage, stage: :searching, indexers: 4, at_ms: a}}
      assert_received {:laev_progress, %{event: :found, releases: 8, late: 2, at_ms: b}}
      assert_received {:laev_progress, %{event: :stage, stage: :checking, of: 8, at_ms: c}}
      assert_received {:laev_progress, %{event: :failed, stage: :checking, reason: :not_cached}}

      assert a <= b and b <= c, "the clock runs forward"
      assert a >= 0
    end

    test "a function gets the same events" do
      test = self()
      progress = Progress.new(fn event -> send(test, {:saw, event}) end)

      Progress.stage(progress, :playing)

      assert_received {:saw, %{event: :stage, stage: :playing}}
    end

    test "nobody listening costs nothing and raises nothing" do
      assert Progress.stage(nil, :searching, indexers: 4) == :ok
      assert Progress.event(nil, :found, releases: 1) == :ok
      assert Progress.failed(nil, :checking, :nope) == :ok
      assert Progress.elapsed(nil) == 0
    end

    test "a sink that raises is the watcher's problem, not the play's" do
      progress = Progress.new(fn _event -> raise "my card is broken" end)

      assert Progress.stage(progress, :searching) == :ok
    end

    test "meta can be a map as well as a keyword list" do
      progress = Progress.new(self())

      Progress.event(progress, :ready, %{seconds: 8.0, segments: 2})

      assert_received {:laev_progress, %{event: :ready, seconds: 8.0, segments: 2}}
    end
  end

  describe "the line" do
    test "while searching, before anything is found" do
      assert line([%{event: :stage, stage: :searching, at_ms: 0, indexers: 4}]) == "searching"
    end

    test "what was found, and who is still answering" do
      assert line([
               %{event: :stage, stage: :searching, at_ms: 0, indexers: 4},
               %{event: :found, at_ms: 700, releases: 8, late: 2}
             ]) == "searching 0.7s · 8 releases · 2 sites still answering"
    end

    test "a late arrival adds to the count and clears the waiting" do
      assert line([
               %{event: :stage, stage: :searching, at_ms: 0},
               %{event: :found, at_ms: 700, releases: 8, late: 2},
               %{event: :late, at_ms: 3100, releases: 10}
             ]) == "searching 0.7s · 18 releases"
    end

    test "checking counts up against the page it was given" do
      assert line([
               %{event: :stage, stage: :searching, at_ms: 0},
               %{event: :found, at_ms: 700, releases: 8, late: 0},
               %{event: :stage, stage: :checking, at_ms: 710, of: 8},
               %{event: :checked, at_ms: 1500, hash: "a", result: :ok},
               %{event: :checked, at_ms: 1600, hash: "b", result: {:bad, :not_cached}}
             ]) == "searching 0.7s · 8 releases · checking 2/8"
    end

    test "and says how long it took once the next stage starts" do
      rendered =
        line([
          %{event: :stage, stage: :searching, at_ms: 0},
          %{event: :found, at_ms: 700, releases: 8, late: 0},
          %{event: :stage, stage: :checking, at_ms: 710, of: 8},
          %{event: :checked, at_ms: 1500, hash: "a", result: :ok},
          %{event: :checked, at_ms: 1600, hash: "b", result: {:bad, :not_cached}},
          %{event: :stage, stage: :preparing, at_ms: 2210, how: :copy}
        ])

      assert rendered == "searching 0.7s · 8 releases · checked 2 in 1.5s (1 unplayable) · preparing (copy)"
    end

    test "the whole way to the player" do
      rendered =
        line([
          %{event: :stage, stage: :searching, at_ms: 0},
          %{event: :found, at_ms: 800, releases: 8, late: 0},
          %{event: :stage, stage: :checking, at_ms: 810, of: 8},
          %{event: :checked, at_ms: 2300, hash: "a", result: :ok},
          %{event: :stage, stage: :preparing, at_ms: 2310, how: :copy},
          %{event: :ready, at_ms: 3300, seconds: 8.0, segments: 2},
          %{event: :stage, stage: :playing, at_ms: 3310}
        ])

      assert rendered ==
               "searching 0.8s · 8 releases · checked 1 in 1.5s · preparing (copy) 1.0s · ▶"
    end

    test "a stage that never happened is absent, not instant" do
      # A release already in the account needs no preparing, and saying
      # "preparing 0.0s" about it would be a small lie about a real play.
      rendered =
        line([
          %{event: :stage, stage: :searching, at_ms: 0},
          %{event: :found, at_ms: 120, releases: 3, late: 0},
          %{event: :stage, stage: :checking, at_ms: 130, of: 3},
          %{event: :checked, at_ms: 190, hash: "a", result: :ok},
          %{event: :stage, stage: :playing, at_ms: 200}
        ])

      refute rendered =~ "preparing"
      assert rendered == "searching 0.1s · 3 releases · checked 1 in 0.1s · ▶"
    end

    test "a failure says where it stopped, in the words the caller uses" do
      rendered =
        line([
          %{event: :stage, stage: :searching, at_ms: 0},
          %{event: :found, at_ms: 400, releases: 2, late: 0},
          %{event: :stage, stage: :checking, at_ms: 410, of: 2},
          %{event: :checked, at_ms: 900, hash: "a", result: {:bad, :not_cached}},
          %{event: :failed, at_ms: 950, stage: :checking, reason: :all_failed}
        ])

      assert rendered =~ "checking failed: all failed"
    end

    test "an event from a newer laev is ignored rather than fatal" do
      assert line([
               %{event: :stage, stage: :searching, at_ms: 0},
               %{event: :something_invented_later, at_ms: 10, whatever: true},
               %{event: :found, at_ms: 700, releases: 1, late: 0}
             ]) == "searching 0.7s · 1 release"
    end

    test "nothing yet is an empty line, not a crash" do
      assert Line.render(Line.new()) == ""
    end
  end

  describe "what reports into it" do
    setup do
      dir = Path.join(System.tmp_dir!(), "laev-progress-#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf(dir) end)
      {:ok, scope: Laev.Scope.new(dir, %{})}
    end

    test "checking a page reports the stage and every release in it", %{scope: scope} do
      Laev.Scope.run(scope, fn ->
        # Blocked hashes answer without the network, so what is under test is
        # the reporting and not Real-Debrid's latency.
        sources =
          for name <- ["A.1080p", "B.1080p"] do
            hash = Base.encode16(:crypto.strong_rand_bytes(20), case: :lower)
            Laev.Blocklist.block(hash)
            %{name: name, hash: hash, magnet: "magnet:?xt=urn:btih:#{hash}", size: 1}
          end

        progress = Progress.new(self())

        Laev.Providers.probe_sources(Enum.with_index(sources), progress: progress, patience: 1)

        assert_received {:laev_progress, %{event: :stage, stage: :checking, of: 2}}

        for _ <- 1..2 do
          assert_received {:laev_progress, %{event: :checked, result: result, hash: hash, total_ms: ms}}
          assert result == {:bad, :known_blocked}
          assert is_binary(hash)
          assert is_integer(ms)
        end
      end)
    end

    test "a search reports what it came to, stragglers and all", %{scope: scope} do
      Laev.Scope.run(scope, fn ->
        progress = Progress.new(self())

        # A one-millisecond window, so no indexer can have answered.
        Laev.Sources.search("laev progress probe", early_ms: 1, progress: progress)

        assert_received {:laev_progress, %{event: :stage, stage: :searching, indexers: n}}
        assert n >= 1

        # Either outcome, because which one depends on the network and the
        # point under test is that the stage reports itself at all: still
        # answering is `:found` with a straggler count, while a request that
        # fails outright — no route, a refused connection — is `:failed`. An
        # earlier version of this test asserted only the first and failed on a
        # slow network, which is a test lying about the code.
        assert_received {:laev_progress, %{event: event} = answer}
                        when event in [:found, :failed]

        case answer do
          %{event: :found} -> assert answer.releases == 0 and answer.late >= 1
          %{event: :failed} -> assert answer.stage == :searching
        end
      end)
    end

    test "the line those two make is the line a terminal would print", %{scope: scope} do
      Laev.Scope.run(scope, fn ->
        # The same fold the terminal does: drain what was reported, render it.
        progress = Progress.new(self())

        Progress.stage(progress, :searching, indexers: 2)
        Progress.event(progress, :found, releases: 3, late: 0)
        Progress.stage(progress, :checking, of: 3)
        Progress.event(progress, :checked, hash: "a", result: :ok, total_ms: 10)
        Progress.stage(progress, :playing)

        rendered = drain() |> Line.render()

        assert rendered =~ "searching"
        assert rendered =~ "3 releases"
        assert rendered =~ "checked 1"
        assert String.ends_with?(rendered, "▶")
      end)
    end

    defp drain(line \\ Line.new()) do
      receive do
        {:laev_progress, event} -> drain(Line.update(line, event))
      after
        0 -> line
      end
    end
  end

  defp line(events), do: events |> Line.collect() |> Line.render()
end
