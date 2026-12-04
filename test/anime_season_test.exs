defmodule Laev.AnimeSeasonTest do
  use ExUnit.Case, async: true

  alias Laev.{Episodes, FilePick, Sources}

  # Cyberpunk: Edgerunners 2 — TMDB season 2, MyAnimeList 61990, both numbering
  # 1..10. The release names below are the real nyaa answers for the queries
  # laev sends (c=1_2, 2026-12-04), which is what makes them worth asserting on:
  # season 2 exists only as whole-season packs, and the only per-episode result
  # for "Cyberpunk S01E03" is season 1's.
  @releases [
    "Cyberpunk Edgerunners - S01E03 (WEB 1080p) [ENG]",
    "Cyberpunk Edgerunners - Season 1 (1080p) [HEVC x265 10bit] [ENG] (Batch)",
    "Cyberpunk Edgerunners - Season 1 (WEB 1080p) [ENG] (Batch)",
    "[Judas] Cyberpunk Edgerunners (Season 2) [1080p][HEVC x265 10bit][Multi-Audio][Multi-Subs] (Batch)",
    "[WOR] Cyberpunk Edgerunners S02 [WebEncode HEVC 1080p HDR10+ DV EAC3] (Multi Audio Multi-Subs)",
    "[whomst] Cyberpunk Edgerunners - S02 v2 [WEB 1080p x264 EAC3] [Dual Audio]",
    "[Raze-Salieri] Cyberpunk - Edgerunners S1 (Dual-Audio) x265 HDR 10bit 1080p",
    "[Cunnysseur] Cyberpunk Edgerunners [Dual-Audio]",
    "Cyberpunk.Edgerunners.S01-02.1080p.WEB-DL.LostFilm"
  ]

  defp sources(names), do: Enum.map(names, &%{name: &1, hash: &1})

  # The shape roki passes: TMDB's season and TMDB's number for the episode.
  defp roki_ctx(episode, tmdb_episode, season),
    do: %{episode: episode, tmdb_episode: tmdb_episode, season: season, anime: true}

  # The shape laev's own anime path builds: no TMDB number at all, and the
  # season only if the picked entry's title said one.
  defp laev_ctx(episode, search_title),
    do: %{episode: episode, season: Sources.season_hint(search_title), anime: true}

  describe "the season a file names is read with the number it used" do
    test "the bug: season 2 episode 3 took season 1's file" do
      ctx = roki_ctx(3, 3, 2)

      refute Episodes.wrong_numbering?("Cyberpunk Edgerunners - S02E03 (WEB 1080p).mkv", ctx)
      assert Episodes.wrong_numbering?("Cyberpunk Edgerunners - S01E03 (WEB 1080p).mkv", ctx)
    end

    test "laev's own anime path accepts a first season's own naming" do
      # No TMDB number is ever set there, which used to mean "any season but
      # the first" — so the normal streaming-rip name of season 1 was refused.
      ctx = laev_ctx(3, "Cyberpunk: Edgerunners")

      refute Episodes.wrong_numbering?("Cyberpunk Edgerunners - S01E03 (WEB 1080p).mkv", ctx)
      refute Episodes.wrong_numbering?("[SubsPlease] Cyberpunk Edgerunners - 03 (1080p).mkv", ctx)
    end

    test "laev's own anime path holds a sequel entry to the season its title names" do
      ctx = laev_ctx(3, "Cyberpunk: Edgerunners 2")

      assert ctx.season == 2
      refute Episodes.wrong_numbering?("Cyberpunk Edgerunners - S02E03 (WEB 1080p).mkv", ctx)
      assert Episodes.wrong_numbering?("Cyberpunk Edgerunners - S01E03 (WEB 1080p).mkv", ctx)
    end

    test "a file naming another episode is still wrong whatever the season" do
      ctx = roki_ctx(3, 3, 2)

      assert Episodes.wrong_numbering?("Cyberpunk Edgerunners - S02E05 (WEB 1080p).mkv", ctx)
    end

    test "live action is unchanged: the season is the season" do
      file = "Show.S02E01.1080p.WEB-DL.mkv"

      assert Episodes.wrong_numbering?(file, %{episode: 2, season: 1, anime: false})
      refute Episodes.wrong_numbering?(file, %{episode: 1, season: 2, anime: false})
    end
  end

  # You and I Are Polar Opposites: MAL has two cours of 12 and 13, TMDB one
  # 25-episode season. Episode 3 of the second cour is TMDB episode 15, and a
  # release names it either way.
  describe "cours TMDB merged into one season" do
    test "TMDB's own numbering is accepted with TMDB's season" do
      ctx = roki_ctx(3, 15, 1)

      refute Episodes.wrong_numbering?("Seihantai na Kimi to Boku - S01E15.mkv", ctx)
    end

    test "the cour's own numbering is accepted under any season but the merged one" do
      ctx = roki_ctx(3, 15, 1)

      refute Episodes.wrong_numbering?("Seihantai na Kimi to Boku - S02E03.mkv", ctx)
      # "S01E03" is the merged season's episode 3, which is the first cour's.
      assert Episodes.wrong_numbering?("Seihantai na Kimi to Boku - S01E03.mkv", ctx)
    end
  end

  describe "which file a pack gives up" do
    test "a two-season pack gives up this season's episode, not the first one's" do
      files = [
        %{"path" => "Cyberpunk.Edgerunners.S01-02/S01E03.1080p.mkv", "bytes" => 1_500_000_000},
        %{"path" => "Cyberpunk.Edgerunners.S01-02/S02E03.1080p.mkv", "bytes" => 1_400_000_000}
      ]

      pack = "Cyberpunk.Edgerunners.S01-02.1080p.WEB-DL.LostFilm"
      ctx = roki_ctx(3, 3, 2)

      assert Episodes.names_episode?("Cyberpunk.Edgerunners.S01-02/S02E03.1080p.mkv", pack, ctx)
      refute Episodes.names_episode?("Cyberpunk.Edgerunners.S01-02/S01E03.1080p.mkv", pack, ctx)

      assert {:ok, %{"path" => path}} = FilePick.choose(files, 3, ctx.season)
      assert path =~ "S02E03"
    end

    test "a merged-cour pack asked with the cour's own number imposes no season" do
      # Asked for 3 while TMDB counts it 15: the release numbers its own cour,
      # so its season is its own business and only the number is held to.
      ctx = roki_ctx(3, 15, 1)
      pack = "[Group] Seihantai na Kimi to Boku 2nd Season (01-13) [1080p]"

      assert Episodes.names_episode?("[Group] Seihantai - 03 (1080p).mkv", pack, ctx)
    end

    test "a pack numbered across the whole season is still asked with TMDB's number" do
      ctx = roki_ctx(3, 15, 1)
      pack = "[Group] Seihantai na Kimi to Boku (13-25) [1080p]"

      assert Episodes.numbered_as(pack, ctx) == 15
      assert Episodes.names_episode?("[Group] Seihantai - 15v2 (1080p).mkv", pack, ctx)
      refute Episodes.names_episode?("[Group] Seihantai - 03 (1080p).mkv", pack, ctx)
    end
  end

  describe "the season an entry's title claims" do
    test "a trailing number or numeral is a season" do
      assert Sources.season_hint("Cyberpunk: Edgerunners 2") == 2
      assert Sources.season_hint("Overlord IV") == 4
      assert Sources.season_hint("Mushoku Tensei II") == 2
    end

    test "the spelled-out forms still read" do
      assert Sources.season_hint("Attack on Titan Season 3") == 3
      assert Sources.season_hint("Seihantai na Kimi to Boku 2nd Season") == 2
      assert Sources.season_hint("Attack on Titan 3rd Season") == 3
    end

    test "a base entry claims nothing" do
      assert Sources.season_hint("Cyberpunk: Edgerunners") == nil
      assert Sources.season_hint("Attack on Titan: Final Season") == nil
      assert Sources.season_hint(nil) == nil
    end

    test "a title that is merely named with a number is not a season" do
      # Taking 88 for a season would hold every release to season 88 and find
      # nothing at all.
      assert Sources.season_hint("Area 88") == nil
      assert Sources.season_hint("Steins;Gate 0") == nil
      assert Sources.season_hint("Code Geass R2") == nil
      assert Sources.season_hint("Mobile Suit Gundam 0079") == nil
    end
  end

  describe "which releases a season keeps" do
    test "the reported set: season 2 keeps the season 2 packs and drops season 1" do
      kept = Sources.for_season(sources(@releases), 2) |> Enum.map(& &1.name)

      assert "[Judas] Cyberpunk Edgerunners (Season 2) [1080p][HEVC x265 10bit][Multi-Audio][Multi-Subs] (Batch)" in kept
      assert "[WOR] Cyberpunk Edgerunners S02 [WebEncode HEVC 1080p HDR10+ DV EAC3] (Multi Audio Multi-Subs)" in kept
      assert "[whomst] Cyberpunk Edgerunners - S02 v2 [WEB 1080p x264 EAC3] [Dual Audio]" in kept

      refute "Cyberpunk Edgerunners - S01E03 (WEB 1080p) [ENG]" in kept
      refute "Cyberpunk Edgerunners - Season 1 (WEB 1080p) [ENG] (Batch)" in kept
      refute "[Raze-Salieri] Cyberpunk - Edgerunners S1 (Dual-Audio) x265 HDR 10bit 1080p" in kept
    end

    test "a season named in words is read, which is how season 1 batches got through" do
      refute Sources.season_ok?("Cyberpunk Edgerunners - Season 1 (WEB 1080p) [ENG] (Batch)", 2)
      assert Sources.season_ok?("Cyberpunk Edgerunners - Season 1 (WEB 1080p) [ENG] (Batch)", 1)
    end

    test "a pack holding both seasons is kept for either" do
      pack = "Cyberpunk.Edgerunners.S01-02.1080p.WEB-DL.LostFilm"

      assert Sources.season_ok?(pack, 1)
      assert Sources.season_ok?(pack, 2)
      refute Sources.season_ok?(pack, 3)
    end

    test "a single episode naming no season is kept — that naming says nothing" do
      assert Sources.season_ok?("[SubsPlease] Cyberpunk Edgerunners - 03 (1080p) [ABCD1234].mkv", 2)
      assert Sources.season_ok?("[SubsPlease] Cyberpunk Edgerunners - 03 (1080p) [ABCD1234].mkv", 1)
    end

    test "a batch naming no season is no evidence of holding a later one" do
      batch = "[Cunnysseur] Cyberpunk Edgerunners [Dual-Audio]"

      assert Sources.season_ok?(batch, 1)
      refute Sources.season_ok?(batch, 2)
    end

    # Of the Overlord IV packs on nyaa (2026-12-04) exactly one is named "S04";
    # reading only the S-forms would have dropped the other six.
    test "a roman numeral carried over from the title names a season" do
      assert Sources.season_ok?("[ASW] Overlord IV [1080p HEVC x265 10Bit][AAC] (Batch)", 4)
      assert Sources.season_ok?("[SubsPlease] Overlord IV (01-13) (1080p) [Batch]", 4)
      assert Sources.season_ok?("Overlord.S04.1080p.BluRay.Dual-Audio.x265 (Overlord IV - 4th Season)", 4)
      refute Sources.season_ok?("[ASW] Overlord IV [1080p HEVC x265 10Bit][AAC] (Batch)", 2)

      kept =
        [
          "[ASW] Overlord IV [1080p HEVC x265 10Bit][AAC] (Batch)",
          "[Cleo] Overlord IV [Dual Audio 10bit 1080p][HEVC-x265]",
          "[SubsPlease] Overlord IV (01-13) (1080p) [Batch]",
          "[SubsPlease] Overlord (01-13) (1080p) [Batch]"
        ]
        |> sources()
        |> Sources.for_season(4)
        |> Enum.map(& &1.name)

      assert length(kept) == 3
      refute "[SubsPlease] Overlord (01-13) (1080p) [Batch]" in kept
    end

    test "a version marker is not a numeral" do
      # "S02 v2" is season 2, second cut — the version marker must not turn
      # into a season of its own, and a numeral is only read as one when it
      # stands alone.
      assert Sources.season_ok?("[whomst] Cyberpunk Edgerunners - S02 v2 [WEB 1080p]", 2)
      refute Sources.season_ok?("[whomst] Cyberpunk Edgerunners - S02 v2 [WEB 1080p]", 5)
      assert Sources.season_ok?("[Group] Show V - 03 [1080p]", 5)
      refute Sources.season_ok?("[Group] Show v2 [Batch]", 5)
    end

    test "a wrong season guess drops itself rather than the only sources there are" do
      only_season_one = sources(["Cyberpunk Edgerunners - S01E03 (WEB 1080p) [ENG]"])

      assert Sources.for_season(only_season_one, 7) == only_season_one
      assert Sources.for_season([], 2) == []
    end
  end
end
