defmodule Laev.ShelfSectionsTest do
  use ExUnit.Case, async: false

  alias Laev.{Scope, Shelf}

  # An anime with every episode watched sat in the active list for good.
  #
  # There are two ways an anime is finished here: ctrl-w on the whole entry,
  # which writes one mark that `Laev.Position.anime_finished/0` reads — and
  # watching it episode by episode, which writes a mark per episode and never
  # that one. The row builder said `caught_up: false` on the premise that "an
  # anime in progress has episodes waiting by definition", so the second way
  # left the anime in the active list whatever its progress said. On a real
  # account: five anime at 24/24 and 12/12, and a Watchlist claiming
  # twenty-three things to watch when there were eighteen.

  setup do
    dir = Path.join(System.tmp_dir!(), "laev-sections-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    {:ok, scope: Scope.new(dir, %{})}
  end

  defp anime(mal_id, fields) do
    Laev.Anime.put_many(%{
      mal_id =>
        Enum.into(fields, %{
          title: "Anime ##{mal_id}",
          status: "watching",
          episodes: 12,
          episodes_watched: nil,
          score: nil,
          updated: 1_700_000_000
        })
    })
  end

  defp watch(mal_id, episodes) do
    for episode <- episodes do
      Laev.Position.set_watched(%{type: "tv", tmdb_id: nil, mal_id: mal_id, episode: episode}, true)
    end
  end

  # A show as the card cache holds it, with the seasons TMDB says are out.
  defp show(tmdb_id, seasons) do
    Laev.Cards.put_many(%{
      {"tv", tmdb_id} => %{
        "id" => tmdb_id,
        "name" => "Show ##{tmdb_id}",
        "seasons" =>
          for {number, episodes, air_date} <- seasons do
            %{"season_number" => number, "episode_count" => episodes, "air_date" => air_date}
          end
      }
    })
  end

  defp watch_show(tmdb_id, season, episodes) do
    for episode <- episodes do
      Laev.Position.set_watched(%{type: "tv", tmdb_id: tmdb_id, season: season, episode: episode}, true)
    end
  end

  defp section_of(mal_id) do
    case Enum.find(Shelf.rows(), &(is_map(&1) and &1[:mal_id] == mal_id)) do
      nil -> :absent
      row -> Shelf.section_of(row)
    end
  end

  describe "an anime with every episode watched" do
    test "is caught up, not something still to watch", %{scope: scope} do
      Scope.run(scope, fn ->
        anime(101, title: "Dead Account", episodes: 12)
        watch(101, 1..12)

        assert section_of(101) == :caught_up
      end)
    end

    test "while one episode short is still to watch", %{scope: scope} do
      Scope.run(scope, fn ->
        anime(102, title: "Tempal", episodes: 12)
        watch(102, 1..11)

        assert section_of(102) == :behind
      end)
    end

    test "and more marks than episodes is still caught up", %{scope: scope} do
      # A cour re-counted, a special marked, an import that ran twice: more
      # marks than MyAnimeList's total is not a reason to say there is
      # something left.
      Scope.run(scope, fn ->
        anime(103, title: "Recounted", episodes: 12)
        watch(103, 1..14)

        assert section_of(103) == :caught_up
      end)
    end

    test "but on hold stays on hold, finished or not", %{scope: scope} do
      Scope.run(scope, fn ->
        anime(104, title: "Put down", episodes: 12, status: "on_hold")
        watch(104, 1..12)

        assert section_of(104) == :on_hold
      end)
    end
  end

  describe "the number on the home screen and the page it opens" do
    # The home row said "34 you're watching" and the page it opened had 18 rows
    # to watch. They were the same question asked twice and answered twice: the
    # page from each row as it built it, the menu from a rule of its own that
    # knew nothing about an anime with every episode watched and read seasons
    # from a cache rather than from the show.
    #
    # So the test is not of either number but of the two together, which is the
    # only thing that was ever wrong.
    test "agree, on an account with one of everything in it", %{scope: scope} do
      Scope.run(scope, fn ->
        anime(201, title: "Every episode watched", episodes: 12)
        watch(201, 1..12)

        anime(202, title: "Halfway", episodes: 12)
        watch(202, 1..6)

        anime(203, title: "Put down", episodes: 12, status: "on_hold")
        watch(203, 1..3)

        anime(204, title: "No count anywhere", episodes: nil)
        watch(204, 1..4)

        rows = Shelf.rows() |> Enum.filter(&is_map/1)
        page = Enum.frequencies_by(rows, &Shelf.section_of/1)
        tally = Shelf.tally()

        assert tally.behind == Map.get(page, :behind, 0)
        assert tally.caught_up == Map.get(page, :caught_up, 0)
        assert tally.held == Map.get(page, :on_hold, 0)
      end)
    end

    test "and the number is of the rows to watch, not of the page", %{scope: scope} do
      # The row reads "N you're watching", so N is what sits above the divider.
      # An account of four with two of them caught up or down says two.
      Scope.run(scope, fn ->
        anime(211, title: "Watched through", episodes: 12)
        watch(211, 1..12)

        anime(212, title: "On hold", episodes: 12, status: "on_hold")
        watch(212, 1..2)

        anime(213, title: "Halfway", episodes: 12)
        watch(213, 1..6)

        anime(214, title: "Barely begun", episodes: 24)
        watch(214, 1..2)

        tally = Shelf.tally()

        assert tally.behind == 2, "the two with something left tonight"
        assert tally.caught_up == 1
        assert tally.held == 1
      end)
    end
  end

  describe "a show whose every aired season is behind you" do
    # The other half of the same disagreement. The page read the seasons off
    # the show; the menu counted marks against `Laev.Seasons`' cache, which is
    # written when a page renders — so on a machine where the Watchlist had
    # never been opened, every show on it counted as something to watch.
    test "counts as caught up on both screens", %{scope: scope} do
      Scope.run(scope, fn ->
        show(301, [{1, 8, "2023-01-01"}, {2, 10, "2024-01-01"}])
        watch_show(301, 1, 1..8)
        watch_show(301, 2, 1..10)

        assert Shelf.tally().caught_up == 1
        assert Shelf.tally().behind == 0
      end)
    end

    test "while a season left unwatched is still to watch", %{scope: scope} do
      Scope.run(scope, fn ->
        show(302, [{1, 8, "2023-01-01"}, {2, 10, "2024-01-01"}])
        watch_show(302, 1, 1..8)

        assert Shelf.tally().behind == 1
        assert Shelf.tally().caught_up == 0
      end)
    end

    test "and a season announced but not out yet does not make it behind", %{scope: scope} do
      # Dune: Prophecy has a season 2 with no air date at all, and counting it
      # turns "caught up on all 3" into "3/4", which reads as a season behind.
      Scope.run(scope, fn ->
        show(303, [{1, 8, "2023-01-01"}, {2, 10, nil}])
        watch_show(303, 1, 1..8)

        assert Shelf.tally().caught_up == 1
      end)
    end

    test "and one you put down is on hold even when it is caught up", %{scope: scope} do
      # Both at once, and the order matters: `section_of/1` asks about the hold
      # first, so a show you put down sits under "on hold" on the page — and the
      # number has to agree, or putting something down would move it between
      # the two counts.
      Scope.run(scope, fn ->
        show(305, [{1, 8, "2023-01-01"}])
        watch_show(305, 1, 1..8)
        Laev.Holds.hold("tv", 305)

        tally = Shelf.tally()

        assert tally.held == 1
        assert tally.caught_up == 0

        rows = Shelf.rows() |> Enum.filter(&is_map/1)
        assert Enum.frequencies_by(rows, &Shelf.section_of/1) == %{on_hold: 1}
      end)
    end

    test "a show laev has no card for counts as one to watch", %{scope: scope} do
      # Not a guess either way: it is something you are in the middle of until
      # laev knows otherwise, and the page says the same.
      Scope.run(scope, fn ->
        watch_show(304, 1, 1..3)

        assert Shelf.tally().behind == 1

        rows = Shelf.rows() |> Enum.filter(&is_map/1)
        assert Enum.frequencies_by(rows, &Shelf.section_of/1) == %{behind: 1}
      end)
    end
  end

  describe "an anime whose episode count nobody knows" do
    test "stays in the active list rather than being guessed at", %{scope: scope} do
      # Without a total there is no telling whether anything is left, and
      # guessing would hide something halfway through.
      Scope.run(scope, fn ->
        anime(105, title: "No count", episodes: nil)
        watch(105, 1..8)

        assert section_of(105) == :behind
      end)
    end

    test "and a count of zero is no count at all", %{scope: scope} do
      Scope.run(scope, fn ->
        anime(106, title: "Zero", episodes: 0)
        watch(106, 1..3)

        assert section_of(106) == :behind
      end)
    end
  end
end
