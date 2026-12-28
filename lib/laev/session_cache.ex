defmodule Laev.SessionCache do
  @moduledoc """
  What laev remembers for the length of one run, and for how long.

  Answers from TMDB about a show that is still airing are true when asked and
  wrong later: a session left open for a week is still holding last week's
  idea of how many episodes exist. Everything here therefore carries an age,
  and goes back to the source once it is past it.

  Two rules, both learned from the same bug:

    * **Nothing is remembered.** A lookup that came back empty — no count, no
      next episode — is exactly the answer that changes when an episode drops,
      so it is never cached. Asking again costs one request; being wrong costs
      the user the episode they sat down to watch.
    * **Identity is not news.** Things that cannot change (a title's MyAnimeList
      id) don't belong here; cache those outright.

  Per-process, like the process dictionary it is built on: each laev run has
  its own, and nothing survives the exit.

  And per *scope* within that process, because a process is not always one
  person: a server looping over accounts, or answering two of them in turn,
  would otherwise hand the second one the first one's answers — which it did,
  the first time this was tried, and the symptom was a watchlist count of five
  where it should have read twenty-seven.
  """

  # Whose answer this is. Unscoped it is the same key it always was.
  defp scoped(key), do: {__MODULE__, Laev.Scope.tag(), key}

  @doc """
  Everything cached in this process, to hand to another one.

  Per-process is the right lifetime and the wrong boundary for work that fans
  out: `Laev.Shelf` reads the whole account once and caches it — "a shelf of
  eighty titles should not read the tick log eighty times" — and then builds
  its rows in eight tasks, each starting with an empty dictionary and reading
  the tick log again. On one account that was 89 reads of it, 159,676 file
  reads and 37 million JSON decodes for a page that had already been told
  everything it needed.

  So `Laev.Scope`'s tasks carry these along with the scope. The keys hold the
  scope tag they were cached under, so what travels cannot be read as another
  account's answer.
  """
  @spec export() :: [{tuple(), term()}]
  def export do
    for {{__MODULE__, _tag, _key}, _value} = entry <- Process.get(), do: entry
  end

  @doc "Take entries from `export/0` into this process."
  @spec import([{tuple(), term()}]) :: :ok
  def import(entries) when is_list(entries) do
    Enum.each(entries, fn {key, value} -> Process.put(key, value) end)
  end

  @doc """
  The cached value for `key`, or `fun.()` when there is none or it has aged
  past `ttl_s` seconds. `nil` results are returned but never stored.
  """
  def fetch(key, ttl_s, fun) when is_integer(ttl_s) and is_function(fun, 0) do
    case get(key, ttl_s) do
      nil ->
        case fun.() do
          nil -> nil
          value -> put(key, value)
        end

      value ->
        value
    end
  end

  @doc "The cached value for `key` if it is younger than `ttl_s`, else nil."
  def get(key, ttl_s) when is_integer(ttl_s) do
    now = System.os_time(:second)

    case Process.get(scoped(key), :miss) do
      {value, at} when now - at <= ttl_s -> value
      _ -> nil
    end
  end

  @doc "Remember `value` under `key`, starting its clock now. Returns it."
  def put(key, value) do
    Process.put(scoped(key), {value, System.os_time(:second)})
    value
  end

  @doc "Drop a key, so the next `fetch/3` goes back to the source."
  def forget(key), do: Process.delete(scoped(key))

  @doc false
  # Tests and anything that needs to know whether a value is being held.
  def peek(key) do
    case Process.get(scoped(key), :miss) do
      {value, _at} -> {:ok, value}
      _ -> :miss
    end
  end
end
