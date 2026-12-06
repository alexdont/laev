defmodule Laev.IndexerFailureTest do
  use ExUnit.Case, async: true

  alias Laev.Sources

  defp release(name), do: %{name: name, hash: name, size: 1, resolution: "1080p", source: "WEB"}

  describe "a site that failed is not an empty shelf" do
    test "nothing found while a site failed is reported as that failure" do
      # The bug: Nyaa answers 504, both episode queries come back empty, and
      # the caller is told "no sources found for …" — which says the episode
      # does not exist.
      assert Sources.outcome([{:ok, []}], [{:error, {:nyaa, 504}}], 0, false) ==
               {:error, {:nyaa, 504}}
    end

    test "nothing found with every site answering is still nothing found" do
      # Nobody having a film is a real answer and must stay one, or every empty
      # search would read as broken.
      assert Sources.outcome([{:ok, []}, {:ok, []}], [], 0, false) == {:ok, []}
    end

    test "no site answering at all is the first reason, or none given" do
      assert Sources.outcome([], [{:error, :timeout}, {:error, {:nyaa, 504}}], 0, false) ==
               {:error, :timeout}

      assert Sources.outcome([], [], 0, false) == {:error, :no_sources}
    end
  end

  describe "what came back is still worth having" do
    test "releases and a failure is a success" do
      got = [release("a")]

      assert Sources.outcome([{:ok, got}], [{:error, {:nyaa, 504}}], 0, false) == {:ok, got}
    end

    test "the plain shape is unchanged when nothing went wrong" do
      # Every caller matches on this; a third element would be a crash in each.
      assert Sources.outcome([{:ok, [release("a")]}], [], 0, false) == {:ok, [release("a")]}
    end

    test "asked to report, the failure comes back beside the releases" do
      assert {:ok, [_a], late: 0, failed: [{:nyaa, 504}]} =
               Sources.outcome([{:ok, [release("a")]}], [{:error, {:nyaa, 504}}], 0, true)
    end

    test "stragglers behind a deadline are still counted" do
      assert {:ok, [_a], late: 2, failed: []} =
               Sources.outcome([{:ok, [release("a")]}], [], 2, false)
    end

    test "nothing yet while sites are still answering is not nothing at all" do
      # A caller that set a deadline will ask again; "no sources" would be a
      # verdict on a search that has not finished. With a six-second budget and
      # a slow tracker this was the whole answer roki got.
      assert {:ok, [], late: 3, failed: []} = Sources.outcome([], [], 3, false)

      assert {:ok, [], late: 2, failed: [{:nyaa, 504}]} =
               Sources.outcome([], [{:error, {:nyaa, 504}}], 2, false)
    end

    test "the merge still dedups and orders" do
      big = %{release("big") | size: 9_000}
      small = release("small")

      assert {:ok, [%{name: "big"}, %{name: "small"}]} =
               Sources.outcome([{:ok, [small, big]}, {:ok, [big]}], [], 0, false)
    end
  end

  describe "an indexer that never answers" do
    test "is reported, and does not take the search down with it" do
      # `Task.await_many/2` raises when its time is up, and that exit used to
      # kill the whole search: one hung tracker, nothing from any of the
      # others. This is that case, with the waiting time turned down.
      slow = fn -> Process.sleep(60_000) end
      quick = fn -> {:ok, [release("a")]} end

      {oks, errors, late} = Sources.collect([quick, slow], 100, :fail)

      assert oks == [{:ok, [release("a")]}]
      assert errors == [{:error, :no_answer}]
      assert late == 0

      # And it reads as a failure rather than an empty answer.
      assert {:ok, [_a], late: 0, failed: [:no_answer]} =
               Sources.outcome(oks, errors, late, true)
    end

    test "behind a deadline it is a straggler instead, left running" do
      # A caller with somewhere to put "still checking" wants the count, not an
      # error: its request is in flight and the next search finds it cached.
      slow = fn -> Process.sleep(60_000) end

      assert {[], [], 1} = Sources.collect([slow], 100, :count)
    end

    test "every indexer failing is an error, not an empty list" do
      slow = fn -> Process.sleep(60_000) end

      {oks, errors, late} = Sources.collect([slow, slow], 100, :fail)

      assert Sources.outcome(oks, errors, late, false) == {:error, :no_answer}
    end
  end

  describe "a caller's own budget" do
    test "the anime path stops waiting for Torrentio when the budget is up" do
      # Torrentio runs beside the text search, so a budget that did not cover
      # it would mean nothing. Roki asked for six seconds and waited 30.
      slow = Task.async(fn -> Process.sleep(10_000) end)

      {elapsed, answer} = :timer.tc(fn -> Sources.await_torrentio(slow, 80) end, :millisecond)

      assert answer == {[], [:no_answer]}
      assert elapsed < 500, "waited #{elapsed} ms on a budget of 80"

      Task.shutdown(slow, :brutal_kill)
    end

    test "and waits for it when there is no budget" do
      quick = Task.async(fn -> {[:a_release], []} end)

      assert Sources.await_torrentio(quick, nil) == {[:a_release], []}
    end

    test "a budget reaches the indexers, where it is counted rather than failed" do
      # `unanswered_mode/1` is what makes the difference: with a deadline an
      # indexer that has not answered is a straggler to ask about again, not a
      # failure. Nil means the search is the last word, so it is a failure.
      assert Sources.unanswered_mode(6_000) == :count
      assert Sources.unanswered_mode(nil) == :fail
    end
  end

  describe "an indexer that raises" do
    test "is that site failing, not the search coming down" do
      # The task is linked to whoever is collecting, so a parse that trips over
      # a malformed feed used to take the whole search with it.
      good = fn -> {:ok, [release("a")]} end
      bad = fn -> raise "malformed feed" end

      {oks, errors, late} = Sources.collect([good, bad], 500, :fail)

      assert oks == [{:ok, [release("a")]}]
      assert [{:error, {:indexer_crashed, %RuntimeError{}}}] = errors
      assert late == 0

      # And it reads as a failure, so finding nothing because of it is not
      # reported as finding nothing.
      assert {:error, {:indexer_crashed, _}} = Sources.outcome([], errors, 0, false)
    end

    test "a throw is caught the same way" do
      assert {[], [{:error, {:indexer_crashed, {:throw, :nope}}}], 0} =
               Sources.collect([fn -> throw(:nope) end], 500, :fail)
    end
  end

  describe "the retry fits inside the wait" do
    test "every attempt plus its backoff lands before the task is given up on" do
      # A retry spent on a request nobody is listening for any more is worse
      # than no retry: the search is already over. Nyaa's own failures take
      # eight to sixteen seconds to arrive, so this arithmetic is the whole
      # reason the per-attempt window is shorter than the one it replaced.
      b = Sources.request_budget()

      for attempt <- [b.nyaa_attempt_ms, b.apibay_attempt_ms] do
        worst = b.attempts * attempt + (b.attempts - 1) * b.retry_delay_ms

        assert worst <= b.gather_ms,
               "#{b.attempts} attempts of #{attempt}ms (+#{b.retry_delay_ms}ms backoff) " <>
                 "is #{worst}ms, past the #{b.gather_ms}ms a search waits"
      end
    end

    test "there is more than one attempt" do
      assert Sources.request_budget().attempts >= 2
    end

    test "the request itself asks again — the retry cannot be on in name only" do
      # The arithmetic above is worth nothing if the request is still built
      # with `retry: false`, which is what it had.
      b = Sources.request_budget()
      opts = Sources.indexer_options(b.nyaa_attempt_ms)

      assert opts[:retry] == :transient
      assert opts[:max_retries] == b.attempts - 1
      assert opts[:max_retries] >= 1
      assert opts[:retry_delay] == b.retry_delay_ms
      assert opts[:receive_timeout] == b.nyaa_attempt_ms
    end

    test "without a deadline an unanswered indexer is a failure, not a straggler" do
      # It decides the shape: a search with no deadline of its own has to come
      # back as the two-element {:ok, releases} its callers match on, and a
      # straggler count would make it three.
      assert Sources.unanswered_mode(nil) == :fail
      assert Sources.unanswered_mode(2_000) == :count
    end
  end
end
