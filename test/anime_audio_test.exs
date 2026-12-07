defmodule Laev.AnimeAudioTest do
  # Not async: ranking reads the language preference from the app env.
  use ExUnit.Case

  alias Laev.Sources

  # The real nyaa answers for laev's own "Overgeared S01E06" query (c=1_2,
  # 2026-12-04) — the set the reported play chose from. Eight of the nine say
  # their audio in the name; the one that started was the one that said nothing.
  @dub_1080 "[Yameii] Overgeared - S01E06 [English Dub] [CR WEB-DL 1080p H264 AAC] [D7A6F008]"
  @dub_720 "[Yameii] Overgeared - S01E06 [English Dub] [CR WEB-DL 720p H264 AAC] [1AF6FF3A]"
  @dual "[AnoZu] Overgeared S01E06 1080p CR WEB-DL Dual-Audio DDP 2.0 H.264"
  @dual_bare "[ToonsHub] Overgeared S01E06 1080p CR WEB-DL DUAL AAC2.0 H.264 (Dual-Audio, Multi-Subs)"
  @multi "Overgeared S01E06 1080p CR WEB-DL MULTi AAC2.0 H.264-VARYG (Multi-Audio, Multi-Subs)"
  @named_langs "Overgeared.S01E06.First.Boss.Raid.1080p.CR.WEB-DL.ENG.ITA.JAP.H264-TBK"
  @untagged "Overgeared S01E06 1080p WEB H264-SUGOI"

  # Built the way laev builds a real one — resolution, codec and the `lang` tag
  # all read off the name by `build_source/1` — so a test cannot accidentally
  # assert against a shape the parsers never produce. `account_source/1` marks
  # every one of them cached, which is a constant and does not reorder a set.
  defp source(name, attrs \\ %{}) do
    %{name: name, hash: name, size: 1}
    |> Sources.account_source()
    |> Map.put(:anime, true)
    |> Map.merge(attrs)
  end

  defp order(sources, opts \\ []) do
    sources |> Sources.rank(opts) |> Enum.map(& &1.name)
  end

  setup do
    lang = Application.get_env(:laev, :lang)
    subs = Application.get_env(:laev, :subs_lang)

    on_exit(fn ->
      Application.put_env(:laev, :lang, lang)
      Application.put_env(:laev, :subs_lang, subs)
    end)

    Application.put_env(:laev, :subs_lang, nil)
    :ok
  end

  describe "a dub wanted" do
    setup do
      Application.put_env(:laev, :lang, "en")
      :ok
    end

    test "the reported play: the untagged release no longer wins" do
      ranked =
        [@untagged, @multi, @dual, @dub_1080, @dual_bare, @named_langs]
        |> Enum.map(&source/1)
        |> order()

      assert hd(ranked) == @dub_1080
      assert List.last(ranked) == @untagged
    end

    test "a dub outranks a dual-audio release of the same resolution" do
      assert order(Enum.map([@dual, @dub_1080], &source/1)) == [@dub_1080, @dual]
    end

    test "a dub at a lower resolution still outranks one without it" do
      # The point of a language boost being tier-sized: somebody who asked for
      # the dub wants the dub, not the sharpest file that does not have it.
      assert order(Enum.map([@dual, @dub_720], &source/1)) == [@dub_720, @dual]
    end

    test "every form of dual audio is read, separator or none" do
      for name <- [@dual, @dual_bare, @multi, @named_langs, "[Group] Show - 06 [DualAudio]"] do
        assert order(Enum.map([@untagged, name], &source/1)) == [name, @untagged],
               "#{name} did not outrank the untagged release"
      end
    end

    test "untagged is the original, not English" do
      # The bug: `lang in [nil, "multi", "en"] -> 0` made this release English,
      # so an "[English Dub]" release had nothing to beat.
      assert order(Enum.map([@untagged, @dub_1080], &source/1)) == [@dub_1080, @untagged]
      assert order(Enum.map([@dub_1080, @untagged], &source/1)) == [@dub_1080, @untagged]
    end

    test "many subtitles is not many audio tracks" do
      subs_only = "[SubsPlease] Overgeared - 06 (1080p) [Multi-Subs] [ABCD1234]"

      assert order(Enum.map([subs_only, @dub_1080], &source/1)) == [@dub_1080, subs_only]
      # And it is no better than any other Japanese-audio release.
      assert order(Enum.map([subs_only, @untagged], &source/1)) == [subs_only, @untagged]
      assert order(Enum.map([@untagged, subs_only], &source/1)) == [@untagged, subs_only]
    end

    test "a third language on its own sinks below the original" do
      ita = "Overgeared.S01E06.1080p.WEB-DL.ITA.H264"

      assert order(Enum.map([ita, @untagged], &source/1)) == [@untagged, ita]
    end

    test "the file's own tracks beat what its name claims" do
      # A name says "English Dub", the probe says the audio is Japanese. The
      # probe is the one that opened the file.
      lying = source(@dub_1080, %{tracks: %{audio: [%{lang: "ja"}]}})

      assert order([lying, source(@dual)]) == [@dual, @dub_1080]
    end

    test "the original with subtitles that have been read beats one that has not" do
      Application.put_env(:laev, :subs_lang, "en")

      checked = source(@untagged, %{langs: ["ja"], subs: ["en"]})
      unchecked = source("Overgeared S01E06 1080p WEB H264-OTHER")

      assert order([unchecked, checked]) == [@untagged, "Overgeared S01E06 1080p WEB H264-OTHER"]
    end

    test "subtitles never outrank a resolution" do
      Application.put_env(:laev, :subs_lang, "en")

      checked_720 = source("Overgeared S01E06 720p WEB H264-X", %{langs: ["ja"], subs: ["en"]})
      unchecked_1080 = source("Overgeared S01E06 1080p WEB H264-Y")

      assert order([checked_720, unchecked_1080]) == [
               "Overgeared S01E06 1080p WEB H264-Y",
               "Overgeared S01E06 720p WEB H264-X"
             ]
    end
  end

  describe "the original wanted" do
    setup do
      Application.put_env(:laev, :lang, "ja")
      :ok
    end

    test "untagged is exactly what was asked for" do
      assert order(Enum.map([@dual, @untagged], &source/1)) == [@untagged, @dual]
    end

    test "a dub-only release is not it" do
      assert order(Enum.map([@dub_1080, @untagged], &source/1)) == [@untagged, @dub_1080]
      assert order(Enum.map([@dub_1080, @dual], &source/1)) == [@dual, @dub_1080]
    end
  end

  describe "films are left alone" do
    setup do
      Application.put_env(:laev, :lang, "en")
      :ok
    end

    test "an untagged film is still English" do
      # Nothing here is anime, so untagged means English and there is nothing
      # to boost over: same resolution and size, so the order is the input's.
      film = fn name -> source(name, %{anime: false}) end
      untagged = film.("Heat.1995.1080p.BluRay.x264")
      dubbed = film.("Heat.1995.1080p.BluRay.ITA.Dub.x264")

      assert order([untagged, dubbed]) == [untagged.name, dubbed.name]
    end

    test "a film's Multi-Subs release is not read as holding a dub either" do
      # The same regex serves films, where reading "Multi-Subs" as multi audio
      # promoted a subtitled release over everything for anyone who had set a
      # language. Both are neutral now, so the input order stands either way.
      Application.put_env(:laev, :lang, "ru")

      film = fn name -> source(name, %{anime: false}) end
      subs = film.("Heat.1995.1080p.BluRay.Multi-Subs.x264")
      plain = film.("Heat.1995.1080p.BluRay.x264")

      assert order([subs, plain]) == [subs.name, plain.name]
      assert order([plain, subs]) == [plain.name, subs.name]
    end

    test "a film's dual-audio release is still read as multi" do
      Application.put_env(:laev, :lang, "ru")

      film = fn name -> source(name, %{anime: false}) end
      dual = film.("Heat.1995.1080p.BluRay.DualAudio.RUS.ENG.x264")
      plain = film.("Heat.1995.1080p.BluRay.x264")

      assert order([plain, dual]) == [dual.name, plain.name]
    end
  end

  describe "where the mark comes from" do
    test "every nyaa release is marked anime as it is parsed" do
      rss = """
      <rss><channel>
      <item><title>#{@dub_1080}</title>
      <nyaa:infoHash>AAAA1111</nyaa:infoHash><nyaa:seeders>12</nyaa:seeders>
      <nyaa:size>1.4 GiB</nyaa:size></item>
      <item><title>#{@untagged}</title>
      <nyaa:infoHash>BBBB2222</nyaa:infoHash><nyaa:seeders>30</nyaa:seeders>
      <nyaa:size>1.3 GiB</nyaa:size></item>
      </channel></rss>
      """

      parsed = Sources.parse_nyaa_rss(rss)

      assert length(parsed) == 2
      assert Enum.all?(parsed, & &1.anime)

      # And with the mark on, the dub leads a plain ranking of what nyaa gave,
      # though it has fewer seeders and the same resolution.
      Application.put_env(:laev, :lang, "en")
      assert [%{name: @dub_1080} | _] = Sources.rank(parsed)
    end
  end

  describe "could this release carry the dub at all" do
    setup do
      Application.put_env(:laev, :lang, "en")
      :ok
    end

    # What roki needs to stop probing: when nothing left on the list could be
    # a dub, another round cannot find one. It was carrying a copy of laev's
    # @multi_audio and @dub regexes to work this out.
    test "a name that says so, when nothing else is known" do
      assert Sources.maybe_audio_in?(source(@dub_1080), "en")
      assert Sources.maybe_audio_in?(source(@dual), "en")
      assert Sources.maybe_audio_in?(source(@multi), "en")
      assert Sources.maybe_audio_in?(source(@named_langs), "en")
    end

    test "an untagged release could not — it is the original" do
      refute Sources.maybe_audio_in?(source(@untagged), "en")
      assert Sources.maybe_audio_in?(source(@untagged), "ja")
    end

    test "a file that has been opened overrules its own name" do
      lying = source(@dub_1080, %{tracks: %{audio: [%{lang: "ja"}]}})

      refute Sources.maybe_audio_in?(lying, "en"),
             "the probe opened the file; the name does not get a second vote"

      honest = source(@untagged, %{tracks: %{audio: [%{lang: "en"}, %{lang: "ja"}]}})
      assert Sources.maybe_audio_in?(honest, "en")
    end

    test "the indexer's own list counts too" do
      assert Sources.maybe_audio_in?(source(@untagged, %{langs: ["ja", "en"]}), "en")
      refute Sources.maybe_audio_in?(source(@dub_1080, %{langs: ["ja"]}), "en")
    end

    test "a language spelled any of its ways" do
      assert Sources.maybe_audio_in?(source(@dub_1080), "English")
      assert Sources.maybe_audio_in?(source(@dub_1080), "eng")
    end

    test "nonsense is not a language" do
      refute Sources.maybe_audio_in?(source(@dub_1080), nil)
    end

    test "a film is read the other way round: untagged leaves it open" do
      # Untagged means English on these indexers, which is the opposite of what
      # it means for anime — and `strict_audio` depends on the difference, or
      # it would throw away every film it had not opened yet.
      film = source(@untagged, %{anime: false})

      assert Sources.maybe_audio_in?(film, "en")
      assert Sources.maybe_audio_in?(film, "fr"), "nothing in the name rules it out"
      refute Sources.maybe_audio_in?(source("Heat.1995.1080p.ITA.x264", %{anime: false}), "fr")
    end
  end

  describe "a list that cannot hold the dub" do
    setup do
      Application.put_env(:laev, :lang, "en")
      :ok
    end

    # What those rounds were for. Laev's ranking already puts the dub-tagged
    # names first, so once the releases that *could* be a dub are gone, what
    # is left is the original — and a traced play spent 40 seconds and 16
    # probes proving that one list at a time.
    test "strict_audio empties it, rather than offering the original as a maybe" do
      untagged = Enum.map([@untagged, "Overgeared S01E07 1080p WEB H264-OTHER"], &source/1)

      assert Sources.rank(untagged, strict_audio: "en") == []
    end

    test "and keeps the ones that could be" do
      kept =
        [@untagged, @dub_1080, @dual]
        |> Enum.map(&source/1)
        |> Sources.rank(strict_audio: "en")
        |> Enum.map(& &1.name)

      assert kept == [@dub_1080, @dual]
    end

    test "a film is not emptied by the same filter" do
      # Untagged films are English on these indexers; dropping the unexamined
      # would leave nothing to examine.
      films = Enum.map([@untagged], &source(&1, %{anime: false}))

      assert Sources.rank(films, strict_audio: "en") != []
    end

    test "a multi-audio name leaves any language open" do
      # "MULTi" says several and does not say which; it is still worth probing
      # for a language that is not English.
      assert Sources.rank([source(@multi)], strict_audio: "it") != []
      assert Sources.rank([source(@dual)], strict_audio: "it") != []
      assert Sources.rank([source(@dub_1080)], strict_audio: "it") == []
    end
  end

  describe "a caller that knows better" do
    test "rank/2 can say these are anime" do
      Application.put_env(:laev, :lang, "en")

      unmarked = Enum.map([@untagged, @dub_1080], &source(&1, %{anime: false}))

      # Unmarked, the untagged release is read as English and ties with the dub,
      # so the input order stands.
      assert order(unmarked) == [@untagged, @dub_1080]
      assert order(unmarked, anime: true) == [@dub_1080, @untagged]
    end

    test "rank_playable/2 takes it too" do
      Application.put_env(:laev, :lang, "en")

      pairs =
        for name <- [@untagged, @dub_1080], do: {source(name, %{anime: false}), %{url: name}}

      names = fn ranked -> Enum.map(ranked, fn {s, _stream} -> s.name end) end

      assert names.(Sources.rank_playable(pairs)) == [@untagged, @dub_1080]
      assert names.(Sources.rank_playable(pairs, anime: true)) == [@dub_1080, @untagged]
    end
  end
end
