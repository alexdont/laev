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
