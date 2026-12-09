defmodule Laev.Progress do
  @moduledoc """
  What a play is doing, as it does it, in one ordered stream.

  Pressing play and waiting is four things in a row: finding releases, checking
  which of them a provider can serve, preparing a stream the player can read,
  and the first bytes arriving. Every caller used to reconstruct those from
  different signals — the terminal from its own prints, a web app from
  `Laev.Sources`' return, `Laev.Providers`' notify, `Laev.Remux.await_ready/3` and
  finally its own player — and so no two callers could describe the same slow
  play in the same words, nor tell you *which* part was slow.

  So the parts that know report it here instead, and whoever is watching gets
  the same facts in the same order with the same clock on them.

  ## The events

  Every event is a map with `:event`, `:at_ms` (since this progress was
  started) and whatever that event knows. One shape, because a caller that
  wants to draw a card or a line matches once and reads the rest:

      %{event: :stage,     at_ms: 0,    stage: :searching, indexers: 4}
      %{event: :found,     at_ms: 812,  releases: 8, late: 2}
      %{event: :late,      at_ms: 3140, releases: 10}
      %{event: :stage,     at_ms: 820,  stage: :checking, of: 8}
      %{event: :checked,   at_ms: 2310, hash: "…", result: :ok,
                           ms: 1490, steps: %{add: 641, info: 85, links: 700}}
      %{event: :stage,     at_ms: 2320, stage: :preparing, how: :copy}
      %{event: :ready,     at_ms: 3380, seconds: 8.0, segments: 2}
      %{event: :stage,     at_ms: 3390, stage: :playing}
      %{event: :failed,    at_ms: 2300, stage: :checking, reason: :not_cached}

  `:stage` says a new thing has started; the events between two stages belong
  to the first of them. Nothing promises every stage appears — a play served
  from a release already in the account skips preparing altogether, and a play
  that fails stops where it failed.

  ## Reporting into it

      progress = Laev.Progress.new(self())          # messages: {:laev_progress, event}
      progress = Laev.Progress.new(&IO.inspect/1)   # or a function

      Laev.Progress.stage(progress, :searching, indexers: 4)
      Laev.Progress.event(progress, :found, releases: 8, late: 2)
      Laev.Progress.failed(progress, :checking, :not_cached)

  `nil` is a valid progress and does nothing, so the code that reports does not
  have to know whether anybody is listening:

      Laev.Progress.stage(nil, :searching, indexers: 4)   # :ok

  `Laev.Progress.Line` folds this stream into the one line the terminal prints.
  """

  @enforce_keys [:sink, :started]
  defstruct [:sink, :started]

  @type t :: %__MODULE__{sink: pid() | (map() -> any()), started: integer()}
  @type stage :: :searching | :checking | :preparing | :playing

  @doc """
  A progress reporting to `sink`: a pid, which receives
  `{:laev_progress, event}`, or a function of one argument.

  The clock starts here, so this is created where the play starts rather than
  where the first event happens — otherwise "searching 0.8 s" measures from the
  moment searching ended.
  """
  @spec new(pid() | (map() -> any())) :: t()
  def new(sink) when is_pid(sink) or is_function(sink, 1) do
    %__MODULE__{sink: sink, started: now()}
  end

  @doc "A new stage of the play has started."
  @spec stage(t() | nil, stage(), keyword() | map()) :: :ok
  def stage(progress, stage, meta \\ []), do: emit(progress, :stage, Map.put(map(meta), :stage, stage))

  @doc "Something happened inside the stage that is running."
  @spec event(t() | nil, atom(), keyword() | map()) :: :ok
  def event(progress, name, meta \\ []), do: emit(progress, name, map(meta))

  @doc """
  The play stopped here, with the reason the stage gives for it — the same
  reasons the callers already turn into sentences.
  """
  @spec failed(t() | nil, stage(), term()) :: :ok
  def failed(progress, stage, reason),
    do: emit(progress, :failed, %{stage: stage, reason: reason})

  @doc "Milliseconds since this progress was started."
  @spec elapsed(t() | nil) :: non_neg_integer()
  def elapsed(%__MODULE__{started: started}), do: now() - started
  def elapsed(nil), do: 0

  # Nobody listening is the ordinary case — the terminal without --verbose, a
  # library caller that did not ask — so it has to cost nothing and raise
  # nothing.
  defp emit(nil, _name, _meta), do: :ok

  defp emit(%__MODULE__{sink: sink, started: started}, name, meta) do
    event = Map.merge(meta, %{event: name, at_ms: now() - started})

    case sink do
      pid when is_pid(pid) -> send(pid, {:laev_progress, event})
      fun when is_function(fun, 1) -> fun.(event)
    end

    :ok
  rescue
    # A sink that raises is the watcher's problem and must not become the
    # play's: this is a progress report, not the work.
    _ -> :ok
  end

  defp map(meta) when is_list(meta), do: Map.new(meta)
  defp map(%{} = meta), do: meta

  defp now, do: System.monotonic_time(:millisecond)
end
