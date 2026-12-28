defmodule Laev.SessionCacheTravelTest do
  use ExUnit.Case, async: false

  alias Laev.{Scope, SessionCache}

  # `Laev.Shelf` reads the whole account once and caches it — "a shelf of
  # eighty titles should not read the tick log eighty times" — and then builds
  # its rows in eight tasks. The cache lives in the process dictionary, so
  # every task started with an empty one and read the tick log again: 89 reads
  # of it, 159,676 file reads and 37 million JSON decodes for a page that had
  # already been told everything it needed. Measured on this laptop, a smaller
  # account: 3,459 ms a shelf, and 1,300 ms once the cache travelled.
  #
  # The counter here is in ETS on purpose: a child process cannot be counted in
  # the parent's own memory, which is the whole problem in miniature.

  setup do
    dir = Path.join(System.tmp_dir!(), "laev-cache-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    table = :ets.new(:builds, [:public, :set])
    on_exit(fn -> File.rm_rf(dir) end)
    {:ok, scope: Scope.new(dir, %{}), table: table}
  end

  defp counted(table, value) do
    fn ->
      :ets.update_counter(table, :builds, 1, {:builds, 0})
      value
    end
  end

  defp builds(table) do
    case :ets.lookup(table, :builds) do
      [{:builds, n}] -> n
      [] -> 0
    end
  end

  describe "what a task is given" do
    test "an answer already read is not read again in the tasks", %{scope: scope, table: table} do
      Scope.run(scope, fn ->
        # The shelf's own shape: read once here, then fan out.
        assert SessionCache.fetch(:expensive, 30, counted(table, %{a: 1})) == %{a: 1}

        1..8
        |> Scope.async_stream(fn _ -> SessionCache.fetch(:expensive, 30, counted(table, %{a: 1})) end)
        |> Stream.run()

        assert builds(table) == 1, "eight tasks read it #{builds(table) - 1} more times than needed"
      end)
    end

    test "and it is the same answer, not merely as many of them", %{scope: scope, table: table} do
      Scope.run(scope, fn ->
        SessionCache.fetch(:answer, 30, counted(table, :from_the_parent))

        [{:ok, seen}] =
          [1] |> Scope.async_stream(fn _ -> SessionCache.fetch(:answer, 30, fn -> :rebuilt end) end) |> Enum.to_list()

        assert seen == :from_the_parent
      end)
    end

    test "a single task carries it too, not only a stream", %{scope: scope, table: table} do
      Scope.run(scope, fn ->
        SessionCache.fetch(:expensive, 30, counted(table, :value))

        task = Scope.async(fn -> SessionCache.fetch(:expensive, 30, counted(table, :value)) end)

        assert Task.await(task) == :value
        assert builds(table) == 1
      end)
    end

    test "nothing read yet means the task reads it, as it always did", %{scope: scope, table: table} do
      Scope.run(scope, fn ->
        task = Scope.async(fn -> SessionCache.fetch(:cold, 30, counted(table, :value)) end)

        assert Task.await(task) == :value
        assert builds(table) == 1, "the task is where it had to happen"
      end)
    end
  end

  describe "whose answer it is" do
    test "another account's entries are not readable as this one's", %{table: table} do
      one = Scope.new(Path.join(System.tmp_dir!(), "laev-cache-one-#{System.unique_integer([:positive])}"), %{})
      two = Scope.new(Path.join(System.tmp_dir!(), "laev-cache-two-#{System.unique_integer([:positive])}"), %{})

      Scope.run(one, fn -> SessionCache.fetch(:count, 30, counted(table, 27)) end)

      # The same process, a different scope: the key carries the scope's tag,
      # so what was cached for one account cannot be read as the other's — a
      # watchlist count of five where it should have read twenty-seven, the
      # first time this was tried.
      Scope.run(two, fn ->
        assert SessionCache.fetch(:count, 30, counted(table, 5)) == 5
      end)

      assert builds(table) == 2, "both accounts answered for themselves"
    end

    test "and the tasks of one scope do not see the other's", %{table: table} do
      one = Scope.new(Path.join(System.tmp_dir!(), "laev-cache-a-#{System.unique_integer([:positive])}"), %{})
      two = Scope.new(Path.join(System.tmp_dir!(), "laev-cache-b-#{System.unique_integer([:positive])}"), %{})

      Scope.run(one, fn -> SessionCache.fetch(:count, 30, counted(table, 27)) end)

      got =
        Scope.run(two, fn ->
          [{:ok, value}] =
            [1] |> Scope.async_stream(fn _ -> SessionCache.fetch(:count, 30, fn -> 5 end) end) |> Enum.to_list()

          value
        end)

      assert got == 5
    end
  end

  describe "the shelf reads before it fans out" do
    test "so the expensive answers are the caller's, not each task's", %{scope: scope} do
      Scope.run(scope, fn ->
        # One row is enough to make the page build anything at all.
        Laev.Anime.put_many(%{
          4242 => %{
            title: "Something",
            status: "watching",
            episodes: 12,
            episodes_watched: nil,
            score: nil,
            updated: 1_700_000_000
          }
        })

        Laev.Position.set_watched(%{type: "tv", tmdb_id: nil, mal_id: 4242, episode: 1}, true)

        Laev.Shelf.rows()

        cached = for {{SessionCache, _tag, key}, _value} <- Process.get(), do: key

        # These three are read nowhere but inside a row builder, so the caller
        # holding them afterwards is the proof that they were read once here
        # rather than once per task. Measured without this: 3,459 ms a shelf,
        # against 1,300 ms with it.
        for key <- [:watch_dates, :measured_by_item, :claimed_dates] do
          assert key in cached, "#{key} was left to the tasks to read, one each"
        end
      end)
    end
  end

  describe "what travels" do
    test "is this cache's entries and nothing else of the dictionary", %{scope: scope} do
      Scope.run(scope, fn ->
        Process.put(:something_else_entirely, :private)
        SessionCache.fetch(:mine, 30, fn -> :value end)

        exported = SessionCache.export()

        assert Enum.all?(exported, fn {{module, _tag, _key}, _value} -> module == SessionCache end)
        refute Enum.any?(exported, fn {_key, value} -> value == :private end)
      end)
    end
  end
end
