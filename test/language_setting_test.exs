defmodule Laev.LanguageSettingTest do
  use ExUnit.Case, async: true

  alias Laev.Config

  # The language settings were typed in by hand, because a setting is a string
  # and "en" is a short one. The codes are not guessable, though — "ja" and not
  # "jp", "zh" for Mandarin — and a code laev does not know ranks nothing and
  # says nothing about why. `normalise_lang/1` exists mostly to rescue what
  # people typed instead, which is a fix for a question that should not have
  # been asked.

  describe "the list a menu offers" do
    test "is every language the ranking knows, once each" do
      codes = Enum.map(Config.languages(), &elem(&1, 0))

      assert length(codes) == length(Enum.uniq(codes))
      assert "en" in codes
      assert "ja" in codes
      assert "zh" in codes
      assert length(codes) >= 20
    end

    test "and nothing the ranking would not recognise" do
      # The point of building it from the alias table: a menu that offers a
      # language laev cannot rank is a setting that silently does nothing.
      for {code, _name} <- Config.languages() do
        assert Config.normalise_lang(code) == code, "#{code} is not a code laev reads back"
      end
    end

    test "with English first, then the rest in alphabetical order" do
      # It is the default and most people's answer; a list that opens on Arabic
      # because the table happens to start there helps nobody.
      [{first_code, first_name} | rest] = Config.languages()

      assert first_code == "en"
      assert first_name == "English"

      names = Enum.map(rest, &elem(&1, 1))
      assert names == Enum.sort(names)
    end

    test "named the way a person would say it, not the way a file does" do
      assert {"ja", "Japanese"} in Config.languages()
      assert {"pt", "Portuguese"} in Config.languages()
      refute Enum.any?(Config.languages(), fn {_code, name} -> name =~ ~r/^[a-z]/ end)
    end
  end

  describe "a language whose code is also a word" do
    test "Norwegian is a language, not an answer of no" do
      # It read as "off" for as long as `normalise_lang/1` existed, which made
      # Norwegian the one language in the table that could not be chosen: the
      # picker would save "no" and the setting would read back as English.
      assert Config.normalise_lang("no") == "no"
      assert {"no", "Norwegian"} in Config.languages()
    end

    test "and a release's Norwegian track is a track laev knows" do
      # The same function reads the languages off releases and media tracks, so
      # this cost more than a setting: every Norwegian audio track ranked as a
      # language laev had never heard of.
      assert Config.normalise_lang("nor") == "no"
      assert Config.normalise_lang("nb") == "no"
    end

    test "while off is still off, in the words that only mean that" do
      assert Config.normalise_lang("off") == nil
      assert Config.normalise_lang("none") == nil
      assert Config.normalise_lang("") == nil
      assert Config.normalise_lang("   ") == nil
    end
  end

  describe "naming a code for a screen" do
    test "a language laev knows is called by its name" do
      assert Config.language_name("ja") == "Japanese"
      assert Config.language_name("en") == "English"
    end

    test "and one it does not is shown as it was given" do
      # A setting may hold anything that was ever typed into it, and an unknown
      # code still ranks releases carrying it — so it is shown, not hidden.
      assert Config.language_name("eo") == "eo"
      assert Config.language_name("klingon") == "klingon"
    end

    test "nothing set is nothing to name" do
      assert Config.language_name(nil) == nil
    end
  end

  describe "the settings screen" do
    @source File.read!("lib/laev/cli.ex")

    test "offers both languages as a list rather than a prompt" do
      # Asserted against the source because the settings table is data read by
      # one `case`, and the thing that regresses is a row quietly going back to
      # `:text` — which no behavioural test would notice.
      assert @source =~ ~r/\{"LAEV_LANG", "Audio language", \{:pick, :language\}\}/
      assert @source =~ ~r/\{"LAEV_SUBS", "Subtitle language", \{:pick, :subtitles\}\}/
    end

    test "the subtitle list opens with a way to turn them off" do
      # The one option that is not a language. Read from the source for the
      # same reason as the row above: it is a list built in one place and
      # nothing else would notice it going missing.
      assert @source =~ ~r/\{"off", "Off — no subtitles"\}/
    end

    test "and subtitles can still be turned off" do
      # The one option that is not a language: audio always resolves to some
      # preference, subtitles genuinely can be none.
      assert Config.normalise_lang("off") == nil
      assert Config.subs_lang() in [nil, "en"] or is_binary(Config.subs_lang())
    end
  end
end
