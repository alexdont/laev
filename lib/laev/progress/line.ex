defmodule Laev.Progress.Line do
  @moduledoc """
  A play's progress as one line: `searching 0.8s · checking 2/8 · preparing
  (copy) 1.2s · ▶`.

  A fold over `Laev.Progress` events and nothing else — no terminal, no state
  of its own, no clock. Hand it each event as it arrives and it hands back the
  line to show; the terminal prints it, and a web app that wants the same
  sentence in a loading card can read the same figures off the same struct
  rather than inventing its own.

  Stages that have finished keep their time, so a line that reaches the player
  says where the wait went:

      searching 0.8s · checked 8 in 1.5s · preparing (copy) 1.2s · ▶

  Nothing is guessed. A stage that never happened is absent from the line, not
  reported as instant — a release already in the account needs no preparing,
  and saying "preparing 0.0s" about it would be a small lie about a real play.
  """

  defstruct stage: nil,
            at: %{},
            done: %{},
            found: nil,
            late: 0,
            of: nil,
            checked: 0,
            bad: 0,
            how: nil,
            ready: nil,
            failed: nil

  @type t :: %__MODULE__{}

  @doc "An empty line, before anything has happened."
  @spec new() :: t()
  def new, do: %__MODULE__{}

  @doc """
  Fold one event in. Unknown events are ignored, so a laev that learns a new
  one does not break a caller folding with an older copy of this.
  """
  @spec update(t(), map()) :: t()
  def update(%__MODULE__{} = line, %{event: :stage, stage: stage, at_ms: at} = event) do
    %{
      line
      | stage: stage,
        at: Map.put(line.at, stage, at),
        done: close(line, at),
        # Each stage says the one thing its line needs: how many releases there
        # are to check, and how the stream is being prepared.
        of: event[:of] || line.of,
        how: event[:how] || line.how
    }
  end

  def update(%__MODULE__{} = line, %{event: :found} = event) do
    # Finding *is* the end of searching — the stage does not need the next one
    # to start before it can say how long it took.
    %{line | found: event[:releases], late: event[:late] || 0}
    |> conclude(:searching, event[:at_ms])
  end

  def update(%__MODULE__{} = line, %{event: :late} = event) do
    %{line | found: (line.found || 0) + (event[:releases] || 0), late: 0}
  end

  def update(%__MODULE__{} = line, %{event: :checked} = event) do
    if event[:result] == :ok,
      do: %{line | checked: line.checked + 1},
      else: %{line | checked: line.checked + 1, bad: line.bad + 1}
  end

  def update(%__MODULE__{} = line, %{event: :ready} = event) do
    %{line | ready: event[:seconds]}
    |> conclude(:preparing, event[:at_ms])
  end

  def update(%__MODULE__{} = line, %{event: :failed} = event) do
    %{line | failed: {event[:stage], event[:reason]}}
  end

  def update(%__MODULE__{} = line, _other), do: line

  @doc "Fold a whole stream in, for a caller that kept the events."
  @spec collect([map()]) :: t()
  def collect(events), do: Enum.reduce(events, new(), &update(&2, &1))

  @doc """
  The line to show, as a string.

      iex> Laev.Progress.Line.new()
      ...> |> Laev.Progress.Line.update(%{event: :stage, stage: :searching, at_ms: 0, indexers: 4})
      ...> |> Laev.Progress.Line.update(%{event: :found, at_ms: 800, releases: 8, late: 2})
      ...> |> Laev.Progress.Line.render()
      "searching 0.8s · 8 releases · 2 sites still answering"
  """
  @spec render(t()) :: String.t()
  def render(%__MODULE__{failed: {stage, reason}} = line) do
    [parts(line), ["#{stage} failed: #{say(reason)}"]]
    |> Enum.concat()
    |> Enum.join(" · ")
  end

  def render(%__MODULE__{} = line), do: line |> parts() |> Enum.join(" · ")

  defp parts(line) do
    [searching(line), releases(line), checking(line), preparing(line), playing(line)]
    |> Enum.reject(&is_nil/1)
  end

  defp searching(%{at: %{searching: _}} = line) do
    case took(line, :searching) do
      nil -> "searching"
      ms -> "searching #{seconds(ms)}"
    end
  end

  defp searching(_line), do: nil

  defp releases(%{found: nil}), do: nil

  defp releases(%{found: found, late: late}) do
    [
      "#{found} release#{if found == 1, do: "", else: "s"}",
      if(late > 0, do: "#{late} site#{if late == 1, do: "", else: "s"} still answering")
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp checking(%{at: %{checking: _}} = line) do
    case {took(line, :checking), line.of} do
      {nil, nil} -> "checking #{line.checked}"
      {nil, of} -> "checking #{line.checked}/#{of}"
      {ms, _of} -> "checked #{line.checked} in #{seconds(ms)}#{bad(line)}"
    end
  end

  defp checking(_line), do: nil

  defp bad(%{bad: 0}), do: ""
  defp bad(%{bad: bad}), do: " (#{bad} unplayable)"

  defp preparing(%{at: %{preparing: _}} = line) do
    how = if line.how, do: " (#{line.how})", else: ""

    case took(line, :preparing) do
      nil -> "preparing#{how}"
      ms -> "preparing#{how} #{seconds(ms)}"
    end
  end

  defp preparing(_line), do: nil

  defp playing(%{at: %{playing: _}}), do: "▶"
  defp playing(_line), do: nil

  # A stage's time is known once it has concluded — by its own closing event
  # where it has one (`:found`, `:ready`) or by the next stage starting, which
  # is how checking ends, there being no event for "that was the last one". The
  # stage still running has no duration yet, which is why the line says
  # "checking 2/8" rather than "checking 0.0s".
  defp took(line, stage), do: Map.get(line.done, stage)

  defp conclude(line, stage, at) when is_integer(at) do
    case Map.get(line.at, stage) do
      nil -> line
      started -> %{line | done: Map.put_new(line.done, stage, at - started)}
    end
  end

  defp conclude(line, _stage, _at), do: line

  defp close(%{stage: nil}, _at), do: %{}

  defp close(%{stage: stage, at: at, done: done}, now) do
    case Map.get(at, stage) do
      nil -> done
      started -> Map.put(done, stage, now - started)
    end
  end

  defp seconds(ms), do: "#{:erlang.float_to_binary(ms / 1000, decimals: 1)}s"

  defp say(reason) when is_atom(reason), do: reason |> to_string() |> String.replace("_", " ")
  defp say(reason) when is_binary(reason), do: reason
  defp say(reason), do: inspect(reason)
end
