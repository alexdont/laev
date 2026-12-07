defmodule Laev.EpisodePickTest do
  use ExUnit.Case, async: true

  alias Laev.{Episodes, FilePick}

  # You and I Are Polar Opposites: two MyAnimeList cours of 12 and 13, one
  # 25-episode TMDB season. The second cour is released as a pack named
  # "(13-25)" whose files are numbered 13..25.
  defp pack_files do
    for n <- 13..25 do
      %{"path" => "[Group] Seihantai na Kimi to Boku - #{n}v2 (1080p).mkv", "bytes" => 1_400_000_000 + n}
    end
  end

  defp pack_name, do: "[Group] Seihantai na Kimi to Boku (13-25) [1080p]"

  describe "a pack numbered across the whole season" do
    test "asked for TMDB episode 15, it picks the file named 15" do
      ctx = %{episode: 3, tmdb_episode: 15, season: 1, anime: true}

      assert Episodes.numbered_as(pack_name(), ctx) == 15

      {:ok, file} = FilePick.choose(pack_files(), 15, nil)
      assert file["path"] =~ "- 15v2"
    end

    # The bug as reported: asked for local episode 2, it returned "- 13v2" and
    # called it playable, because the largest file wins when nothing matches.
    test "asked for an episode no file holds, it says so rather than guessing" do
      assert FilePick.choose(pack_files(), 2, nil) == {:error, :no_file_for_episode}
    end

    test "a caller that really wants something can still ask for the largest" do
      assert {:ok, file} = FilePick.choose(pack_files(), 2, nil, fallback: :largest)
      assert file["path"] =~ "- 25v2"
    end

    test "a film still gets the largest file, which is the whole point there" do
      files = [
        %{"path" => "Film/sample.mkv", "bytes" => 30_000_000},
        %{"path" => "Film/Film.2024.2160p.mkv", "bytes" => 40_000_000_000}
      ]

      assert {:ok, %{"path" => "Film/Film.2024.2160p.mkv"}} = FilePick.choose(files, nil, nil)
    end
  end

  describe "a version marker is not an episode number" do
    test "13v2 is episode 13, not episode 2" do
      file = "[Group] Seihantai na Kimi to Boku - 13v2 (1080p).mkv"

      assert FilePick.names_episode?(file, nil, 13)
      refute FilePick.names_episode?(file, nil, 2)
    end

    test "a bare fansub file of another episode is rejected, its own accepted" do
      file = "Show - 13v2 (1080p).mkv"

      assert Episodes.wrong_numbering?(file, %{episode: 2, tmdb_episode: 2, season: 1, anime: true})
      refute Episodes.wrong_numbering?(file, %{episode: 13, tmdb_episode: 13, season: 1, anime: true})
    end
  end

  describe "a single release that names a different episode" do
    test "S02E01 asked for S1E2 is rejected, asked for S2E1 accepted" do
      file = "Show.S02E01.1080p.WEB-DL.mkv"

      assert Episodes.wrong_numbering?(file, %{episode: 2, season: 1, anime: false})
      refute Episodes.wrong_numbering?(file, %{episode: 1, season: 2, anime: false})
    end

    test "confirm turns a wrong file into an error and leaves a right one alone" do
      source = %{name: "Show.S02E01.1080p.WEB-DL"}
      wrong = {:ok, %{filename: "Show.S02E01.1080p.WEB-DL.mkv"}}

      assert Episodes.confirm(wrong, source, %{episode: 2, season: 1, anime: false}) ==
               {:error, :another_episode}

      assert Episodes.confirm(wrong, source, %{episode: 1, season: 2, anime: false}) == wrong
    end

    test "a pack whose picked file holds no such episode is rejected" do
      result = {:ok, %{filename: "[Group] Show - 13v2 (1080p).mkv"}}
      source = %{name: pack_name()}
      ctx = %{episode: 2, tmdb_episode: 2, season: 1, anime: true}

      assert Episodes.confirm(result, source, ctx) == {:error, :another_episode}
    end
  end

  # `reuse_pack/2` in the CLI asks these two about the release that played last
  # before it spends a provider round-trip on it: a pack may hold the episode
  # wanted, and a single release holds the one it names — which is worth
  # reusing when that is this one. Replaying an episode used to search and
  # probe from scratch, because only packs were considered.
  describe "is the release that played last worth asking again" do
    @single "[Yameii] Overgeared - S01E06 [English Dub] [CR WEB-DL 1080p H264 AAC]"
    @pack "[SubsPlease] Overlord IV (01-13) (1080p) [Batch]"

    test "a single release of this very episode is" do
      refute Laev.Sources.pack?(@single), "not a pack, which is why it was passed over"
      assert Episodes.reusable?(@single, %{episode: 6, season: 1})
    end

    test "and not for any other episode" do
      refute Episodes.reusable?(@single, %{episode: 7, season: 1})
      refute Episodes.reusable?(@single, %{episode: 5, season: 1})
    end

    test "a pack is, whichever episode is wanted — it may hold it" do
      assert Episodes.reusable?(@pack, %{episode: 1, season: nil})
      assert Episodes.reusable?(@pack, %{episode: 12, season: nil})
    end

    test "a release of another season's episode 3 is not this season's" do
      name = "Cyberpunk Edgerunners - S02E03 (WEB 1080p) [ENG]"

      assert Episodes.reusable?(name, %{episode: 3, season: 2})
      refute Episodes.reusable?(name, %{episode: 3, season: 1})
    end

    test "nothing to reuse is not a crash" do
      refute Episodes.reusable?(nil, %{episode: 1, season: 1})
    end
  end

  describe "grouping releases by the number they use" do
    test "each release is asked for its own numbering" do
      ctx = %{episode: 3, tmdb_episode: 15, season: 1, anime: true}

      sources = [
        {%{name: pack_name()}, 0},
        {%{name: "[Group] Seihantai na Kimi to Boku 2nd Season - 03 (1080p)"}, 1}
      ]

      groups = Episodes.group_by_numbering(sources, ctx) |> Map.new()

      assert Map.keys(groups) |> Enum.sort() == [3, 15]
      assert [{%{name: name}, 0}] = groups[15]
      assert name =~ "(13-25)"
    end

    test "a range starting at one is just a season pack, numbered as asked" do
      ctx = %{episode: 3, tmdb_episode: 3, season: 1, anime: true}
      assert Episodes.numbered_as("[Group] Show (1-12) [1080p]", ctx) == 3
    end
  end
end
