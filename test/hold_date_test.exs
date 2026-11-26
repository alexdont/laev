defmodule Laev.HoldDateTest do
  use ExUnit.Case, async: false

  alias Laev.Anime

  # Putting an anime on hold made it look like the most recent thing watched.
  # Laev dates "last watched" from the MAL entry's `updated`, and both halves
  # moved it: `Anime.set_status/2` stamped `now`, and MyAnimeList bumps
  # `updated_at` on *any* change to an entry, which the next import brought
  # back. Roki kept the old stamp locally and the import undid it.
  #
  # The owner's words, through roki: "when I move something to on hold it
  # shouldn't appear in my watch history as recently watched if I didn't watch
  # anything and just marked it as on hold".

  @watched_at 1_700_000_000
  @later 1_900_000_000

  setup do
    dir = Path.join(System.tmp_dir!(), "laev-hold-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    previous = Application.get_env(:laev, :data_dir)
    Application.put_env(:laev, :data_dir, dir)

    on_exit(fn ->
      File.rm_rf(dir)

      if previous,
        do: Application.put_env(:laev, :data_dir, previous),
        else: Application.delete_env(:laev, :data_dir)
    end)

    Anime.put_many(%{
      52_991 => %{
        title: "Sousou no Frieren",
        episodes: 28,
        seconds: 1_470,
        status: "watching",
        score: 9,
        episodes_watched: 8,
        updated: @watched_at
      }
    })

    :ok
  end

  describe "putting something on hold" do
    test "changes the status and leaves the date alone" do
      Anime.set_status(52_991, "on_hold")

      assert %{status: "on_hold", updated: @watched_at} = Anime.get(52_991)
    end

    test "and so does any other status" do
      for status <- ["watching", "completed", "dropped", "plan_to_watch"] do
        Anime.set_status(52_991, status)
        assert Anime.get(52_991).updated == @watched_at, "#{status} moved the date"
      end
    end

    test "an anime laev knows nothing about is not invented" do
      assert Anime.set_status(999_999, "on_hold") == :ok
      assert Anime.get(999_999) == nil
    end
  end

  # The other half: MAL moves updated_at for a status, a score, a note. Only a
  # higher episode count means somebody watched something.
  describe "what an import takes from MyAnimeList" do
    @known %{updated: @watched_at, episodes_watched: 8}

    test "a new timestamp with the same count is not a watch" do
      assert Anime.touched_at(%{updated: @later, episodes_watched: 8}, @known) == @watched_at
    end

    test "a new timestamp with a higher count is" do
      assert Anime.touched_at(%{updated: @later, episodes_watched: 9}, @known) == @later
    end

    # Somebody watching on MAL's own site is the case this must not break:
    # laev has no play evidence of its own there, so MAL's date is the answer.
    test "a first import takes what MAL says" do
      assert Anime.touched_at(%{updated: @later, episodes_watched: 8}, nil) == @later
    end

    test "and a list that did not say leaves it to MAL" do
      assert Anime.touched_at(%{updated: @later, episodes_watched: nil}, @known) == @later
    end

    test "a count that went down keeps laev's date" do
      assert Anime.touched_at(%{updated: @later, episodes_watched: 3}, @known) == @watched_at
    end

    test "and nothing from either side is nil, not a crash" do
      assert Anime.touched_at(%{updated: nil, episodes_watched: 8}, @known) == @watched_at
      assert Anime.touched_at(%{updated: nil, episodes_watched: 9}, %{updated: nil, episodes_watched: 8}) == nil
    end
  end
end
