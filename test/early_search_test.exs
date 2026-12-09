defmodule Laev.EarlySearchTest do
  use ExUnit.Case, async: false

  alias Laev.{Scope, Sources}

  # A search is as slow as its slowest site. Measured on roki's server: for a
  # title Nyaa was slow on, "found" came 17.1 s after Play while everything
  # after the search took 2.5 s — and the releases that would have played were
  # in hand after one second. So the answer comes back when the quick sites
  # have answered, and the slow ones arrive afterwards.

  setup do
    dir = Path.join(System.tmp_dir!(), "laev-early-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    {:ok, scope: Scope.new(dir, %{})}
  end

  defp release(name, size \\ 1) do
    %{name: name, hash: name, size: size, resolution: "1080p", source: "WEB", cached: false}
  end

  defp quick(releases), do: fn -> {:ok, releases} end

  defp slow(releases, ms), do: fn -> Process.sleep(ms); {:ok, releases} end

  describe "the first answer" do
    test "comes back without waiting for the slow site", %{scope: scope} do
      Scope.run(scope, fn ->
        indexers = [quick([release("fast")]), slow([release("eventually")], 5_000)]

        {elapsed, {oks, errors, late}} =
          :timer.tc(fn -> Sources.early_round(indexers, 150) end, :millisecond)

        assert elapsed < 600, "the answer took #{elapsed} ms to come back"
        assert oks == [{:ok, [release("fast")]}]
        assert errors == []
        assert late == 1, "the slow site is still answering, and the caller is told so"
      end)
    end

    test "waits no longer than it has to when everything is quick", %{scope: scope} do
      Scope.run(scope, fn ->
        indexers = [quick([release("a")]), quick([release("b")])]

        {elapsed, {oks, _errors, late}} =
          :timer.tc(fn -> Sources.early_round(indexers, 2_000) end, :millisecond)

        assert elapsed < 500, "a window is a limit, not a wait: took #{elapsed} ms"
        assert late == 0
        assert length(oks) == 2
      end)
    end

    test "a site that failed inside the window is a failure, not a straggler", %{scope: scope} do
      Scope.run(scope, fn ->
        indexers = [quick([release("a")]), fn -> {:error, {:nyaa, 504}} end]

        assert {oks, [{:error, {:nyaa, 504}}], 0} = Sources.early_round(indexers, 200)
        assert oks == [{:ok, [release("a")]}]
      end)
    end

    test "an indexer that crashes is a failure, not the search coming down", %{scope: scope} do
      Scope.run(scope, fn ->
        indexers = [quick([release("a")]), fn -> raise "indexer went wrong" end]

        assert {[{:ok, _}], [{:error, {:indexer_crashed, _}}], 0} =
                 Sources.early_round(indexers, 300)
      end)
    end

    test "unanswered counts as a failure when no early window was asked for", %{scope: scope} do
      Scope.run(scope, fn ->
        # Without a window of its own a caller gets the two-element
        # `{:ok, releases}` it matches on, so a straggler cannot be reported as
        # one — it is the last word on the search. See `unanswered_mode/1`.
        indexers = [quick([release("a")]), slow([release("never")], 5_000)]

        assert {[{:ok, _}], [], 0} = Sources.early_round(indexers, 100, unanswered: :fail)
      end)
    end
  end

  describe "the late arrivals" do
    test "reach on_late after the answer has gone back", %{scope: scope} do
      Scope.run(scope, fn ->
        test = self()
        indexers = [quick([release("fast")]), slow([release("late")], 300)]

        {oks, _errors, late} =
          Sources.early_round(indexers, 100, on_late: fn rel -> send(test, {:late, rel}) end)

        assert oks == [{:ok, [release("fast")]}]
        assert late == 1

        assert_receive {:late, [%{name: "late"}]}, 2_000
      end)
    end

    test "leave out what the caller already has", %{scope: scope} do
      Scope.run(scope, fn ->
        test = self()
        # The slow site has the release the quick one already gave, and one more.
        indexers = [
          quick([release("shared")]),
          slow([release("shared"), release("new")], 250)
        ]

        Sources.early_round(indexers, 100, on_late: fn rel -> send(test, {:late, rel}) end)

        assert_receive {:late, arrived}, 2_000
        assert Enum.map(arrived, & &1.name) == ["new"]
      end)
    end

    test "are refined the same way the early ones were", %{scope: scope} do
      Scope.run(scope, fn ->
        test = self()

        indexers = [
          quick([release("early")]),
          slow([release("keep me"), release("drop me")], 250)
        ]

        refine = fn releases -> Enum.reject(releases, &(&1.name == "drop me")) end

        Sources.early_round(indexers, 100,
          refine: refine,
          on_late: fn rel -> send(test, {:late, rel}) end
        )

        assert_receive {:late, arrived}, 2_000
        assert Enum.map(arrived, & &1.name) == ["keep me"]
      end)
    end

    test "a callback that raises does not stop the ones behind it", %{scope: scope} do
      Scope.run(scope, fn ->
        test = self()

        indexers = [
          quick([release("early")]),
          slow([release("first late")], 200),
          slow([release("second late")], 500)
        ]

        on_late = fn
          [%{name: "first late"}] -> raise "the caller's problem"
          rel -> send(test, {:late, rel})
        end

        Sources.early_round(indexers, 100, on_late: on_late)

        assert_receive {:late, [%{name: "second late"}]}, 3_000
      end)
    end

    test "nobody listening is not a reason to wait", %{scope: scope} do
      Scope.run(scope, fn ->
        indexers = [quick([release("fast")]), slow([release("late")], 5_000)]

        {elapsed, {_oks, _errors, late}} =
          :timer.tc(fn -> Sources.early_round(indexers, 120) end, :millisecond)

        assert late == 1
        assert elapsed < 600, "without on_late there is nothing to collect for"
      end)
    end
  end

  describe "what came back" do
    test "is episodes, packs, or both — read off the releases", %{scope: _scope} do
      single = release("[SubsPlease] Show - 03 (1080p)")
      pack = release("[Group] Show (01-12) [Batch]")

      assert Sources.scope_of([single]) == :episode
      assert Sources.scope_of([pack]) == :series
      assert Sources.scope_of([single, pack]) == :mixed
      assert Sources.scope_of([]) == :episode
    end
  end

  describe "through search/2" do
    test "an early window gives the straggler count and the usual shape", %{scope: scope} do
      Scope.run(scope, fn ->
        # A 1 ms window, so the one indexer cannot have answered. Which shape
        # comes back depends on the network: still answering is the three-part
        # ok with a straggler count, while a request that fails outright — no
        # route, a refused connection — is the failure itself. Both are the
        # contract, and asserting only the first made this fail on a slow
        # network, which is a test lying about the code.
        case Sources.search("laev early window probe", early_ms: 1) do
          {:ok, [], late: late, failed: failed} ->
            assert late >= 1
            assert is_list(failed)

          {:error, reason} ->
            assert reason != nil
        end
      end)
    end
  end
end
