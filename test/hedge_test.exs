defmodule Laev.HedgeTest do
  use ExUnit.Case, async: false

  alias Laev.{Hedge, Scope}

  # The race laev plays with, on its own. Ranked list, best-ranked first, one at
  # a time; a candidate that has not answered inside the window gets another
  # started beside it rather than after it, and the best-ranked of whatever
  # answers wins. Roki rebuilt this to stream progress to a page, which is what
  # the `notify` and `untried` halves are for.

  setup do
    dir = Path.join(System.tmp_dir!(), "laev-hedge-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    {:ok, scope: Scope.new(dir, %{})}
  end

  defp run(candidates, probe, opts \\ []), do: Hedge.run(candidates, probe, opts)

  describe "the pick" do
    test "the first candidate that answers, when it answers in time", %{scope: scope} do
      Scope.run(scope, fn ->
        assert {:ok, :played, :a, leftovers} = run([:a, :b, :c], fn c -> {:ok, c |> then(fn :a -> :played end)} end)
        assert leftovers.failed == []
        assert leftovers.untried == [:b, :c], "nothing else was asked, and they are still in order"
      end)
    end

    test "the next one down when the first cannot play", %{scope: scope} do
      Scope.run(scope, fn ->
        probe = fn
          :a -> {:error, :dead}
          :b -> {:ok, :played}
        end

        assert {:ok, :played, :b, %{failed: [{:a, :dead}], untried: [:c]}} = run([:a, :b, :c], probe)
      end)
    end

    test "nothing at all when none of them play", %{scope: scope} do
      Scope.run(scope, fn ->
        assert {:error, :all_failed, %{failed: failed, untried: []}} =
                 run([:a, :b], fn c -> {:error, {:no, c}} end)

        assert failed == [{:a, {:no, :a}}, {:b, {:no, :b}}]
      end)
    end

    test "and a probe that crashes is a failure, not a crash", %{scope: scope} do
      Scope.run(scope, fn ->
        probe = fn
          :a -> raise "boom"
          :b -> {:ok, :played}
        end

        assert {:ok, :played, :b, %{failed: [{:a, {:probe_crashed, _}}]}} = run([:a, :b], probe)
      end)
    end
  end

  describe "the hedging itself" do
    # The trade, stated: a leader slow enough to be hedged can lose to something
    # below it. That is the deal — a good answer now against a marginally
    # better one later — and it cannot happen on a play where the leader
    # answers inside the window, which is most of them.
    test "a leader slow enough to be hedged can lose to the next one down", %{scope: scope} do
      Scope.run(scope, fn ->
        probe = fn
          :slow_but_best -> Process.sleep(400); {:ok, :best}
          :quick -> Process.sleep(20); {:ok, :quick}
        end

        assert {:ok, :quick, :quick, leftovers} = run([:slow_but_best, :quick], probe, delay_ms: 20)
        assert :slow_but_best in leftovers.untried, "abandoned, and still offerable"
      end)
    end

    test "and it wins when it answers inside the window", %{scope: scope} do
      Scope.run(scope, fn ->
        probe = fn
          :best -> {:ok, :best}
          :quick -> {:ok, :quick}
        end

        assert {:ok, :best, :best, %{untried: [:quick]}} = run([:best, :quick], probe, delay_ms: 50)
      end)
    end

    test "a candidate abandoned mid-flight is untried, not failed", %{scope: scope} do
      Scope.run(scope, fn ->
        probe = fn
          :never -> Process.sleep(:infinity)
          :quick -> {:ok, :played}
        end

        assert {:ok, :played, :quick, leftovers} = run([:never, :quick], probe, delay_ms: 10)
        assert leftovers.failed == []
        assert :never in leftovers.untried, "it was started and dropped, so it was never answered for"
      end)
    end

    test "no more than max_parallel at once", %{scope: scope} do
      test = self()

      probe = fn
        :e ->
          send(test, {:started, :e})
          {:ok, :played}

        c ->
          send(test, {:started, c})
          Process.sleep(150)
          {:error, :dead}
      end

      task = Task.async(fn -> Scope.run(scope, fn -> run([:a, :b, :c, :d, :e], probe, delay_ms: 10, max_parallel: 2) end) end)

      # Two go up at once and the cap holds them there until one answers.
      assert_receive {:started, _}, 1_000
      assert_receive {:started, _}, 1_000
      refute_receive {:started, _}, 100, "a third was started with a cap of two"

      assert {:ok, :played, :e, _} = Task.await(task, 10_000)
    end
  end

  describe "what a caller is told as it happens" do
    test "trying, hedging and failing, in order", %{scope: scope} do
      test = self()

      Scope.run(scope, fn ->
        probe = fn
          :a -> Process.sleep(200); {:error, :dead}
          :b -> {:ok, :played}
        end

        run([:a, :b], probe, delay_ms: 20, notify: &send(test, &1))
      end)

      assert_receive {:trying, :a}, 1_000
      assert_receive {:hedging, :b}, 1_000
    end

    test "a failure reaches the caller before the race is over", %{scope: scope} do
      test = self()

      Scope.run(scope, fn ->
        probe = fn
          :a -> {:error, :dead}
          :b -> Process.sleep(100); {:ok, :played}
        end

        run([:a, :b], probe, delay_ms: 10, notify: &send(test, &1))
      end)

      assert_receive {:failed, :a, :dead}, 1_000
    end
  end

  describe "noticing an answer" do
    # The bug roki measured over 73 plays: 0.5 s at p75 and 1.2 s at p90
    # between a probe answering :ok and the race ending, 2.4 s at worst. The
    # race waited with `Task.yield_many(flight, delay)`, which returns early
    # only when *every* probe in flight has answered — so with a companion in
    # the air, a winner was noticed at the next delay boundary rather than when
    # it answered.
    test "a winner ends the race at once, with a companion still running", %{scope: scope} do
      Scope.run(scope, fn ->
        probe = fn
          :hangs -> Process.sleep(10_000)
          :quick -> {:ok, :played}
        end

        {elapsed, result} =
          :timer.tc(fn -> run([:hangs, :quick], probe, delay_ms: 300) end, :millisecond)

        assert {:ok, :played, :quick, _leftovers} = result

        # :quick starts at ~300 ms and answers at once. Waiting out another
        # window — which is what the old loop did, because :hangs never
        # answered — would put this at ~600 ms.
        assert elapsed < 450,
               "the race ended #{elapsed} ms in; a winner should not wait on a companion's window"
      end)
    end

    test "a failure frees its slot at once rather than waiting out the window", %{scope: scope} do
      Scope.run(scope, fn ->
        probe = fn
          :broken -> {:error, :nope}
          :good -> {:ok, :played}
        end

        {elapsed, result} =
          :timer.tc(fn -> run([:broken, :good], probe, delay_ms: 2_000) end, :millisecond)

        assert {:ok, :played, :good, %{failed: [broken: :nope]}} = result
        assert elapsed < 500, "a slot that came free should not wait #{elapsed} ms for the window"
      end)
    end

    test "the companion still waits the window out when the leader is merely slow", %{scope: scope} do
      Scope.run(scope, fn ->
        test = self()

        probe = fn
          :leader -> Process.sleep(300); {:ok, :leader}
          :companion -> send(test, {:started_at, System.monotonic_time(:millisecond)}); {:ok, :companion}
        end

        started = System.monotonic_time(:millisecond)
        assert {:ok, :companion, :companion, _} = run([:leader, :companion], probe, delay_ms: 120)

        assert_received {:started_at, at}
        assert at - started >= 110, "the companion went early, #{at - started} ms in"
      end)
    end
  end

  describe "a probe that lost" do
    # The module doc promises a loser is abandoned rather than awaited, and it
    # matters beyond tidiness: a probe left running goes on adding torrents to
    # somebody's debrid account for a play that has already started.
    test "is stopped, not left to finish its work", %{scope: scope} do
      Scope.run(scope, fn ->
        test = self()

        probe = fn
          :leader ->
            Process.sleep(300)
            send(test, :leader_finished)
            {:ok, :leader}

          :companion ->
            {:ok, :companion}
        end

        assert {:ok, :companion, :companion, _} = run([:leader, :companion], probe, delay_ms: 50)

        Process.sleep(400)
        refute_received :leader_finished, "the abandoned probe was left running"
      end)
    end
  end

  describe "the caller's mailbox" do
    # The race waits on messages now, and the process it waits in is the
    # caller's — which has its own tasks in flight (laev fetches subtitles
    # beside the probing). Receiving a bare `{ref, result}` would swallow
    # their replies and hang whoever was waiting for them.
    test "another task's reply is left alone", %{scope: scope} do
      Scope.run(scope, fn ->
        theirs = Task.async(fn -> Process.sleep(50); :not_the_race end)

        assert {:ok, :played, :a, _} = run([:a, :b], fn :a -> {:ok, :played} end, delay_ms: 10)

        assert Task.await(theirs, 500) == :not_the_race,
               "the race took a message that was not its own"
      end)
    end

    test "a loser's answer does not linger", %{scope: scope} do
      Scope.run(scope, fn ->
        # Both launch at once and both answer; one wins and the other's answer
        # arrives with nobody to read it.
        probe = fn _candidate -> {:ok, :played} end

        assert {:ok, :played, _candidate, _} = run([:a, :b, :c], probe, delay_ms: 0)

        Process.sleep(50)
        refute_received {:laev_hedge, _tag, _index, _outcome}
      end)
    end
  end

  test "an empty list is not a crash", %{scope: scope} do
    Scope.run(scope, fn ->
      assert {:error, :all_failed, %{failed: [], untried: []}} = run([], fn _ -> {:ok, :never} end)
    end)
  end

  # What laev plays with is this function now, and its own contract has not
  # changed — the names it reports and the shape it returns are the same.
  test "resolve_best still speaks its own language", %{scope: scope} do
    test = self()

    Scope.run(scope, fn ->
      sources = [%{name: "A good release"}, %{name: "Another"}]

      resolver = fn
        %{name: "A good release"}, _opts -> {:error, {:rd, 451, "nope"}}
        %{name: "Another"}, _opts -> {:ok, %{url: "https://example.invalid/x.mkv"}}
      end

      assert {:ok, stream, source, skipped} =
               Laev.Providers.resolve_best(sources, resolver: resolver, notify: &send(test, &1))

      assert stream.url == "https://example.invalid/x.mkv"
      assert source.name == "Another"
      assert skipped == [{"A good release", :infringing}], "451 is still reported as infringing"
      assert_receive {:trying, "A good release"}, 1_000
    end)
  end
end
