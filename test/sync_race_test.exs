defmodule Laev.SyncRaceTest do
  use ExUnit.Case, async: false

  alias Laev.{Atomic, Scope, Sync}

  # One account lost 48 position marks between October and November: single
  # episodes inside finished series, films that had been rated and dated. Each
  # was a file read while a pull was rewriting it.
  #
  # `File.write/2` truncates and then fills, so there is a moment when the file
  # is empty. A second sync of the same scope reading `positions/` at that
  # moment saw "" where a "seen" was, decided it had changed, stamped it with a
  # fresh time and pushed it — and "newest wins" made every device agree that a
  # watched episode was unwatched.
  #
  # Three guards now, each enough on its own for the common case: the write is
  # atomic, an empty value is never a change, and two syncs of one scope do not
  # run at once.

  setup do
    dir = Path.join(System.tmp_dir!(), "laev-race-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    {:ok, dir: dir, scope: Scope.new(dir, %{})}
  end

  describe "a file being written is never seen empty" do
    test "a reader sees the old contents or the new ones", %{dir: dir} do
      path = Path.join(dir, "mal-40839-e8")
      File.write!(path, "seen")

      reader =
        Task.async(fn ->
          for _ <- 1..2_000, do: File.read(path)
        end)

      for n <- 1..200, do: Atomic.write(path, "#{n}")
      seen = Task.await(reader, 30_000)

      refute Enum.any?(seen, &(&1 == {:ok, ""})),
             "a reader caught the file empty — which is the whole bug"

      assert Enum.all?(seen, fn
               {:ok, body} -> body != ""
               {:error, :enoent} -> false
               _ -> false
             end),
             "and the file never went missing either"
    end

    test "the contents land, and no temporary file is left behind", %{dir: dir} do
      path = Path.join(dir, "movie-603")

      assert Atomic.write(path, "done") == :ok
      assert File.read!(path) == "done"
      assert Path.wildcard(Path.join(dir, "*.tmp*")) == []
    end

    test "and a write over an existing file replaces it whole", %{dir: dir} do
      path = Path.join(dir, "tv-1-s1e1")
      File.write!(path, "a much longer previous value")
      Atomic.write(path, "7")

      assert File.read!(path) == "7"
    end
  end

  describe "an empty value is not a change" do
    # The record as the server holds it, and the local file caught mid-write.
    @seen %{"data" => "seen", "updated_at" => 1_700_000_000, "deleted" => false}

    test "a position read as empty keeps what was known" do
      assert Sync.reconcile(:positions, "mal-40839-e8", "", @seen, 1_800_000_000) == @seen
    end

    test "whitespace is just as empty" do
      assert Sync.reconcile(:positions, "movie-603", "\n", @seen, 1_800_000_000) == @seen
    end

    # The thing it must not do: stamp it as the newest truth, which is what
    # pushed "" to the server and from there to every device.
    test "and never stamps it as newer" do
      record = Sync.reconcile(:positions, "movie-603", "", @seen, 1_800_000_000)

      assert record["updated_at"] == 1_700_000_000
      assert record["data"] == "seen"
    end

    # A real change still is one, or this guard would have frozen the file.
    test "a real value is still a change" do
      record = Sync.reconcile(:positions, "movie-603", "1312", @seen, 1_800_000_000)

      assert record["data"] == "1312"
      assert record["updated_at"] == 1_800_000_000
    end

    # Deleting a mark is done by removing the file (nil), which is a tombstone
    # and has to keep working.
    test "a removed file is still a deletion" do
      record = Sync.reconcile(:positions, "movie-603", nil, @seen, 1_800_000_000)

      assert record["deleted"]
    end

    test "and an empty value that was never known is not invented" do
      assert Sync.reconcile(:positions, "movie-603", "", nil, 1_800_000_000)["data"] == ""
    end
  end

  describe "between two records, the one that knows wins" do
    @seen %{"data" => "seen", "updated_at" => 1_700_000_000, "deleted" => false}
    @emptied %{"data" => "", "updated_at" => 1_900_000_000, "deleted" => false}

    # An empty value that reached the server from an older laev must not take a
    # real mark with it, however new its timestamp is.
    test "a newer empty does not beat an older seen" do
      assert Sync.pick_record(:positions, @emptied, @seen) == @seen
      assert Sync.pick_record(:positions, @seen, @emptied) == @seen
    end

    test "two real values still go by the clock" do
      older = %{"data" => "100", "updated_at" => 1_700_000_000, "deleted" => false}
      newer = %{"data" => "200", "updated_at" => 1_900_000_000, "deleted" => false}

      assert Sync.pick_record(:positions, older, newer) == newer
      assert Sync.pick_record(:positions, newer, older) == newer
    end

    # A deliberate deletion is a decision and still carries.
    test "and a tombstone is not outranked by knowing" do
      tombstone = %{"data" => "seen", "updated_at" => 1_900_000_000, "deleted" => true}

      assert Sync.pick_record(:positions, tombstone, @seen) == tombstone
    end
  end

  describe "two syncs of one scope" do
    test "do not run at the same time", %{scope: scope} do
      test = self()

      runner = fn name ->
        fn ->
          Scope.run(scope, fn ->
            Sync.alone(fn ->
              send(test, {:in, name})
              Process.sleep(120)
              send(test, {:out, name})
            end)
          end)
        end
      end

      a = Task.async(runner.(:a))
      Process.sleep(20)
      b = Task.async(runner.(:b))
      Task.await(a, 10_000)
      Task.await(b, 10_000)

      order = for _ <- 1..4, do: (receive do: (message -> message))

      assert [{:in, first}, {:out, first}, {:in, second}, {:out, second}] = order,
             "they interleaved: #{inspect(order)}"

      assert first != second
    end

    # `Laev.Shelf.rows/1` pushes while it renders, and a push can happen inside
    # a sync. If the lock were not re-entrant for one process that would hang a
    # page rather than protect it.
    test "nest without deadlocking", %{scope: scope} do
      assert Scope.run(scope, fn ->
               Sync.alone(fn -> Sync.alone(fn -> :inner_ran end) end)
             end) == :inner_ran
    end

    test "and a scope does not wait on another scope's sync", %{scope: scope} do
      other = Scope.new(Path.join(System.tmp_dir!(), "laev-race-other-#{System.unique_integer([:positive])}"), %{})
      test = self()

      held =
        Task.async(fn ->
          Scope.run(scope, fn ->
            Sync.alone(fn ->
              send(test, :holding)
              Process.sleep(400)
            end)
          end)
        end)

      assert_receive :holding, 1_000

      # The other scope's sync runs while this one is held.
      assert Scope.run(other, fn -> Sync.alone(fn -> :ran end) end) == :ran

      Task.await(held, 10_000)
    end
  end
end
