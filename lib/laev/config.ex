defmodule Laev.Config do
  @moduledoc """
  Loads provider tokens and API keys into the app env.

  Sources, in order of precedence:

    1. Environment variables (`RD_TOKEN`, `TMDB_API_KEY`, …)
    2. `~/.config/laev/config` — plain `KEY=VALUE` lines, `#` comments,
       same key names as the environment variables.
  """

  @keys %{
    "RD_TOKEN" => :rd_token,
    "TORBOX_API_KEY" => :torbox_api_key,
    "TMDB_API_KEY" => :tmdb_key,
    "LAEV_LANG" => :lang,
    "LAEV_SUBS" => :subs_lang,
    "LAEV_MPV_ARGS" => :mpv_args,
    "LAEV_MPV_BIN" => :mpv_bin,
    "LAEV_PLAYER" => :player,
    "LAEV_POSTERS" => :posters,
    "LAEV_SKIP" => :skip,
    "LAEV_AUTOPLAY" => :autoplay,
    "LAEV_AUTO_SOURCE" => :auto_source,
    "TMDB_SESSION_ID" => :tmdb_session,
    "LAEV_MAX_RESOLUTION" => :max_resolution,
    "LAEV_STRICT_RESOLUTION" => :strict_resolution,
    "LAEV_DOWNLOAD_DIR" => :download_dir,
    "LAEV_LOGO_COLORS" => :logo_colors,
    "OPENSUBTITLES_API_KEY" => :opensubtitles_api_key,
    "OPENSUBTITLES_USERNAME" => :opensubtitles_username,
    "OPENSUBTITLES_PASSWORD" => :opensubtitles_password,
    "JACKETT_URL" => :jackett_url,
    "JACKETT_API_KEY" => :jackett_api_key,
    "JACKETT_INDEXER" => :jackett_indexer,
    "JIMAKU_API_KEY" => :jimaku_api_key,
    "MAL_CLIENT_ID" => :mal_client_id,
    "MAL_CLIENT_SECRET" => :mal_client_secret,
    "LAEV_MAL_SCROBBLE" => :mal_scrobble,
    "LAEV_SYNC_URL" => :sync_url,
    "LAEV_SYNC_TOKEN" => :sync_token,
    "LAEV_SYNC_AUTO" => :sync_auto,
    "LAEV_SYNC_LIVE" => :sync_live,
    "LAEV_SYNC_KEYS" => :sync_keys,
    "LAEV_RD_SWEEP" => :rd_sweep,
    "LAEV_RD_LINK_CACHE" => :rd_link_cache,
    "LAEV_RD_LINK_TTL" => :rd_link_ttl
  }

  @doc "The ENV_KEY => app-env-atom map for every configurable key."
  def keys, do: @keys

  # What travels with a laev key. Everything configurable except the sync
  # settings themselves — which are what bootstraps the restore, so carrying
  # them would be circular — and the machine-specific ones, since another
  # computer has neither the same download directory nor the same mpv flags,
  # and a path to a Windows mpv is meaningless everywhere but the machine it
  # was typed on.
  @unsynced ~w(LAEV_SYNC_URL LAEV_SYNC_TOKEN LAEV_SYNC_AUTO LAEV_SYNC_LIVE LAEV_SYNC_KEYS
               LAEV_DOWNLOAD_DIR LAEV_MPV_ARGS LAEV_MPV_BIN)

  @doc "Config keys that a laev key carries between machines."
  def syncable_keys, do: Map.keys(@keys) -- @unsynced

  @doc "The currently-set syncable keys, as ENV_KEY => value."
  def export do
    for key <- syncable_keys(),
        value = Application.get_env(:laev, Map.fetch!(@keys, key)),
        value not in [nil, ""],
        into: %{},
        do: {key, value}
  end

  @doc """
  Write restored keys to the config file and into the running app, skipping
  anything that isn't a key laev recognises. Returns how many were applied.
  """
  def import_keys(map) when is_map(map) do
    pairs =
      for {key, value} <- map,
          key in syncable_keys(),
          is_binary(value),
          String.trim(value) != "",
          do: {key, value}

    if pairs != [] do
      write(pairs)
      for {key, value} <- pairs, do: Application.put_env(:laev, Map.fetch!(@keys, key), value)
    end

    length(pairs)
  end

  def import_keys(_), do: 0

  @doc """
  Upsert `KEY=VALUE` lines in the config file, leaving everything else — other
  keys, comments, ordering — as it was. The file holds credentials, so it is
  kept owner-only.
  """
  def write(pairs) do
    path = path()
    File.mkdir_p!(Path.dirname(path))

    lines =
      case File.read(path) do
        {:ok, contents} -> String.split(contents, "\n")
        _ -> ["# laev config — created by laev setup"]
      end

    updated =
      Enum.reduce(pairs, lines, fn {key, value}, acc ->
        line = "#{key}=#{value}"
        present? = Enum.any?(acc, &String.starts_with?(String.trim_leading(&1), key <> "="))

        if present? do
          Enum.map(acc, fn l ->
            if String.starts_with?(String.trim_leading(l), key <> "="), do: line, else: l
          end)
        else
          acc ++ [line]
        end
      end)

    File.write!(path, Enum.join(updated, "\n"))
    File.chmod(path, 0o600)
  end

  def path do
    case Laev.Scope.current() do
      # A user on a server keeps their settings beside their own state, not in
      # the home directory of whoever the server runs as — which is one
      # directory shared by everybody.
      %Laev.Scope{dir: dir} when is_binary(dir) ->
        Path.join(dir, "config")

      _ ->
        config_home = System.get_env("XDG_CONFIG_HOME") || Path.join(System.user_home!(), ".config")
        Path.join([config_home, "laev", "config"])
    end
  end

  @doc """
  The settings written in a directory, as the names the application uses.

  For building a scope out of what a user has saved, which is the other half of
  being able to change it: `Laev.Scope.load/2` reads this.
  """
  def read_dir(dir) do
    file = read_file(Path.join(dir, "config"))

    for {env_key, app_key} <- @keys, value = file[env_key], value not in [nil, ""], into: %{} do
      {app_key, value}
    end
  end

  def load do
    file = read_file(path())

    for {env_key, app_key} <- @keys do
      # Back-compat: accept the older KALA_* / KINO_* names too (env or
      # config file), so a config written before a rename keeps working.
      names =
        [env_key | for(p <- ["KALA_", "KINO_"], do: String.replace_prefix(env_key, "LAEV_", p))]
        |> Enum.uniq()

      value =
        Enum.find_value(names, &System.get_env/1) || Enum.find_value(names, &file[&1])

      if value not in [nil, ""], do: Laev.Scope.set(app_key, value)
    end

    :ok
  end

  @doc "Preferred audio language for source ranking (LAEV_LANG), default \"en\"."
  def lang, do: normalise_lang(Laev.Scope.get(:lang)) || "en"

  @doc """
  One language code out of whatever somebody typed.

  "fr", "FR", "fre", "fra" and "French" are the same language, and a setting
  edited by hand in a terminal has to mean what a dropdown means. Before this,
  a value laev did not recognise simply ranked nothing first and said nothing
  about why.

  Returns a two-letter code, or the trimmed input when it is not a language
  laev knows — which is better than nil, since an unknown code still ranks
  releases that happen to carry it.
  """
  def normalise_lang(nil), do: nil

  def normalise_lang(value) when is_binary(value) do
    key = value |> String.trim() |> String.downcase()

    cond do
      # "no" is Norwegian, not an answer. It read as "off" here for as long as
      # this function existed, which made Norwegian the one language that could
      # not be chosen — and, because release tracks come through here too, made
      # every Norwegian audio track rank as a language laev did not know.
      key in ["", "off", "none"] -> nil
      code = Map.get(language_codes(), key) -> code
      true -> key
    end
  end

  def normalise_lang(_value), do: nil

  # Built from the same alias table the player uses, so there is one list of
  # what a language is called rather than two that can disagree.
  defp language_codes do
    case :persistent_term.get({__MODULE__, :lang_codes}, nil) do
      nil ->
        built = build_language_codes()
        :persistent_term.put({__MODULE__, :lang_codes}, built)
        built

      built ->
        built
    end
  end

  @language_names %{
    "en" => ~w(english eng en),
    "ru" => ~w(russian rus ru),
    "ja" => ~w(japanese jpn jap jp ja),
    "es" => ~w(spanish spa esp es castellano),
    "fr" => ~w(french fre fra fr francais français),
    "de" => ~w(german ger deu de deutsch),
    "it" => ~w(italian ita it italiano),
    "pt" => ~w(portuguese por pt português),
    "uk" => ~w(ukrainian ukr uk),
    "zh" => ~w(chinese chi zho zh mandarin),
    "ko" => ~w(korean kor ko),
    "hi" => ~w(hindi hin hi),
    "ar" => ~w(arabic ara ar),
    "pl" => ~w(polish pol pl),
    "tr" => ~w(turkish tur tr),
    "nl" => ~w(dutch nld dut nl),
    "sv" => ~w(swedish swe sv),
    "da" => ~w(danish dan da),
    "fi" => ~w(finnish fin fi),
    "no" => ~w(norwegian nor nb no),
    "cs" => ~w(czech cze ces cs),
    "he" => ~w(hebrew heb he),
    "th" => ~w(thai tha th),
    "vi" => ~w(vietnamese vie vi),
    "id" => ~w(indonesian ind id)
  }

  @doc """
  The languages laev knows, as `{code, name}`, for anything that offers a
  choice of one.

  The same table the aliases are built from, so a menu cannot come to offer a
  language the ranking does not recognise, or miss one it does. English first —
  it is the default and most people's answer — then the rest alphabetically.
  """
  @spec languages() :: [{String.t(), String.t()}]
  def languages do
    @language_names
    |> Enum.map(fn {code, [name | _aliases]} -> {code, String.capitalize(name)} end)
    |> Enum.sort_by(fn {code, name} -> {code != "en", name} end)
  end

  @doc """
  What to call a language code, for a screen that has to show one. The code
  itself when laev has no name for it — a setting may hold anything somebody
  typed, and a code still ranks releases that carry it.
  """
  @spec language_name(String.t() | nil) :: String.t() | nil
  def language_name(nil), do: nil

  def language_name(code) do
    case List.keyfind(languages(), code, 0) do
      {^code, name} -> name
      _ -> code
    end
  end

  defp build_language_codes do
    for {code, names} <- @language_names, name <- [code | names], into: %{}, do: {name, code}
  end

  @doc """
  Subtitle language (LAEV_SUBS): the normalized language code, or `nil` when
  disabled ("off"/"none", any case). Defaults to "en" — deliberately NOT
  LAEV_LANG, which is an *audio* ranking preference (a ja-audio fan usually
  still wants English subs unless they say otherwise).
  """
  def subs_lang do
    case Laev.Scope.get(:subs_lang) do
      nil -> "en"
      value -> normalise_lang(value)
    end
  end

  @doc """
  Which player to hand streams to (LAEV_PLAYER): "mpv" (the default in a
  terminal), "vlc", or "browser" — the film in the page, which is what a web
  interface uses unless somebody asks for their own player instead.

  mpv is the better fit — laev gives it a script that tracks the position from
  inside the player, skips intros and remembers your audio and subtitle
  languages — but it isn't everyone's player, and VLC plays the same streams.
  VLC is followed through its web interface instead, which costs intro skipping
  and the stinger prompt and nothing else.
  """
  def player do
    case Laev.Scope.get(:player) do
      value when is_binary(value) ->
        case value |> String.trim() |> String.downcase() do
          "vlc" -> "vlc"
          "browser" -> "browser"
          _ -> "mpv"
        end

      _ ->
        # The terminal has no page to play anything in, so its default is a
        # player on the machine. A web interface sets "browser" on the scope
        # it builds, which is where that default belongs.
        "mpv"
    end
  end

  @doc "The player as an atom, for dispatch."
  def player_atom do
    case player() do
      "vlc" -> :vlc
      "browser" -> :browser
      _ -> :mpv
    end
  end

  @doc """
  Poster preview style (LAEV_POSTERS): "auto" (sharp pixel graphics via the
  terminal's image protocol — the default), "ascii" (colored ASCII glyphs on
  the terminal's own background), "ascii-bg" (ASCII with painted cell
  backgrounds), or "off" (no poster previews).
  """
  def posters do
    case Laev.Scope.get(:posters) do
      value when is_binary(value) -> value |> String.trim() |> String.downcase()
      _ -> "auto"
    end
  end

  @doc """
  Intro/credits skipping (LAEV_SKIP): "ask" (default — show a Skip button
  when an intro is detected, skip only on Tab), "auto" (skip immediately),
  or "off". Detection: AniSkip timestamps for anime + named chapters.
  """
  def skip do
    case Laev.Scope.get(:skip) do
      value when is_binary(value) ->
        case value |> String.trim() |> String.downcase() do
          off when off in ["off", "none", "false"] -> "off"
          "auto" -> "auto"
          _ -> "ask"
        end

      _ ->
        "ask"
    end
  end

  @doc """
  Play the best source instead of asking which one. **On** unless turned off.

  The sources are checked either way — this only decides whether the list is
  put to the user or the top of it is simply played. On by default because
  pressing enter on a film and having it start is what people expect; the list
  is one key away for anyone who wants it, and off is one setting away for
  anyone who always does.
  """
  def auto_source? do
    case Laev.Scope.get(:auto_source) do
      value when is_binary(value) -> String.downcase(String.trim(value)) not in ["off", "false", "no", "0"]
      _ -> true
    end
  end

  @doc """
  The highest resolution to pick automatically — `nil` for no ceiling.

  Best does not mean biggest. A 4K remux is 86GB and the wrong answer on a
  connection that can't carry it or a screen that can't show it, so the
  automatic pick looks for the best release *at or below* this and only goes
  over when there is nothing under it. 1080p by default; the picker still
  lists everything.
  """
  def max_resolution do
    case Laev.Scope.get(:max_resolution) do
      value when is_binary(value) ->
        case value |> String.trim() |> String.downcase() do
          v when v in ["2160p", "4k", "uhd"] -> "2160p"
          v when v in ["1080p", "fhd", "full hd"] -> "1080p"
          v when v in ["720p", "hd"] -> "720p"
          v when v in ["480p", "sd"] -> "480p"
          _ -> nil
        end

      _ ->
        "1080p"
    end
  end

  @doc """
  Look only at releases within the ceiling, rather than merely preferring them.

  Off by default, and the difference matters: normally every release is found
  and listed, and the ceiling decides only which one starts by itself — so the
  4K you didn't want automatically is still one keypress away under "try
  another source". On, releases above the ceiling are never probed at all,
  which is what you want when you will never watch them and would rather not
  spend the check on them.
  """
  def strict_resolution? do
    case Laev.Scope.get(:strict_resolution) do
      value when is_binary(value) -> String.downcase(String.trim(value)) in ["on", "true", "yes", "1"]
      _ -> false
    end
  end

  @doc """
  Autoplay the next episode when one ends (LAEV_AUTOPLAY): "off" by default —
  binge-watching is strictly opt-in ("on" here, `--binge`, or the post-play
  menu's autoplay entry).
  """
  def autoplay? do
    case Laev.Scope.get(:autoplay) do
      value when is_binary(value) ->
        String.downcase(String.trim(value)) in ["on", "true", "yes", "1"]

      _ ->
        false
    end
  end

  @doc "Whether finishing an anime episode scrobbles to MyAnimeList (LAEV_MAL_SCROBBLE, default on)."
  def mal_scrobble? do
    case Laev.Scope.get(:mal_scrobble) do
      value when is_binary(value) -> String.downcase(String.trim(value)) not in ["off", "false", "no", "0"]
      _ -> true
    end
  end

  @doc "True when the user explicitly set LAEV_SUBS."
  def subs_explicit?, do: Laev.Scope.get(:subs_lang) != nil

  @doc "Which keys are configured (by env-var name), for `laev config`."
  def status do
    for {env_key, app_key} <- @keys, into: %{} do
      {env_key, Laev.Scope.get(app_key) not in [nil, ""]}
    end
  end

  @doc """
  What the config file says for a key, ignoring the environment.

  For the few things that want to know what is *written down* rather than what
  is in force: a migration may rewrite a file it owns, and must not pretend to
  rewrite an environment variable it doesn't.
  """
  def file_value(key) when is_binary(key), do: read_file(path())[key]

  defp read_file(path) do
    case File.read(path) do
      {:ok, contents} ->
        for line <- String.split(contents, "\n"),
            line = String.trim(line),
            line != "" and not String.starts_with?(line, "#"),
            [key, value] <- [String.split(line, "=", parts: 2)],
            into: %{} do
          {String.trim(key), String.trim(value)}
        end

      {:error, _} ->
        %{}
    end
  end
end
