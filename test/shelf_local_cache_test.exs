defmodule Laev.ShelfLocalCacheTest do
  use ExUnit.Case, async: false

  alias Laev.{AnimeMap, Scope, Shelf}

  # The Watchlist was a different length on every machine for the same account.
  #
  # `anime-map.json` is the community cross-id list that says which TMDB title a
  # MyAnimeList entry is. It is local, it is not in the eleven collections sync
  # carries, and until now the stats page was the only thing in laev that ever
  # fetched it — so a Mac where stats had never been opened had no map, and
  # every anime was dropped from its Watchlist without a word, while the laptop
  # beside it drew them. Measured on a real account: 84 rows with the map, 48
  # and no anime without it.
  #
  # The rows no longer depend on it. What the map still buys is the poster, the
  # year and the TMDB title behind the row.

  setup do
    dir = Path.join(System.tmp_dir!(), "laev-shelf-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)

    # An anime being watched, with no cross-id map anywhere near it.
    scope = Scope.new(dir, %{})

    Scope.run(scope, fn ->
      Laev.Anime.put_many(%{
        53913 => %{
          title: "Tensei Shitara Ken Deshita 2nd Season",
          status: "watching",
          episodes: 12,
          episodes_watched: 3,
          score: nil,
          updated: 1_700_000_000
        }
      })

      Laev.Position.set_watched(%{type: "tv", tmdb_id: nil, mal_id: 53913, episode: 3}, true)
    end)

    {:ok, scope: scope, dir: dir}
  end

  describe "an anime the cross-id map cannot place" do
    test "is still a row, with what the list itself knows", %{scope: scope} do
      Scope.run(scope, fn ->
        refute AnimeMap.ready?(), "this scope has no map, which is the point"

        rows = Shelf.rows()
        anime = Enum.filter(rows, &(is_map(&1) and &1[:mal_id] == 53913))

        assert [row] = anime, "the anime is on the Watchlist with no map present"
        assert row.title == "Tensei Shitara Ken Deshita 2nd Season", "the title is the list's own"
        # The note counts laev's own marks — one episode ticked here — rather
        # than what MyAnimeList says it has watched, which is this list's
        # business and not the map's.
        assert row.note =~ "1/12 episodes", "and so is the progress"
        assert row.poster == nil, "the poster is what the map would have bought"
        assert Shelf.section_of(row) == :behind, "three of twelve is not caught up"
      end)
    end

    test "and the list is asked for, once, for next time" do
      # The claim is the whole of it: taken, the page fetches in the
      # background; already taken, it does not. Asserted here rather than by
      # watching for a download, because 7.5MB off GitHub is not something a
      # test should want.
      prior = Application.get_env(:laev, :refresh_anime_map)
      on_exit(fn -> Application.put_env(:laev, :refresh_anime_map, prior) end)
      Application.put_env(:laev, :refresh_anime_map, true)
      :persistent_term.erase({Shelf, :anime_map_refreshed_at})

      assert Shelf.claim_map_refresh?(), "a machine that has not asked should ask"
      refute Shelf.claim_map_refresh?(), "and eight pages at once should not ask eight times"
    end

    test "and a host that would rather fetch it itself is not overruled" do
      prior = Application.get_env(:laev, :refresh_anime_map)
      on_exit(fn -> Application.put_env(:laev, :refresh_anime_map, prior) end)
      Application.put_env(:laev, :refresh_anime_map, false)
      :persistent_term.erase({Shelf, :anime_map_refreshed_at})

      refute Shelf.claim_map_refresh?()
    end
  end

  # Not tested here: an anime with marks that the list has never heard of *and*
  # that MyAnimeList will not answer for. It gets a row too — "MyAnimeList
  # #<id>", from `unplaceable_anime_row/3` — but reaching that path needs a
  # real failed request to MyAnimeList, which costs four seconds of network in
  # a suite that runs in fourteen. Left uncovered on purpose rather than
  # quietly.

  describe "a row that could not be built" do
    test "is counted and said out loud, not left out quietly", %{scope: scope} do
      Scope.run(scope, fn ->
        test = self()
        report = fn line -> send(test, {:said, line}) end

        build = fn
          2 -> raise "this row cannot be drawn"
          n -> %{id: n}
        end

        rows = Shelf.gather([1, 2, 3], build, report)

        assert Enum.map(rows, & &1.id) == [1, 3], "the rows that could be built, in order"

        assert_received {:said, line}
        assert line =~ "1 title could not be read"
        assert line =~ "short by that many"
      end)
    end

    test "a build with nothing to draw is not a failure", %{scope: scope} do
      Scope.run(scope, fn ->
        test = self()

        # `unfinished_title/5` returns nil when it marks a concluded show off.
        # That is a row removing itself, which is not the same as a row that
        # could not be read, and must not be reported as one.
        rows = Shelf.gather([1, 2], fn 1 -> nil; n -> %{id: n} end, fn l -> send(test, {:said, l}) end)

        assert Enum.map(rows, & &1.id) == [2]
        refute_received {:said, _line}
      end)
    end

    test "several failures are counted together", %{scope: scope} do
      Scope.run(scope, fn ->
        test = self()
        build = fn n -> if n < 3, do: raise("no"), else: %{id: n} end

        rows = Shelf.gather([1, 2, 3], build, fn l -> send(test, {:said, l}) end)

        assert Enum.map(rows, & &1.id) == [3]
        assert_received {:said, line}
        assert line =~ "2 titles could not be read"
      end)
    end
  end
end
