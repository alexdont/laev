defmodule Laev.Hedge do
  @moduledoc """
  Race a ranked list of candidates, one at a time, starting another beside the
  first when it is slow, and take the best-ranked of whatever answers.

  This is how laev picks a source to play. The list is in rank order, so the
  first candidate is the one wanted; probing all of them would be slower *and*
  dearer, because a page is only as quick as its slowest member. But probing
  them strictly one after another is worse than it sounds: one real page had
  two candidates fail in 1.5s and 1.3s and a third hang for 11.8s — fifteen
  seconds of nothing, served in series.

  So: start the first. If it has not answered within `delay_ms`, start the
  second *beside* it rather than after it, up to `max_parallel` at once. The
  first success wins, and where more than one has answered by then, the
  best-ranked of them does.

  What that trades: on a play where the leader answers in time — most of them —
  the pick is exactly what probing everything would have chosen. Once hedging
  has started it can be a lower-ranked candidate, which is the point: a good
  answer now beats a marginally better one later.

  ## Using it

      Laev.Hedge.run(sources, &resolve/1, delay_ms: 2_500, max_parallel: 3)

  `probe` is called with one candidate and returns `{:ok, result}` or
  `{:error, reason}`; it runs in a task of its own, inside the caller's scope.

      {:ok, result, candidate, %{failed: [...], untried: [...]}}
      {:error, :all_failed, %{failed: [...], untried: []}}

  `untried` is what was never asked, in rank order, so a caller can offer them
  as "more sources" rather than throwing the ranking away and starting again.

  `notify` is called with `{:trying, candidate}` when one is started first,
  `{:hedging, candidate}` when one is started beside a slow one, and
  `{:failed, candidate, reason}` as answers come back — enough to draw a list
  that fills in as it goes.

  A probe has to terminate on its own — of itself, `run/3` waits as long as the
  probes do. `Laev.Providers.resolve_best/2` passes a prober with its own
  patience; anything else should do the same.

  A loser is abandoned, not awaited: `Task.shutdown(task, :brutal_kill)`. Where
  a probe leaves something behind on somebody's account, the caller is
  responsible for cleaning that up — `Laev.RD.Ledger` is laev's answer to it.
  """

  @delay_ms 2_500
  @max_parallel 3

  @type candidate :: term()
  @type outcome :: {:ok, term()} | {:error, term()}
  @type leftovers :: %{failed: [{candidate(), term()}], untried: [candidate()]}

  @doc """
  Race `candidates` through `probe`, best-ranked first. See the module doc.
  """
  @spec run([candidate()], (candidate() -> outcome()), keyword()) ::
          {:ok, term(), candidate(), leftovers()} | {:error, :all_failed, leftovers()}
  def run(candidates, probe, opts \\ []) when is_list(candidates) and is_function(probe, 1) do
    state = %{
      notify: Keyword.get(opts, :notify, fn _event -> :ok end),
      delay: Keyword.get(opts, :delay_ms, @delay_ms),
      max_parallel: Keyword.get(opts, :max_parallel, @max_parallel),
      probe: probe,
      # Every probe reports under this, so the race can wait on its own
      # messages and nothing else. The caller's process has other tasks in
      # flight — the subtitle fetch, for one — and receiving a bare
      # `{ref, result}` would swallow their replies and hang whoever was
      # waiting for them.
      tag: make_ref(),
      owner: self()
    }

    outcome = race(Enum.with_index(candidates), [], [], state)
    flush(state.tag)
    outcome
  end

  # A probe that was abandoned may have answered on its way out. Its message is
  # addressed to a race that is over, so it goes rather than sitting in the
  # caller's mailbox for the rest of the run.
  defp flush(tag) do
    receive do
      {:laev_hedge, ^tag, _index, _outcome} -> flush(tag)
    after
      0 -> :ok
    end
  end

  # Nothing left to try and nothing still trying.
  defp race([], [], failed, _state),
    do: {:error, :all_failed, %{failed: Enum.reverse(failed), untried: []}}

  defp race(queue, flight, failed, state) do
    # Always something in the air: the best candidate not yet tried goes first.
    {queue, flight} = launch(queue, flight, state)

    if flight == [] do
      {:error, :all_failed, %{failed: Enum.reverse(failed), untried: untried(queue, [])}}
    else
      # The next companion goes `delay` after the one just launched. With
      # nothing left to launch there is nothing to wake up for, and waiting on
      # a timer we would have no use for is how a probe's answer went unnoticed
      # for up to the whole delay.
      until = if room?(queue, flight, state), do: deadline(state.delay), else: :infinity

      wait(queue, flight, failed, state, until)
    end
  end

  # Waiting for whichever happens first: a probe answering, or the moment to
  # start another beside it.
  defp wait(queue, flight, failed, state, until) do
    tag = state.tag

    receive do
      {:laev_hedge, ^tag, index, outcome} ->
        answered(queue, flight, failed, state, index, outcome)
    after
      left(until) -> race(queue, flight, failed, state)
    end
  end

  defp answered(queue, flight, failed, state, index, outcome) do
    {[{^index, candidate, task}], rest} =
      Enum.split_with(flight, fn {i, _candidate, _task} -> i == index end)

    # It has answered, so there is nothing to shut down — just stop watching it.
    Task.shutdown(task, :brutal_kill)

    case outcome do
      {:ok, result} ->
        # The best-ranked of what has answered is this one: anything better
        # ranked that had already answered would have ended the race then, and
        # anything better ranked still running is what the delay was for. A
        # good answer now beats a marginally better one later.
        for {_i, _c, other} <- rest, do: Task.shutdown(other, :brutal_kill)

        {:ok, result, candidate,
         %{failed: Enum.reverse(failed), untried: untried(queue, rest)}}

      {:error, reason} ->
        state.notify.({:failed, candidate, reason})

        # A slot has come free, so the next candidate starts now rather than
        # waiting out a delay meant for a probe that is no longer running.
        race(queue, rest, [{candidate, reason} | failed], state)
    end
  end

  defp room?(queue, flight, state), do: queue != [] and length(flight) < state.max_parallel

  defp deadline(delay), do: System.monotonic_time(:millisecond) + delay

  defp left(:infinity), do: :infinity
  defp left(until), do: max(until - System.monotonic_time(:millisecond), 0)

  defp launch(queue, flight, state) do
    cond do
      queue != [] and flight == [] ->
        [{candidate, index} | rest] = queue
        state.notify.({:trying, candidate})
        {rest, [start(index, candidate, state)]}

      # One more alongside what is already running, while the cap allows.
      queue != [] and length(flight) < state.max_parallel ->
        [{candidate, index} | rest] = queue
        state.notify.({:hedging, candidate})
        {rest, flight ++ [start(index, candidate, state)]}

      true ->
        {queue, flight}
    end
  end

  # A probe that raises is that candidate failing, not the race coming down:
  # the task is linked to the caller, so without this one bad candidate would
  # take the whole play with it.
  defp start(index, candidate, state) do
    %{probe: probe, tag: tag, owner: owner} = state

    task =
      Laev.Scope.async(fn ->
        outcome =
          try do
            probe.(candidate)
          rescue
            error -> {:error, {:probe_crashed, error}}
          catch
            kind, value -> {:error, {:probe_crashed, {kind, value}}}
          end

        # Reported rather than returned, so the race can wait on exactly its
        # own answers. The task's own reply still arrives and is ignored —
        # `Task.shutdown/2` collects it.
        send(owner, {:laev_hedge, tag, index, normalise(outcome)})
        outcome
      end)

    {index, candidate, task}
  end

  # A probe is documented as returning {:ok, result} | {:error, reason}. One
  # that returns something else is that candidate failing, not a reason to
  # crash the play — the same judgement `start/3` already makes about a probe
  # that raises.
  defp normalise({:ok, _result} = ok), do: ok
  defp normalise({:error, _reason} = error), do: error
  defp normalise(other), do: {:error, {:probe_returned, other}}

  # What was never asked: the queue, and whatever was abandoned mid-flight,
  # back in rank order so a caller can carry on down the list.
  defp untried(queue, still) do
    abandoned = for {index, candidate, _task} <- still, do: {candidate, index}

    (queue ++ abandoned)
    |> Enum.sort_by(fn {_candidate, index} -> index end)
    |> Enum.map(fn {candidate, _index} -> candidate end)
  end
end
