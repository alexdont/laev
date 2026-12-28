defmodule Laev.SyncStraysTest do
  use ExUnit.Case, async: true

  alias Laev.Sync

  # The whole bundle is one body on one request, so what is in it decides
  # whether the request is accepted at all. `read_dir/1` took whatever was in a
  # synced directory, and `Laev.Days` keeps a `.log.bak` beside a log it folds —
  # a local copy, so there is a way back from a bad fold, and meaningless on any
  # other machine. It went up with the rest and down onto every device.
  #
  # Measured on this account: 665 KiB of a 1.64 MiB document, one file. A Mac
  # reported `exit: offline ({:http, 413, "Content Too Large"})`, which was two
  # faults in one line — the server refusing a body is not being offline, and
  # the body was that much bigger than it had any reason to be.

  describe "what belongs in the document" do
    test "the records laev writes" do
      assert Sync.own_record?("movie-863")
      assert Sync.own_record?("tv-1399-s1e2")
      assert Sync.own_record?("mal-5114-e12")
      assert Sync.own_record?("4ebb49dd.log"), "the day logs are records, it is their backups that are not"
    end

    test "and not the copy kept beside a folded log" do
      refute Sync.own_record?("4ebb49dd.log.bak")
      refute Sync.own_record?("anything.bak")
    end

    test "nor a half-written file, nor whatever the desktop left there" do
      refute Sync.own_record?("movie-863.tmp")
      refute Sync.own_record?(".DS_Store"), "every Mac has one of these in every directory"
      refute Sync.own_record?(".hidden")
    end
  end

  describe "what is read off the disk to send" do
    setup do
      dir = Path.join(System.tmp_dir!(), "laev-strays-#{System.unique_integer([:positive])}")
      File.mkdir_p!(Path.join(dir, "watched"))
      File.mkdir_p!(Path.join(dir, "positions"))
      previous = Application.get_env(:laev, :data_dir)
      Application.put_env(:laev, :data_dir, dir)

      on_exit(fn ->
        File.rm_rf(dir)

        if previous,
          do: Application.put_env(:laev, :data_dir, previous),
          else: Application.delete_env(:laev, :data_dir)
      end)

      {:ok, dir: dir}
    end

    test "is the records, and nothing else that happens to be in the directory", %{dir: dir} do
      File.write!(Path.join([dir, "watched", "4ebb49dd.log"]), "2026-12-01 3600\n")
      File.write!(Path.join([dir, "watched", "4ebb49dd.log.bak"]), String.duplicate("x", 40_000))
      File.write!(Path.join([dir, "watched", ".DS_Store"]), "junk")
      File.write!(Path.join([dir, "positions", "movie-863"]), "seen")

      bundle = Sync.read_local()

      assert Map.keys(bundle.watched) == ["4ebb49dd.log"]
      assert Map.keys(bundle.positions) == ["movie-863"]
    end

    test "folds this machine's day log first, rather than sending all of it", %{dir: dir} do
      # The log folds inside `totals/0`, which only runs when Stats is opened —
      # so a device nobody opens Stats on sent every five-second line on every
      # sync. Gathering is the other moment it has to happen.
      path = Laev.Position.log_file()
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, Enum.map_join(1..6_000, "\n", fn _ -> "2026-12-01 5" end) <> "\n")

      bundle = Sync.read_local()
      sent = bundle.watched[Path.basename(path)]

      assert String.split(sent, "\n", trim: true) |> length() == 1,
             "the whole log went into the document"

      assert sent =~ "2026-12-01 30000", "and folding has to keep the seconds"
      _ = dir
    end

    test "which is what keeps the document under the size that was refused", %{dir: dir} do
      # The one that mattered: 665 KiB of a 1.64 MiB document was a single
      # backup file, and the document is one body on one request.
      File.write!(Path.join([dir, "watched", "a.log"]), "small")
      File.write!(Path.join([dir, "watched", "a.log.bak"]), String.duplicate("x", 500_000))

      sent = Sync.read_local() |> Map.get(:watched) |> Jason.encode!() |> byte_size()

      assert sent < 1_000, "the backup went up with it: #{sent} bytes"
    end
  end

  describe "a stray already in the document" do
    @now 1_800_000_000

    test "is retired, and retired empty" do
      # An ordinary tombstone keeps `old["data"]` — which for a 665 KiB copy of
      # a log is the problem rather than the fix. The document has to actually
      # get smaller, or the sync that was refused is refused again.
      old = %{"data" => String.duplicate("x", 50_000), "updated_at" => @now - 100, "deleted" => false}

      assert %{"deleted" => true, "data" => ""} = Sync.reconcile(:watched, "a.log.bak", nil, old, @now)
    end

    test "even while a device that has not updated yet still holds it" do
      # `cur` is what is on this disk. Once it is filtered this is always nil,
      # but an older laev elsewhere keeps sending the file, and the answer does
      # not depend on who still has a copy.
      old = %{"data" => "old", "updated_at" => @now - 100, "deleted" => false}

      assert %{"deleted" => true, "data" => ""} =
               Sync.reconcile(:watched, "a.log.bak", "still here", old, @now)
    end

    test "and once retired it stays put rather than being rewritten each sync" do
      # Otherwise every sync bumps `updated_at` on a record nobody wants, and
      # every device pulls the change.
      retired = %{"data" => "", "updated_at" => @now - 5_000, "deleted" => true}

      assert Sync.reconcile(:watched, "a.log.bak", nil, retired, @now) == retired
    end
  end

  describe "a record that does belong" do
    @now 1_800_000_000

    test "is tombstoned the old way, keeping what it held" do
      # The rule above is for strays only. A real record that went away keeps
      # its data in the tombstone, which is what the merge compares against.
      old = %{"data" => "seen", "updated_at" => @now - 100, "deleted" => false}

      assert %{"deleted" => true, "data" => "seen"} = Sync.reconcile(:positions, "movie-863", nil, old, @now)
    end

    test "and a log itself is still an ordinary record" do
      old = %{"data" => "2026-12-01 3600", "updated_at" => @now - 100, "deleted" => false}

      assert %{"deleted" => false, "data" => "2026-12-02 7200"} =
               Sync.reconcile(:watched, "4ebb49dd.log", "2026-12-02 7200", old, @now)
    end
  end

  describe "a document too big for one request" do
    defp rec(data), do: %{"data" => data, "updated_at" => 1_800_000_000, "deleted" => false}

    defp bundle(pairs) do
      base = for coll <- Sync.collections(), into: %{}, do: {coll, %{}}
      Enum.reduce(pairs, base, fn {coll, key, data}, acc -> put_in(acc, [coll, key], rec(data)) end)
    end

    defp records_in(batches) do
      for b <- batches, {coll, map} <- b, {key, r} <- map, do: {coll, key, r}
    end

    test "goes in pieces that each fit" do
      pairs = for n <- 1..400, do: {:positions, "movie-#{n}", String.duplicate("x", 1_000)}
      batches = Sync.batch(bundle(pairs), 50_000)

      assert length(batches) > 1, "400 KB of records did not fit in one 50 KB body"

      for b <- batches do
        assert byte_size(Jason.encode!(b)) <= 50_000 * 1.2,
               "a batch came out at #{byte_size(Jason.encode!(b))} bytes"
      end
    end

    test "and every record arrives exactly once, in its own collection" do
      # The merge is last-write-wins per record, so a record dropped between
      # batches is a change that silently never happened.
      pairs =
        [{:positions, "movie-1", "seen"}, {:holds, "tv-99", "1"}, {:watchlist, "movie-2", "x"}] ++
          for(n <- 1..200, do: {:positions, "tv-#{n}-s1e1", String.duplicate("y", 500)})

      batches = Sync.batch(bundle(pairs), 20_000)
      got = records_in(batches)

      assert length(got) == length(pairs), "#{length(pairs)} records in, #{length(got)} out"
      assert length(Enum.uniq(got)) == length(got), "a record was sent twice"
      assert {:holds, "tv-99", rec("1")} in got, "a record changed collection on the way"
    end

    test "a record too big for a batch of its own still goes" do
      # Dropping it would be a change that never travels and never says so.
      # Alone in its batch, the server can refuse that one thing instead.
      batches = Sync.batch(bundle([{:watched, "big.log", String.duplicate("z", 300_000)}]), 50_000)

      assert length(batches) == 1
      assert [{:watched, "big.log", _}] = records_in(batches)
    end

    test "and nothing to send is no requests at all" do
      assert Sync.batch(bundle([]), 50_000) == []
    end

    test "tombstones travel like any other record" do
      # Which is what makes a run of merges equal to replacing the document: a
      # deletion is a record, not an absence.
      base = for coll <- Sync.collections(), into: %{}, do: {coll, %{}}
      tomb = %{"data" => "", "updated_at" => 1_800_000_000, "deleted" => true}
      batches = Sync.batch(put_in(base, [:positions, "movie-9"], tomb), 50_000)

      assert [{:positions, "movie-9", ^tomb}] = records_in(batches)
    end
  end

  describe "what the server's answer to a push means" do
    test "a refused size is told apart from everything else" do
      assert Sync.push_outcome(413, "Content Too Large", 9_400_000) == {:error, {:too_large, 9_400_000}}
      assert Sync.delta_outcome(413, "Content Too Large", 120_000) == {:error, {:too_large, 120_000}}
    end

    test "a delta that was refused does not fall back to the bigger request" do
      # The full document is larger than the delta by definition, so falling
      # back would be refused too — twice as slowly, to end up in the same
      # place. Only a server with no merge endpoint is a reason to fall back.
      refute Sync.delta_outcome(413, "", 120_000) == :unsupported
      assert Sync.delta_outcome(404, "", 120_000) == :unsupported
      assert Sync.delta_outcome(405, "", 120_000) == :unsupported
      assert Sync.delta_outcome(501, "", 120_000) == :unsupported
    end

    test "and the answers that were already understood still are" do
      assert Sync.push_outcome(200, "", 10) == :ok
      assert Sync.push_outcome(204, "", 10) == :ok
      assert Sync.push_outcome(412, "", 10) == {:conflict, :etag}
      assert Sync.push_outcome(409, "", 10) == {:conflict, :version}
      assert {:error, {:http, 500, _}} = Sync.push_outcome(500, "boom", 10)
    end
  end

  describe "what a failed sync says it was" do
    test "a refused body says so, with how big it was" do
      note = Sync.failure_note({:too_large, 9_400_000})

      assert note =~ "too big"
      assert note =~ "9179 KiB"
      refute note =~ "offline", "nothing is wrong with the connection"
    end

    test "another server answer is quoted as the server's" do
      note = Sync.failure_note({:http, 500, "boom"})

      assert note =~ "500"
      refute note =~ "offline"
    end

    test "and a network that could not be reached is the one that is offline" do
      assert Sync.failure_note(%Req.TransportError{reason: :timeout}) =~ "offline"
      assert Sync.failure_note(:closed) =~ "offline"
    end
  end
end
