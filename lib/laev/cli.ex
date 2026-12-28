defmodule Laev.CLI do
  @moduledoc """
  The `laev` command-line interface.

  Emits JSON on stdout (one document per invocation) so frontends — the
  Omarchy overlay, scripts, a future TUI — can consume it. `--pretty` renders
  a human-readable listing instead.
  """

  alias Laev.{Shelf, Config, Kitsu, Player, Providers, RD, SessionCache, Sources, Tmdb, Tracks}
  # How long an answer about a show that is still airing may be reused inside
  # one run. laev can sit open for days — a session that started before an
  # episode dropped must not still believe it.
  @airing_ttl_s 30 * 60

  # The check made at the click itself is allowed to be reused only for as
  # long as one click takes.
  @verify_ttl_s 60

  # How long a search may hold a play before it answers with what it has. The
  # rest arrives through `on_late` and joins the next page — measured on a real
  # account, the quick sites are in within a second and Nyaa can take
  # seventeen. Up here with the other constants: an attribute read above its own
  # definition is nil, which the compiler says and I have now been told twice.
  @early_search_ms 1_500

  # How long to wait for a slow site when the quick ones found nothing at all.
  # Two of these, so the whole wait is the search's own budget — after which
  # every indexer has been given up on and nothing more is coming.
  @late_source_wait_ms 12_000

  @backends %{"apibay" => :apibay, "nyaa" => :nyaa, "anime" => :anime}

  def main(argv) do
    case argv do
      ["search" | rest] -> search(rest)
      ["watch" | rest] -> watch(rest)
      ["download" | rest] -> download(rest)
      ["featured" | _] -> featured()
      ["calendar" | _] -> calendar()
      ["continue" | _] -> continue()
      ["resume" | _] -> resume()
      ["resolve" | rest] -> resolve(rest)
      ["play" | rest] -> play(rest)
      ["colors" | _] -> debug_colors()
      ["config" | _] -> config()
      ["stats" | _] -> stats()
      ["setup" | _] -> setup()
      ["doctor" | _] -> doctor()
      ["clean" | _] -> clean()
      ["update" | _] -> update()
      ["mal" | rest] -> mal(rest)
      ["tmdb" | rest] -> tmdb_account(rest)
      ["sync" | rest] -> sync_cmd(rest)
      ["help" | _] -> usage(0)
      ["--help" | _] -> usage(0)
      [] -> if tty?(), do: main_menu(), else: usage(1)
      [other | _] -> die("unknown command: #{other} (try: laev help)")
    end
  end


  # ── the Watchlist, which knows what you are in the middle of ──────
  #
  # The rules moved to Laev.Shelf, which answers in rows and counts; these are
  # the names the screens here read best by. Every one of them is the same
  # function a second interface would call, which is the point.
  defp watching_rows(report), do: Shelf.rows(report)
  defp watching_tally, do: Shelf.tally()
  defp section_of(row), do: Shelf.section_of(row)
  defp divide_sections(rows), do: Shelf.divide_sections(rows)
  defp seen?(title), do: Shelf.seen?(title)
  defp first_unwatched_title(titles), do: Shelf.first_unwatched_title(titles)
  defp marks_by_show, do: Shelf.marks_by_show()
  defp anime_marks, do: Shelf.anime_marks()
  defp anime_list, do: Shelf.anime_list()
  defp complete_season?(id, season, marked), do: Shelf.complete_season?(id, season, marked)
  defp load_cards(keys, report), do: Shelf.load_cards(keys, report)
  defp anime_watched_note(title), do: Shelf.anime_watched_note(title)
  defp concluded?(details), do: Shelf.concluded?(details)
  defp seasons_complete?(details, marks), do: Shelf.seasons_complete?(details, marks)

  # ── main menu (bare `laev` at a terminal) ─────────────────────────

  # The LAEV ship mark over the main menu (laev = ship) — chafa block render
  # of the sailboat + wordmark (margin-trimmed, quadrant/half glyphs, max
  # work factor), pre-rendered into source. Lit row by row in the marquee
  # red→gold gradient.
  @banner [
    "      ▅▗▖        ▐██▏          ████▖     █████████ ▐██▙     ▗██▛",
    "    ▗█▊▐█▅       ▐██▏         ▟██▜██     ██▉▔▔▔▔▔▔  ▜██▖    ███▘",
    "   ▗██▊▐██▙      ▐██▏        ▗██▋▝██▙    ██▉▁▁▁▁▁▁  ▕███   ▟██▌ ",
    "  ▟███▊▐████▖    ▐██▏        ███▏ ▜██▖   ████████▌   ▐██▋ ▗██▛  ",
    " ▝▀▀▀▀▘▝▀▀▀▀▀    ▐██▏       ▟███▆▆▇███   ██▉▔▔▔▔▔     ▜██▏▟██▘  ",
    " ▀███████████▀   ▐██▂▂▂▂▂▂ ▗██▛▀▀▀▀▜██▙  ██▉▂▂▂▂▂▂    ▝██▙██▌   ",
    "  ▝▜███████▛▘    ▐███████▉ ███▘     ▜██▖ █████████     ▐███▛    "
  ]
  # Fixed red→gold anchors used when the terminal won't report its palette.
  @ramp_fallback {{0xE0, 0x30, 0x00}, {0xFF, 0xD0, 0x00}}

  defp print_banner do
    {_rows, cols} = tty_size()
    lines = banner_lines()
    width = lines |> Enum.map(&String.length/1) |> Enum.max()

    if cols >= width + 6 do
      IO.puts(:stderr, "")
      total = length(lines)
      panel = if cols >= width + 46, do: week_panel(cols), else: []
      {c0, c1} = ramp_anchors()

      lines
      |> Enum.with_index()
      |> Enum.each(fn {line, i} ->
        frac = if total > 1, do: i / (total - 1), else: 0.0
        IO.puts(:stderr, "  " <> colorize_banner(line, lerp_rgb(c0, c1, frac)) <> panel_at(panel, i))
      end)

      indent = 2 + max(div(width - 24, 2), 0)

      IO.puts(
        :stderr,
        IO.ANSI.format([
          :faint,
          :italic,
          String.duplicate(" ", indent) <> "· your terminal cinema ·",
          :reset
        ])
      )
    end
  end

  # ~/.laev/banner.txt overrides the built-in art — edit it by hand, rerun
  # laev, see it live; delete the file to get the built-in back. Rows are
  # padded to a uniform width so the gradient/panel alignment holds.
  defp banner_lines do
    dir = Laev.Scope.dir()

    with {:ok, contents} <- File.read(Path.join(dir, "banner.txt")),
         rows = contents |> String.split("\n") |> trim_blank_edges(),
         false <- rows == [] do
      w = rows |> Enum.map(&String.length/1) |> Enum.max()
      Enum.map(rows, &String.pad_trailing(&1, w))
    else
      _ -> @banner
    end
  rescue
    _ -> @banner
  end

  defp trim_blank_edges(rows) do
    blank? = &(String.trim(&1) == "")
    rows |> Enum.drop_while(blank?) |> Enum.reverse() |> Enum.drop_while(blank?) |> Enum.reverse()
  end


  # "this week" beside the banner: the next-7-days pulse from the calendar
  # cache (read-only — the home screen never fetches). Absent when nothing
  # is due, the terminal is narrow, or nothing is cached yet.
  defp week_panel(cols) do
    if cols >= 100 and Tmdb.configured?() do
      rows = Laev.Calendar.cached_events()

      case Enum.map(rows, &panel_row/1) do
        [] ->
          []

        formatted ->
          {shown, rest} = Enum.split(formatted, 6)

          more =
            if rest == [],
              do: [],
              else: [
                IO.iodata_to_binary(
                  IO.ANSI.format_fragment([:faint, "… #{length(rest)} more — ⧉ calendar", :reset])
                )
              ]

          header =
            IO.iodata_to_binary(IO.ANSI.format_fragment([:bright, "this week", :reset]))

          [header | shown] ++ more
      end
    else
      []
    end
  rescue
    _ -> []
  end

  defp panel_at(panel, i) do
    case Enum.at(panel, i) do
      nil -> ""
      row -> "    " <> row
    end
  end

  defp panel_row(ev) do
    date = Date.from_iso8601!(ev["date"])
    label = short_event(ev)

    {style, prefix} =
      case Date.compare(date, Date.utc_today()) do
        :lt ->
          {[:green], "out ▶"}

        :eq ->
          {[:green, :bright], "today"}

        :gt ->
          days = Date.diff(date, Date.utc_today())
          {[:yellow], "#{Elixir.Calendar.strftime(date, "%a")} ·#{days}d"}
      end

    IO.iodata_to_binary(
      IO.ANSI.format_fragment(style ++ ["▪ ", String.pad_trailing(prefix, 8), :reset, label])
    )
  end

  defp colorize_banner(line, {r, g, b}) do
    code = "\e[38;2;#{r};#{g};#{b}m"
    shadow = IO.ANSI.light_black()

    line
    |> String.graphemes()
    |> Enum.map_join(fn
      " " -> " "
      "_" -> shadow <> "_"
      stroke -> code <> stroke
    end)
    |> Kernel.<>(IO.ANSI.reset())
  end

  defp lerp_rgb({r0, g0, b0}, {r1, g1, b1}, t) do
    {round(r0 + (r1 - r0) * t), round(g0 + (g1 - g0) * t), round(b0 + (b1 - b0) * t)}
  end

  # Marquee endpoints from the LIVE terminal palette (color 1 = red, 3 =
  # yellow) via an OSC-4 query — so the gradient is interpolated through
  # *this theme's* colors and re-tints when omarchy switches themes. Falls
  # back to a fixed red→gold ramp if the terminal doesn't answer.
  #
  # Accent gradient: query the theme's 6 main palette colors and gradient
  # between its two most-saturated, most-different-hue ones — so the fish
  # takes on the theme's dominant hues (cool theme → cool fish, warm → warm)
  # instead of a forced red→gold. Monochrome/greyscale themes fall back.
  defp ramp_anchors do
    case logo_override() do
      {_, _} = pair -> pair
      _ -> auto_ramp_anchors()
    end
  end

  # LAEV_LOGO_COLORS="#rrggbb,#rrggbb" forces the gradient endpoints — a
  # reliable manual path when the terminal won't answer the palette query.
  defp logo_override do
    with s when is_binary(s) <- Laev.Scope.get(:logo_colors),
         [a, b] <- s |> String.split(",", parts: 2) |> Enum.map(&parse_hex/1),
         true <- a != nil and b != nil do
      {a, b}
    else
      _ -> nil
    end
  end

  defp parse_hex(s) do
    case s |> String.trim() |> String.trim_leading("#") do
      <<r::binary-2, g::binary-2, b::binary-2>> ->
        with {rr, ""} <- Integer.parse(r, 16),
             {gg, ""} <- Integer.parse(g, 16),
             {bb, ""} <- Integer.parse(b, 16),
             do: {rr, gg, bb},
             else: (_ -> nil)

      _ ->
        nil
    end
  end

  defp auto_ramp_anchors do
    # Prefer the terminal's config file (reliable, re-themes when the config
    # symlink repoints — e.g. omarchy theme switching); fall back to the live
    # OSC-4 query for terminals we don't parse.
    palette = case config_palette() do
      p when map_size(p) >= 2 -> p
      _ -> query_palette()
    end

    saturated =
      palette
      |> Map.values()
      |> Enum.filter(fn rgb -> saturation(rgb) >= 0.25 end)
      |> Enum.sort_by(&saturation/1, :desc)

    case saturated do
      [] ->
        @ramp_fallback

      [only] ->
        # One saturated hue: gradient from a darker to brighter shade of it.
        {scale(only, 0.65), only}

      [a | rest] ->
        b = Enum.max_by(rest, &hue_distance(a, &1))
        {a, b}
    end
  rescue
    _ -> @ramp_fallback
  end

  # The theme's palette read from the terminal's own config file — reliable
  # and no tty round-trip (the OSC-4 query can't be read back from a BEAM
  # child). Tries the config-file terminals that exist; the one matching the
  # current terminal ($TERM/$TERM_PROGRAM) is tried first. Re-read each
  # launch, so a theme switch (e.g. omarchy repointing foot's include) is
  # picked up automatically. %{1..6 => {r,g,b}}.
  #
  # Covered: foot, kitty, ghostty, alacritty, wezterm (Linux + macOS, same
  # ~/.config files). Not auto-readable: macOS Terminal/iTerm2, Windows
  # Terminal — those use LAEV_LOGO_COLORS or the red→gold fallback.
  defp config_palette do
    Enum.find_value(terminal_sources(), %{}, fn read ->
      case read.() do
        p when map_size(p) >= 2 -> p
        _ -> nil
      end
    end)
  rescue
    _ -> %{}
  end

  # Config readers, ordered with the active terminal first.
  defp terminal_sources do
    cfg = System.get_env("XDG_CONFIG_HOME") || Path.join(System.user_home!(), ".config")
    term = String.downcase((System.get_env("TERM") || "") <> " " <> (System.get_env("TERM_PROGRAM") || ""))

    all = [
      {"foot", fn -> palette_ini_kv(Path.join([cfg, "foot", "foot.ini"]), ~r/(?:regular|color)/) end},
      {"kitty", fn -> palette_kitty(Path.join([cfg, "kitty", "kitty.conf"])) end},
      {"ghostty", fn -> palette_ghostty(Path.join([cfg, "ghostty", "config"])) end},
      {"alacritty", fn -> palette_alacritty(cfg) end},
      {"wezterm", fn -> palette_alacritty(cfg) end}
    ]

    {active, rest} = Enum.split_with(all, fn {name, _} -> String.contains?(term, name) end)
    Enum.map(active ++ rest, fn {_name, read} -> read end)
  end

  # foot-style INI: `regularN = #rrggbb` / `colorN = rrggbb`, following include=.
  defp palette_ini_kv(base, prefix) do
    [base | ini_includes(base)]
    |> Enum.flat_map(fn path ->
      case File.read(path) do
        {:ok, body} ->
          for [_, n, hex] <- Regex.scan(~r/^\s*#{Regex.source(prefix)}([1-6])\s*=\s*#?([0-9a-fA-F]{6})/m, body),
              rgb = parse_hex(hex),
              rgb != nil,
              do: {String.to_integer(n), rgb}

        _ ->
          []
      end
    end)
    |> Map.new()
  end

  # kitty: `color1 #rrggbb`, following `include`.
  defp palette_kitty(base) do
    includes =
      case File.read(base) do
        {:ok, body} ->
          Regex.scan(~r/^\s*include\s+(.+)$/m, body)
          |> Enum.map(fn [_, p] -> Path.expand(expand_path(String.trim(p)), Path.dirname(base)) end)

        _ ->
          []
      end

    [base | includes]
    |> Enum.flat_map(fn path ->
      case File.read(path) do
        {:ok, body} ->
          for [_, n, hex] <- Regex.scan(~r/^\s*color([1-6])\s+#?([0-9a-fA-F]{6})/m, body),
              rgb = parse_hex(hex),
              rgb != nil,
              do: {String.to_integer(n), rgb}

        _ ->
          []
      end
    end)
    |> Map.new()
  end

  # ghostty: `palette = 1=#rrggbb`.
  defp palette_ghostty(path) do
    case File.read(path) do
      {:ok, body} ->
        for [_, n, hex] <- Regex.scan(~r/palette\s*=\s*([1-6])=#?([0-9a-fA-F]{6})/m, body),
            rgb = parse_hex(hex),
            rgb != nil,
            into: %{},
            do: {String.to_integer(n), rgb}

      _ ->
        %{}
    end
  end

  # alacritty (TOML/YAML) & wezterm: named normal colors under a colors block.
  defp palette_alacritty(cfg) do
    names = %{"red" => 1, "green" => 2, "yellow" => 3, "blue" => 4, "magenta" => 5, "cyan" => 6}

    paths =
      [
        Path.join([cfg, "alacritty", "alacritty.toml"]),
        Path.join([cfg, "alacritty", "alacritty.yml"]),
        Path.join([cfg, "wezterm", "wezterm.lua"])
      ]

    Enum.reduce(paths, %{}, fn path, acc ->
      case File.read(path) do
        {:ok, body} ->
          found =
            for {name, n} <- names,
                [_, hex] <- Regex.scan(~r/#{name}\s*[:=]\s*["']#?([0-9a-fA-F]{6})["']/i, body),
                rgb = parse_hex(hex),
                rgb != nil,
                into: %{},
                do: {n, rgb}

          Map.merge(found, acc)

        _ ->
          acc
      end
    end)
  end

  defp ini_includes(path) do
    case File.read(path) do
      {:ok, body} ->
        Regex.scan(~r/^\s*include\s*=\s*(.+)$/m, body)
        |> Enum.map(fn [_, p] -> expand_path(String.trim(p)) end)

      _ ->
        []
    end
  end

  defp expand_path(p) do
    p
    |> String.replace_prefix("~", System.user_home!())
    |> String.replace("$HOME", System.user_home!())
  end

  # One combined OSC-4 query for palette colors 1..6 (red green yellow blue
  # magenta cyan) — a single terminal round-trip. %{index => {r,g,b}}.
  defp query_palette do
    osc = "\e]4;1;?;2;?;3;?;4;?;5;?;6;?\e\\"

    # Send the query, let the terminal's reply land in the tty buffer, then
    # read it. `dd` with min 0/time does one bounded read of whatever arrived
    # — unlike `head`, which quits on the first (pre-reply) empty read.
    script =
      "old=$(stty -g </dev/tty) || exit 1; " <>
        "stty raw -echo min 0 time 4 </dev/tty; " <>
        "printf %s #{inspect(osc)} >/dev/tty; " <>
        "sleep 0.2; " <>
        "dd bs=1024 count=1 </dev/tty 2>/dev/null; " <>
        "stty \"$old\" </dev/tty"

    case System.cmd("sh", ["-c", script], stderr_to_stdout: true) do
      {out, 0} -> parse_palette(out)
      _ -> %{}
    end
  rescue
    _ -> %{}
  end

  # Each response: ESC ]4;N;rgb:RRRR/GGGG/BBBB ST — 16-bit channels, hi byte.
  defp parse_palette(out) do
    ~r/\]4;(\d+);rgb:([0-9a-fA-F]+)\/([0-9a-fA-F]+)\/([0-9a-fA-F]+)/
    |> Regex.scan(out)
    |> Map.new(fn [_, n, r, g, b] -> {String.to_integer(n), {hi8(r), hi8(g), hi8(b)}} end)
  end

  defp hi8(hex), do: hex |> String.pad_trailing(2, "0") |> String.slice(0, 2) |> String.to_integer(16)

  # Saturation of an RGB (0..1): how far from grey it is.
  defp saturation({r, g, b}) do
    mx = Enum.max([r, g, b])
    mn = Enum.min([r, g, b])
    if mx == 0, do: 0.0, else: (mx - mn) / mx
  end

  # A crude hue distance so the two anchors read as different colors, not two
  # near-identical shades — compares the ordering/ratios of the channels.
  defp hue_distance({r1, g1, b1}, {r2, g2, b2}) do
    abs(r1 - r2) + abs(g1 - g2) + abs(b1 - b2)
  end

  defp scale({r, g, b}, f), do: {round(r * f), round(g * f), round(b * f)}

  defp main_menu do
    # Home is the root: the way back from here is nowhere, and anything left on
    # the stack by a screen that returned normally rather than through esc is
    # dropped. A dead end can then never land on a screen you have left.
    Laev.Nav.reset()

    # First run with no keys: go straight into the wizard instead of letting
    # every menu entry die with "RD_TOKEN is not set".
    unless Providers.any_configured?() and Tmdb.configured?() do
      IO.puts(:stderr, "\n  missing keys — let's set you up first")
      setup()
    end

    maybe_startup_sync()

    clear_screen()
    print_banner()
    IO.puts(:stderr, greeting())
    print_update_status()
    print_subscription_status()

    items =
      List.flatten([
        now_playing_item(),
        up_next_item(),
        {:continue, "▶ Continue — pick up where you left off"},
        # What you are in the middle of comes before what you might start: this
        # row, then enter, then enter again is the whole path back to last night.
        watching_row(),
        {:featured, "★ Featured — trending movies, shows & anime"},
        {:saved, saved_row()},
        {:calendar, calendar_row()},
        {:search, "⌕ Search — find something by name"},
        completed_row(),
        {:stats, "⧗ Stats — how much you've watched"},
        {:settings, "⚙ Settings — toggles & preferences"}
      ])

    case pick(items, &menu_label/1, "↑↓ to move · enter to select · esc to quit", nil, nil, [], :abort) do
      :resized -> main_menu()
      nil -> quit_laev()
      {:now_playing, {ctx, stream}} -> post_play_menu(ctx, stream)
      {:up_next, entry} -> play_next_episode(entry)
      {:resume_last, entry} -> continue_entry(entry)
      {:continue, _} -> continue()
      {:watching, _} -> watching_menu()
      {:featured, _} -> featured()
      {:saved, _} -> saved_menu()
      {:calendar, _} -> calendar()
      {:search, _} -> menu_search()
      {:completed, _} -> completed_menu()
      {:stats, _} ->
        stats()
        main_menu()

      {:settings, _} -> settings_menu()
    end
  end

  # ── settings (interactive toggles) ────────────────────────────────
  # Arrow through the settings, Enter toggles/cycles (or prompts, for text
  # values). Every change is written to the config file immediately and
  # takes effect for the rest of the session.

  # Grouped under the same faint dividers the Watchlist uses, so what a setting
  # belongs to is readable at a glance instead of from its position in one long
  # list. No glyph on the rows: the old mix of one-cell symbols and two-cell
  # emoji started every other label a column off, and two labels leaned on the
  # row above them ("…at this resolution") — each row stands alone now, at the
  # same column, with its value aligned beside it.
  @settings [
    {:divider, "playback"},
    {"LAEV_AUTO_SOURCE", "Auto-pick the best source", {:cycle, ["on", "off"]}},
    {"LAEV_MAX_RESOLUTION", "Resolution ceiling for auto-pick", {:cycle, ["1080p", "4K", "720p", "any"]}},
    {"LAEV_STRICT_RESOLUTION", "Only list sources within the ceiling", {:cycle, ["off", "on"]}},
    {"LAEV_AUTOPLAY", "Autoplay the next episode", {:cycle, ["off", "on"]}},
    {"LAEV_SKIP", "Skip intros & credits", {:cycle, ["ask", "auto", "off"]}},
    {:divider, "language"},
    {"LAEV_LANG", "Audio language", {:pick, :language}},
    {"LAEV_SUBS", "Subtitle language", {:pick, :subtitles}},
    {:divider, "appearance"},
    {"LAEV_POSTERS", "Poster previews", {:cycle, ["auto", "ascii", "ascii-bg", "off"]}},
    {:divider, "player & files"},
    {"LAEV_PLAYER", "Player", {:cycle, ["mpv", "vlc"]}},
    {"LAEV_DOWNLOAD_DIR", "Download folder", :text},
    {"LAEV_MPV_ARGS", "Extra mpv arguments", :text}
  ]

  defp settings_menu(selected \\ 1) do
    clear_screen()

    sync_status = if Laev.Sync.enabled?(), do: "on", else: "local only"

    items =
      Enum.map(@settings, fn
        {:divider, _name} = divider -> divider
        {key, label, kind} -> {:setting, key, label, kind}
      end) ++
        [
          {:divider, "accounts"},
          {:sync, nil, "Cross-device sync  [#{sync_status}]", nil},
          {:integrations, nil, "Integrations — TMDB account · MyAnimeList · more", nil},
          {:keys, nil, "Core keys — rerun the setup wizard (RD / TorBox / TMDB)", nil}
        ]

    case pick(items, &describe_setting/1, "enter toggles or edits · esc goes back", nil, selected) do
      nil ->
        main_menu()

      # A divider is scenery here like it is on the Watchlist: any key aimed at
      # it leaves the list as it was.
      {:divider, _} = item ->
        settings_menu(Enum.find_index(items, &(&1 == item)) || 0)

      {:sync, _, _, _} = item ->
        sync_menu()
        settings_menu(Enum.find_index(items, &(&1 == item)) || 0)

      {:integrations, _, _, _} = item ->
        integrations_menu()
        settings_menu(Enum.find_index(items, &(&1 == item)) || 0)

      {:keys, _, _, _} = item ->
        setup()
        settings_menu(Enum.find_index(items, &(&1 == item)) || 0)

      {:setting, key, label, kind} = item ->
        change_setting(key, label, kind)
        settings_menu(Enum.find_index(items, &(&1 == item)) || 0)
    end
  end

  # ── integrations (optional API keys & services) ──────────────────

  # Text-key providers: {id, label, blurb, [{ENV_KEY, prompt}]}. MAL is
  # special (OAuth) and handled on its own.
  @integrations [
    {:tmdb, "⭐ TMDB account", "rate episodes and films you watch"},
    {:mal, "🌸 MyAnimeList", "anime scrobbling, ratings & page links"},
    {:opensubs, "💬 OpenSubtitles", "external subtitles fallback",
     [
       {"OPENSUBTITLES_API_KEY", "API key"},
       {"OPENSUBTITLES_USERNAME", "username (for downloads)"},
       {"OPENSUBTITLES_PASSWORD", "password (for downloads)"}
     ]},
    {:jimaku, "🇯🇵 Jimaku", "anime subtitles", [{"JIMAKU_API_KEY", "API key"}]},
    {:jackett, "🔎 Jackett / Prowlarr", "extra torrent indexers",
     [
       {"JACKETT_URL", "URL (e.g. http://localhost:9117)"},
       {"JACKETT_API_KEY", "API key"},
       {"JACKETT_INDEXER", "indexer id (optional; blank = all)"}
     ]}
  ]

  defp integrations_menu(selected \\ 0) do
    clear_screen()

    case pick(@integrations, &describe_integration/1, "configure an integration · esc goes back", nil, selected) do
      nil ->
        :ok

      {:tmdb, _, _} = item ->
        tmdb_integration_menu()
        integrations_menu(Enum.find_index(@integrations, &(&1 == item)) || 0)

      {:mal, _, _} = item ->
        mal_integration_menu()
        integrations_menu(Enum.find_index(@integrations, &(&1 == item)) || 0)

      {_id, _label, _blurb, keys} = item ->
        configure_keys(keys)
        integrations_menu(Enum.find_index(@integrations, &(&1 == item)) || 0)
    end
  end

  defp describe_integration({:tmdb, label, blurb}) do
    status =
      cond do
        not Tmdb.configured?() -> "needs TMDB_API_KEY"
        Tmdb.account?() -> "linked ✓"
        true -> "not linked"
      end

    "#{String.pad_trailing(label, 20)} #{String.pad_trailing(blurb, 40)} [#{status}]"
  end

  defp describe_integration({:mal, label, blurb}) do
    status =
      cond do
        not Laev.MAL.configured?() -> "needs MAL_CLIENT_ID"
        Laev.MAL.authenticated?() -> "linked ✓"
        true -> "not linked"
      end

    "#{String.pad_trailing(label, 20)} #{String.pad_trailing(blurb, 40)} [#{status}]"
  end

  defp describe_integration({_id, label, blurb, keys}) do
    set = Enum.count(keys, fn {k, _} -> configured_key?(k) end)
    status = if set > 0, do: "#{set}/#{length(keys)} set", else: "not set"
    "#{String.pad_trailing(label, 20)} #{String.pad_trailing(blurb, 40)} [#{status}]"
  end

  defp configured_key?(env_key) do
    app_key = Map.fetch!(Config.keys(), env_key)
    Laev.Scope.get(app_key) not in [nil, ""]
  end

  # Prompt for each key in turn (current value shown masked, enter keeps),
  # writing straight to the config file — no hand-editing needed.
  defp configure_keys(keys) do
    for {env_key, prompt} <- keys do
      current = Application.get_env(:laev, Map.fetch!(Config.keys(), env_key))
      hint = if current in [nil, ""], do: "", else: " [#{mask(current)}]"

      case IO.gets("  #{prompt}#{hint} — enter to keep, or type a value: ") do
        line when is_binary(line) ->
          case String.trim(line) do
            "" -> :ok
            value -> save_setting(env_key, value)
          end

        _ ->
          :ok
      end
    end

    IO.puts(:stderr, IO.ANSI.format([:green, "  ✓ saved\n", :reset]))
  end

  # Logging in lives here as well as in `laev tmdb login`, because nobody reads
  # --help to find out a feature exists: the menu rows that need it say so, and
  # this is where they point.
  defp tmdb_integration_menu do
    clear_screen()
    IO.puts(:stderr, IO.ANSI.format(["\n  ⭐ ", :bright, "TMDB account", :reset, "\n"]))

    actions =
      cond do
        not Tmdb.configured?() ->
          IO.puts(:stderr, "  TMDB_API_KEY isn't set — laev needs it for everything, not just ratings.\n")
          []

        Tmdb.account?() ->
          IO.puts(:stderr, "  Linked#{if name = Tmdb.account_name(), do: " as #{name}"}. " <>
            "Rate episodes and films from the Now Playing menu.\n")

          [
            {:import, "↓ import my ratings as watched"},
            {:logout, "unlink this TMDB account"}
          ]

        true ->
          IO.puts(:stderr, "  Not linked. Linking lets you rate episodes and whole series — one\n" <>
            "  browser approval, using the API key laev already has.\n")

          [{:login, "log in (opens browser)"}]
      end

    case pick(actions ++ [{:back, "← back"}], &elem(&1, 1), "enter selects · esc goes back") do
      {:login, _} ->
        menu_step(&run_tmdb_login/0)
        IO.gets("  press enter to continue… ")
        tmdb_integration_menu()

      {:import, _} ->
        menu_step(&run_tmdb_import/0)
        IO.gets("  press enter to continue… ")
        tmdb_integration_menu()

      {:logout, _} ->
        tmdb_account(["logout"])
        IO.gets("  press enter to continue… ")
        tmdb_integration_menu()

      _ ->
        :ok
    end
  end

  defp mal_integration_menu do
    clear_screen()

    IO.puts(:stderr, IO.ANSI.format(["\n  🌸 ", :bright, "MyAnimeList", :reset, "\n"]))

    actions =
      cond do
        not Laev.MAL.configured?() ->
          IO.puts(:stderr, "  Not configured. Set the app Client ID (create one at\n" <>
            "  https://myanimelist.net/apiconfig, redirect http://localhost:8723/callback):\n")
          [{:set_id, "set MAL_CLIENT_ID"}, {:set_secret, "set MAL_CLIENT_SECRET (optional)"}]

        Laev.MAL.authenticated?() ->
          IO.puts(:stderr, "  Linked as #{Laev.MAL.username() || "?"}.\n")
          [
            {:scrobble, "⇉ auto-scrobble progress  [#{if Config.mal_scrobble?(), do: "on", else: "off"}]"},
            {:import, "⇣ import your list — mark watched anime, fix the stats"},
            {:logout, "unlink MyAnimeList"},
            {:set_id, "change MAL_CLIENT_ID"}
          ]

        true ->
          IO.puts(:stderr, "  Client ID is set but not linked.\n")
          [{:login, "log in (opens browser)"}, {:set_id, "change MAL_CLIENT_ID"}]
      end

    case pick(actions, &elem(&1, 1), "enter selects · esc goes back") do
      nil ->
        :ok

      {:set_id, _} ->
        prompt_and_save("MAL_CLIENT_ID", "MAL Client ID")
        mal_integration_menu()

      {:set_secret, _} ->
        prompt_and_save("MAL_CLIENT_SECRET", "MAL Client Secret")
        mal_integration_menu()

      {:login, _} ->
        menu_step(&run_mal_login/0)
        mal_integration_menu()

      {:logout, _} ->
        Laev.MAL.logout()
        IO.puts(:stderr, "  unlinked.")
        mal_integration_menu()

      {:scrobble, _} ->
        save_setting("LAEV_MAL_SCROBBLE", if(Config.mal_scrobble?(), do: "off", else: "on"))
        mal_integration_menu()

      {:import, _} ->
        menu_step(&run_mal_import/0)
        IO.gets("\n  press enter to go back… ")
        mal_integration_menu()
    end
  end

  # ── cross-device sync ─────────────────────────────────────────────

  # The maintainer-hosted sync endpoint offered as the turnkey option. When
  # set, the "hosted" choice uses it and just asks the user for their token.
  # Asked of Laev.Sync rather than written down twice — the address has moved
  # once already, and a second copy of it is a second place to forget.
  defp hosted_sync_url, do: Laev.Sync.default_url()

  defp sync_menu do
    clear_screen()
    IO.puts(:stderr, IO.ANSI.format(["\n  🔄 ", :bright, "Cross-device sync", :reset, "\n"]))

    if Laev.Sync.enabled?(),
      do: sync_active_menu(),
      else: sync_chooser_menu()
  end

  # Sync is off — offer the three storage tiers, Local being the default.
  defp sync_chooser_menu do
    IO.puts(:stderr, "  Where should your watch data live?")

    IO.puts(
      :stderr,
      IO.ANSI.format([
        :faint,
        "  Saved titles, history, resume points & watched flags. Never your keys.\n",
        :reset
      ])
    )

    options = [
      {:local, "📁 Local only — keep everything on this machine  (default)"},
      {:hosted, "☁  Laev hosted server — the maintainer's endpoint"},
      {:custom, "🖥  My own server — a URL I run (full control)"}
    ]

    case pick(options, &elem(&1, 1), "enter selects · esc goes back") do
      nil ->
        :ok

      {:local, _} ->
        IO.puts(:stderr, IO.ANSI.format([:green, "  ✓ already local-only — nothing leaves this machine.\n", :reset]))

      {:hosted, _} ->
        enable_hosted_sync()

      {:custom, _} ->
        enable_custom_sync()
    end
  end

  defp enable_hosted_sync do
    case hosted_sync_url() do
      url when is_binary(url) and url != "" ->
        save_setting("LAEV_SYNC_URL", url)
        IO.puts(:stderr, "  Using the hosted server at #{url}.\n")
        configure_sync_token()
        run_sync_now()
        sync_menu()

      _ ->
        IO.puts(
          :stderr,
          IO.ANSI.format([
            :yellow,
            "  The hosted server isn't available yet.\n",
            :reset,
            "  Use “My own server” to point laev at a box you run.\n"
          ])
        )
    end
  end

  defp enable_custom_sync do
    prompt_and_save("LAEV_SYNC_URL", "endpoint URL (e.g. https://myserver.example/laev)")

    if Laev.Sync.url() do
      configure_sync_token()
      run_sync_now()
    end

    sync_menu()
  end

  # Ask for the sync token, but never leave a fresh device stuck with nothing
  # to paste: offer a value (the one already configured, or a freshly generated
  # one) that the user can accept with a single enter, or override by pasting a
  # token they already use on another device.
  defp configure_sync_token do
    {suggested, source} =
      case Laev.Sync.laev_key() do
        nil -> {gen_sync_token(), :new}
        existing -> {existing, :current}
      end

    label =
      case source do
        :current -> "  Your current token (press enter to keep it):"
        :new -> "  Suggested new token (press enter to use it):"
      end

    IO.puts(:stderr, label)
    IO.puts(:stderr, IO.ANSI.format(["    ", :bright, suggested, :reset, "\n"]))

    IO.puts(
      :stderr,
      IO.ANSI.format([
        :faint,
        "  This token is your identity — the same token on another device shows\n" <>
          "  the same library. Keep it private.\n",
        :reset
      ])
    )

    chosen =
      case IO.gets("  Already have a token from another setup? paste it, or press enter: ") do
        line when is_binary(line) ->
          case String.trim(line) do
            "" -> suggested
            pasted -> pasted
          end

        _ ->
          suggested
      end

    save_setting("LAEV_SYNC_TOKEN", chosen)
  end

  # A laev key: `laev_<token>.<secret>`. The server auto-provisions any
  # well-formed laev_-prefixed token and only ever sees that first half; the
  # part after the dot stays on this machine and encrypts the API keys, so the
  # key is one string to paste but two secrets in effect.
  defp gen_sync_token, do: Laev.Setup.generate_key()

  # Sync is on — manage it.
  defp sync_active_menu do
    IO.puts(:stderr, "  Syncing to #{Laev.Sync.url()}")

    token_line =
      case Laev.Sync.laev_key() do
        nil -> "  laev key: (none)"
        t -> "  laev key: #{mask(t)}"
      end

    IO.puts(:stderr, IO.ANSI.format([:faint, token_line, :reset]))

    carried =
      if Laev.Sync.keys_enabled?(),
        do: "  Saved titles, history, resume points, watched flags — and your API keys, encrypted.\n",
        else: "  Saved titles, history, resume points & watched flags — not your keys.\n"

    IO.puts(:stderr, IO.ANSI.format([:faint, carried, :reset]))

    actions = [
      {:now, "↻ sync now — pull the latest from the server"},
      {:auto, "⚙ auto-sync — launch, each change, each episode, exit  [#{if Laev.Sync.auto?(), do: "on", else: "off"}]"},
      {:live, "⚡ live-save each change even with auto off  [#{if Laev.Sync.live?(), do: "on", else: "off"}]"},
      {:keys, "🔑 carry my API keys too, encrypted  [#{if Laev.Sync.keys_enabled?(), do: "on", else: "off"}]"},
      {:show, "👁  show my laev key (to set up another device)"},
      {:token, "paste a laev key (from another setup)"},
      {:reset, "⟳ reset key — generate a fresh one"},
      {:url, "change endpoint URL"},
      {:off, "turn off (go back to local-only)"}
    ]

    case pick(actions, &elem(&1, 1), "enter selects · esc goes back") do
      nil ->
        :ok

      {:auto, _} ->
        save_setting("LAEV_SYNC_AUTO", if(Laev.Sync.auto?(), do: "off", else: "on"))
        sync_menu()

      {:live, _} ->
        save_setting("LAEV_SYNC_LIVE", if(Laev.Sync.live?(), do: "off", else: "on"))
        sync_menu()

      {:keys, _} ->
        toggle_key_sync()
        sync_menu()

      {:show, _} ->
        show_sync_token()
        sync_menu()

      {:url, _} ->
        prompt_and_save("LAEV_SYNC_URL", "endpoint URL (e.g. https://myserver.example/laev)")
        sync_menu()

      {:token, _} ->
        prompt_and_save("LAEV_SYNC_TOKEN", "access token")
        run_sync_now()
        sync_menu()

      {:reset, _} ->
        reset_sync_token()
        sync_menu()

      {:now, _} ->
        run_sync_now()
        sync_menu()

      {:off, _} ->
        save_setting("LAEV_SYNC_URL", "")
        Laev.Scope.set(:sync_url, nil)
        IO.puts(:stderr, "  local-only.")
        sync_menu()
    end
  end

  # Replace the token with a freshly generated one — the escape hatch when
  # the saved token has the wrong shape for the server (e.g. an old kala_
  # token after the laev rename) or the user wants a new identity. Local
  # state is authoritative, so the next sync simply uploads everything under
  # the new token; other devices just need the new token pasted in.
  defp reset_sync_token do
    fresh = gen_sync_token()

    IO.puts(:stderr, "\n  Your new token (other devices will need it):")
    IO.puts(:stderr, IO.ANSI.format(["    ", :bright, fresh, :reset, "\n"]))

    IO.puts(
      :stderr,
      IO.ANSI.format([
        :faint,
        "  The old token stops mattering the moment this device syncs — your\n" <>
          "  library here is the source of truth and uploads under the new token.\n",
        :reset
      ])
    )

    case IO.gets("  replace the current token? [Y/n] ") do
      line when is_binary(line) ->
        if String.trim(String.downcase(line)) in ["", "y", "yes"] do
          save_setting("LAEV_SYNC_TOKEN", fresh)
          run_sync_now()
        else
          IO.puts(:stderr, "  kept the current token.\n")
        end

      _ ->
        IO.puts(:stderr, "  kept the current token.\n")
    end
  end

  # Opting the API keys into the bundle. Turning it on is a real change in what
  # the key is worth, so say so rather than flipping a silent switch; an older
  # key with no secret half can't encrypt anything, so offer to reissue.
  defp toggle_key_sync do
    cond do
      Laev.Sync.keys_enabled?() ->
        save_setting("LAEV_SYNC_KEYS", "off")

        IO.puts(
          :stderr,
          IO.ANSI.format([
            :faint,
            "\n  This device will stop sending its keys. Whatever is already stored\n" <>
              "  stays there for your other devices — \"reset key\" clears it.\n",
            :reset
          ])
        )

        IO.gets("  press enter to continue… ")

      is_nil(Laev.Sync.secret()) ->
        IO.puts(
          :stderr,
          IO.ANSI.format([
            :yellow,
            "\n  This laev key predates encrypted keys and has no secret half.\n",
            :reset,
            "  Use “reset key” to issue a new one, then turn this on.\n"
          ])
        )

        IO.gets("  press enter to continue… ")

      true ->
        IO.puts(:stderr, IO.ANSI.format(["\n  🔑 ", :bright, "Carry your API keys", :reset, "\n"]))

        IO.puts(
          :stderr,
          "  Your keys (debrid, TMDB, indexers — everything but your MyAnimeList\n" <>
            "  login) get encrypted with the half of your laev key that never leaves\n" <>
            "  this machine, so the server stores something it cannot read. A new\n" <>
            "  install that pastes the key is set up with no keys to re-enter.\n"
        )

        IO.puts(
          :stderr,
          IO.ANSI.format([
            :yellow,
            "  Your laev key then unlocks your debrid account — keep it like a password,\n" <>
              "  and note that losing it means the stored copy can't be opened again.\n",
            :reset
          ])
        )

        case IO.gets("  turn it on? [y/N] ") do
          line when is_binary(line) ->
            if String.trim(String.downcase(line)) in ["y", "yes"] do
              save_setting("LAEV_SYNC_KEYS", "on")
              run_sync_now()
            else
              IO.puts(:stderr, "  left off.\n")
            end

          _ ->
            :ok
        end
    end
  end

  # Print the full key + endpoint so it can be copied to another machine.
  defp show_sync_token do
    clear_screen()
    IO.puts(:stderr, IO.ANSI.format(["\n  🔑 ", :bright, "Your laev key", :reset, "\n"]))
    IO.puts(:stderr, "  Paste this into a new install (setup asks for it, or Settings →")
    IO.puts(:stderr, "  Cross-device sync) and that machine becomes a copy of this one.\n")
    IO.puts(:stderr, IO.ANSI.format(["  endpoint  ", :bright, Laev.Sync.url() || "(none)", :reset]))
    IO.puts(:stderr, IO.ANSI.format(["  laev key  ", :bright, Laev.Sync.laev_key() || "(none)", :reset]))

    if Laev.Sync.keys_enabled?() do
      IO.puts(
        :stderr,
        IO.ANSI.format([
          "\n  ",
          :yellow,
          "This key also unlocks your API keys — it is worth as much as the",
          :reset,
          "\n  ",
          :yellow,
          "debrid account behind it. Treat it like a password.",
          :reset
        ])
      )
    end

    IO.gets("\n  press enter to go back… ")
  end

  defp run_sync_now do
    IO.puts(:stderr, "  syncing…")

    case Laev.Sync.sync() do
      {:ok, summary} ->
        IO.puts(:stderr, IO.ANSI.format([:green, "  ✓ synced · #{Laev.Sync.url()}", :reset]))
        Enum.each(sync_summary_lines(summary), &IO.puts(:stderr, "  " <> &1))
        IO.puts(:stderr, "")

      {:error, {:http, 401, _}} ->
        IO.puts(
          :stderr,
          IO.ANSI.format([
            :yellow,
            "  ✗ the server rejected this token.\n",
            :reset,
            "  Check the endpoint URL, paste a token the server accepts, or use\n" <>
              "  “reset token” to generate a fresh one.\n"
          ])
        )

      {:error, reason} ->
        IO.puts(:stderr, IO.ANSI.format([:red, "  ✗ #{inspect(reason)}\n", :reset]))

      :disabled ->
        IO.puts(:stderr, "  no endpoint set.\n")
    end

    # The caller re-renders (and clears) the menu right after, so hold the
    # result on screen until the user acknowledges it.
    IO.gets("  press enter to continue… ")
  end

  # Interactive quit: with auto-sync on, push whatever this session changed
  # (a position mid-episode, post-play toggles) before the process dies —
  # the playback watcher dies with us and can't do it after.
  defp quit_laev do
    if Laev.Sync.auto?(), do: Laev.Sync.sync_quiet("exit")
    System.halt(0)
  end

  # Startup pull-merge-push, once per session, before the menu reads state.
  # Only when the user opted into auto-sync; otherwise sync is manual.
  defp maybe_startup_sync do
    if Laev.Sync.enabled?() and Laev.Sync.auto?() and not Process.get(:laev_synced, false) do
      Process.put(:laev_synced, true)
      Laev.Sync.sync_quiet("synced")
    end
  end

  # `laev sync` — one-shot sync from the CLI; `laev sync status` shows config.
  defp sync_cmd(["status" | _]) do
    if Laev.Sync.enabled?() do
      IO.puts("sync:  on  → #{Laev.Sync.url()}")
      IO.puts("token: #{if Laev.Sync.token(), do: "set", else: "none"}")
      IO.puts("auto:  #{if Laev.Sync.auto?(), do: "on (launch, each change, each episode, exit)", else: "off (manual — run `laev sync`)"}")
      IO.puts("live:  #{if Laev.Sync.live?(), do: "on (each change pushed as a delta)", else: "off"}")
    else
      IO.puts("sync:  local only (set LAEV_SYNC_URL to enable)")
    end
  end

  defp sync_cmd(_) do
    case Laev.Sync.sync() do
      {:ok, summary} ->
        IO.puts("synced · #{Laev.Sync.url()}")
        Enum.each(sync_summary_lines(summary), &IO.puts("  " <> &1))

      {:error, reason} ->
        die("sync failed: #{inspect(reason)}")

      :disabled ->
        die("sync is not configured — set LAEV_SYNC_URL (see: laev sync status)")
    end
  end

  # Human-readable per-collection lines: what's in your library and what
  # moved this sync (↓ pulled from server, ↑ pushed up).
  defp sync_summary_lines(summary) do
    labels = [
      watchlist: "saved",
      resume: "history",
      positions: "positions",
      tracks: "track prefs",
      played: "watch time",
      watched: "day log",
      ticks: "sessions",
      dated: "watch dates",
      holds: "on hold",
      anime: "anime list",
      seasons: "season counts"
    ]

    for {coll, label} <- labels do
      s = summary[coll] || %{pulled: 0, pushed: 0, total: 0, local: 0, server: 0}

      moved =
        [s.pulled > 0 && "↓#{s.pulled}", s.pushed > 0 && "↑#{s.pushed}"]
        |> Enum.filter(& &1)
        |> Enum.join(" ")

      moved = if moved == "", do: "up to date", else: moved

      "#{String.pad_trailing(label, 12)} #{String.pad_leading("#{s.total}", 4)} items  " <>
        "(local #{s.local} · server #{s.server})   #{moved}"
    end
  end

  defp prompt_and_save(env_key, label) do
    case IO.gets("  #{label}: ") do
      line when is_binary(line) ->
        case String.trim(line) do
          "" -> :ok
          value -> save_setting(env_key, value)
        end

      _ ->
        :ok
    end
  end

  defp describe_setting({:keys, _, label, _}), do: label
  defp describe_setting({:sync, _, label, _}), do: label
  defp describe_setting({:integrations, _, label, _}), do: label

  defp describe_setting({:divider, name}),
    do: faint("⌄ " <> name <> " " <> String.duplicate("─", max(36 - String.length(name), 4)))

  defp describe_setting({:setting, key, label, _kind}),
    do: "#{String.pad_trailing(label, 38)}[#{setting_value(key)}]"

  defp setting_value("LAEV_AUTO_SOURCE"), do: if(Config.auto_source?(), do: "on", else: "off")

  defp setting_value("LAEV_STRICT_RESOLUTION"), do: if(Config.strict_resolution?(), do: "on", else: "off")

  defp setting_value("LAEV_MAX_RESOLUTION") do
    case Config.max_resolution() do
      "2160p" -> "4K"
      nil -> "any"
      resolution -> resolution
    end
  end
  defp setting_value("LAEV_AUTOPLAY"), do: if(Config.autoplay?(), do: "on", else: "off")
  defp setting_value("LAEV_SKIP"), do: Config.skip()
  defp setting_value("LAEV_PLAYER"), do: Config.player()
  defp setting_value("LAEV_POSTERS"), do: Config.posters()
  defp setting_value("LAEV_LANG"), do: Config.language_name(Config.lang())
  defp setting_value("LAEV_SUBS"), do: Config.language_name(Config.subs_lang()) || "off"

  defp setting_value("LAEV_DOWNLOAD_DIR"),
    do: Laev.Scope.get(:download_dir) || Path.join(System.user_home!(), "Videos")

  defp setting_value("LAEV_MPV_ARGS"),
    do: Laev.Scope.get(:mpv_args) || "(none)"

  defp change_setting(key, _label, {:cycle, values}) do
    current = setting_value(key)
    index = Enum.find_index(values, &(&1 == current)) || 0
    next = Enum.at(values, rem(index + 1, length(values)))
    save_setting(key, next)
    note_setting(key, next)
  end

  # A language is picked from a list, not typed.
  #
  # It was typed, because a setting is a string and "en" is a short one — but
  # the codes are not guessable ("ja", not "jp"; "zh" for Mandarin), a wrong one
  # ranks nothing and says nothing about why, and `normalise_lang/1` exists
  # mostly to rescue what people typed instead. The list is the same table the
  # ranking reads, so a menu cannot offer a language laev would not recognise.
  defp change_setting(key, label, {:pick, kind}) do
    current = current_language(kind)
    options = language_options(kind)
    initial = Enum.find_index(options, fn {code, _label} -> code == current end)

    case pick(options, &elem(&1, 1), "#{label} · enter chooses · esc keeps #{setting_value(key)}", nil, initial) do
      nil -> :ok
      {code, _label} -> save_setting(key, code)
    end
  end

  defp change_setting(key, label, :text) do
    case IO.gets("  #{label} [#{setting_value(key)}] — new value (enter keeps): ") do
      :eof ->
        :ok

      line ->
        case String.trim(line) do
          "" -> :ok
          value -> save_setting(key, value)
        end
    end
  end

  defp current_language(:subtitles), do: Config.subs_lang() || "off"

  defp current_language(:language), do: Config.lang()

  # Subtitles can be turned off; audio is always some preference, and "off"
  # there would only mean "English" by another name.
  defp language_options(:subtitles) do
    [{"off", "Off — no subtitles"} | language_options(:language)]
  end

  defp language_options(:language) do
    Enum.map(Config.languages(), fn {code, name} -> {code, "#{name} (#{code})"} end)
  end

  # Switching player is the one toggle that changes what laev can do rather
  # than how it behaves, so it says so at the moment of switching — and says
  # whether the player is even installed, which is the other thing you would
  # rather learn here than when a film is ready to start.
  defp note_setting("LAEV_PLAYER", "vlc") do
    installed? = System.find_executable("vlc") || File.regular?("/Applications/VLC.app/Contents/MacOS/VLC")

    IO.puts(
      :stderr,
      IO.ANSI.format([
        :faint,
        "\n  VLC plays the same streams and laev still tracks your position, resumes,\n" <>
          "  and counts your stats — through VLC's web interface instead of a script.\n" <>
          "  Intro skipping and the stinger prompt are mpv scripts and won't be there.\n",
        :reset
      ])
    )

    cond do
      not installed? ->
        IO.puts(:stderr, IO.ANSI.format([:yellow, "  VLC isn't on your PATH yet — install it before playing.\n", :reset]))

      match?({:error, _}, Laev.Doctor.check_vlc_codecs()) ->
        # The trap every Linux VLC falls into: the player installs, opens a
        # window, and then refuses the file. Most debrid releases are h265
        # with TrueHD or AC3 audio, so this is not an edge case — it is every
        # film, and nothing about the error points at a missing package.
        {:error, detail} = Laev.Doctor.check_vlc_codecs()
        IO.puts(:stderr, IO.ANSI.format([:yellow, "  ", detail, "\n", :reset]))

      true ->
        :ok
    end

    IO.gets("  press enter to continue… ")
    :ok
  end

  defp note_setting(_key, _value), do: :ok

  defp save_setting(key, value) do
    write_config_keys([{key, value}])
    # Env vars beat the file, so a shell-exported key won't budge — put the
    # new value straight into the app env so the change applies either way.
    Application.put_env(:laev, Map.fetch!(Config.keys(), key), value)
  end

  # The smart first row: if the most recent thing was an episode watched to
  # the end, offer its next episode; if it was left mid-way, offer to resume
  # it directly. Falls back to nothing (the plain menu) otherwise.
  # Shows with a season or two behind them and no finish line. Hidden when there
  # are none, because an empty shelf is not worth a row — and the count is a
  # single directory read, which the home screen can afford.
  defp watching_row do
    # Shows and anime both: the page lists what you left in the middle, and which
    # site keeps the record is not something the count should care about.
    case watching_tally().behind do
      0 -> []
      n -> [{:watching, "≡ Watchlist — #{n} you're watching"}]
    end
  end






  defp watching_menu do
    clear_screen()

    case watching_rows(&IO.puts(:stderr, IO.ANSI.format([:faint, "  #{&1}", :reset]))) do
      [] ->
        nothing_here("Nothing half-watched — everything you've started is marked finished.")

      titles ->
        header = fn rows ->
          "≡ watchlist — #{Enum.count(rows, &(is_map(&1) and section_of(&1) == :behind))} to watch, " <>
            "the rest caught up or on hold"
        end

        case pick_with_save(titles, header) do
          nil ->
            back()

          title when is_map(title) ->
            # Registered before playing, like every other list: a dead end in
            # the source search comes back here, rather than closing laev —
            # which is what "no playable source found" did from this page.
            screen(fn -> watching_menu() end)
            Laev.Nav.mark_list("Watchlist", fn -> watching_menu() end)
            play_title(title)

          other ->
            other
        end
    end
  end


































  # mpv is detached, so it outlives the page that started it. When it is
  # still up, the way back in goes first: that page is where you rate it,
  # switch source, or line up the next episode.
  defp now_playing_item do
    case Laev.NowPlaying.current() do
      nil -> []
      playing -> [{:now_playing, playing}]
    end
  end

  defp up_next_item do
    case Laev.Resume.all() do
      [entry | _] ->
        ctx = entry_ctx(entry)

        cond do
          # A show marked watched has no next episode to offer. Without this the
          # menu adds one to the last episode and hopes — and the click then has
          # to tell you it doesn't exist, which is a worse way to find out.
          Laev.Position.finished?(%{ctx | season: nil, episode: nil}) ->
            []

          Laev.Position.finished?(ctx) and is_integer(entry["episode"]) ->
            if more_episodes?(entry), do: [{:up_next, %{entry | "episode" => entry["episode"] + 1}}], else: []

          Laev.Position.resume_at(ctx) != nil ->
            [{:resume_last, entry}]

          true ->
            []
        end

      _ ->
        []
    end
  end

  # Is there an episode after the one just finished?
  #
  # The series mark alone wasn't enough: it is written when the post-play menu
  # draws, which happens as the last episode *starts*, long before it is
  # finished — so watching a finale and quitting left nothing marked and the
  # menu went back to adding one and hoping. This reads what laev learned about
  # the season the last time it looked, and a season it has never looked at
  # stays optimistic rather than hiding a row that probably exists.
  # Anime answers for itself: the list says how many episodes it has, so the row
  # that used to add one and hope can simply know. (This is the check that was
  # offering episode 8 of a seven-episode show.)
  defp more_episodes?(%{"mal_id" => mal_id, "episode" => episode}) when is_integer(mal_id) and is_integer(episode) do
    case Laev.Anime.episodes(mal_id) do
      nil -> true
      total -> episode + 1 <= total
    end
  end

  defp more_episodes?(%{"tmdb_id" => tmdb_id, "season" => season, "episode" => episode}) do
    case Laev.Seasons.aired(tmdb_id, season) do
      nil -> true
      aired -> episode + 1 <= aired
    end
  end

  defp more_episodes?(_entry), do: true

  defp menu_label({:now_playing, {ctx, _stream}}),
    do: "▶ Now Playing — #{playing_desc(ctx)} · still open in mpv"

  defp menu_label({:up_next, entry}),
    do: "⚡ Up Next — #{entry["title"]}#{entry_ep(entry)}"

  defp menu_label({:resume_last, entry}) do
    at =
      case Laev.Position.resume_at(entry_ctx(entry)) do
        nil -> ""
        time -> " · at #{time}"
      end

    "▶ Resume — #{entry["title"]}#{entry_ep(entry)}#{at}"
  end

  defp menu_label({_action, label}) when is_binary(label), do: label

  defp entry_ep(entry) do
    cond do
      entry["season"] && entry["episode"] -> " S#{pad2(entry["season"])}E#{pad2(entry["episode"])}"
      entry["episode"] -> " · Ep #{entry["episode"]}"
      true -> ""
    end
  end

  # ── calendar (release dates for the watchlist) ────────────────────

  defp calendar do
    unless Tmdb.configured?() do
      die("the calendar needs TMDB_API_KEY — run: laev setup")
    end

    if Laev.Watchlist.count() == 0 do
      IO.puts(:stderr, "\n  the calendar shows what you have saved — press ctrl-s on a title first")
      if tty?(), do: main_menu(), else: System.halt(0)
    end

    IO.puts(:stderr, "checking release schedules…")
    events = Laev.Calendar.events()
    calendar_screen(events, 0)
  end

  defp calendar_screen(events, initial) do
    clear_screen()
    print_month_grid(events)

    if events == [] do
      IO.puts(:stderr, "  nothing scheduled in the next weeks for your pinned titles\n")
      if tty?(), do: main_menu(), else: System.halt(0)
    else
      result =
        pick(
          events,
          &describe_event/1,
          "⧉ enter watches · ctrl-r refreshes · ctrl-o info · esc backs out",
          nil,
          initial,
          ["ctrl-r", "ctrl-o"],
          :abort
        )

      case result do
        :resized ->
          calendar_screen(events, initial)

        nil ->
          main_menu()

        {"ctrl-o", event} ->
          open_media_page(event["type"], event["tmdb_id"], event["title"])
          calendar_screen(events, Enum.find_index(events, &(&1 == event)) || 0)

        {"ctrl-r", _} ->
          File.rm_rf(Path.join(System.tmp_dir!(), "laev-calendar"))
          IO.puts(:stderr, "refreshing schedules…")
          calendar_screen(Laev.Calendar.events(), 0)

        {nil, event} ->
          screen(fn -> calendar_screen(events, Enum.find_index(events, &(&1 == event)) || 0) end)
          open_event(events, event)
      end
    end
  end

  defp open_event(events, %{"date" => nil} = event) do
    # "waiting" entries: no date, but enter still drops into the watch flow
    # (a leaked WEB or a good source may exist before the official date).
    _ = events
    play_title(%{type: event["type"], id: event["tmdb_id"], title: event["title"], year: nil})
  end

  defp open_event(events, event) do
    date = Date.from_iso8601!(event["date"])

    if Date.compare(date, Date.utc_today()) == :gt do
      IO.puts(:stderr, "  not out yet — #{event["date"]}#{days_until(event["date"])}")
      Process.sleep(1200)
      calendar_screen(events, Enum.find_index(events, &(&1 == event)) || 0)
    else
      case event["kind"] do
        "episode" ->
          entry = %{
            "type" => "tv",
            "tmdb_id" => event["tmdb_id"],
            "title" => event["title"],
            "season" => event["season"],
            "episode" => event["episode"],
            "anime" => event["anime"] || false,
            "search_title" => event["search_title"]
          }

          play_entry(entry, rd_opts(event["season"], event["episode"]))

        _movie_release ->
          play_title(%{type: "movie", id: event["tmdb_id"], title: event["title"], year: nil})
      end
    end
  end

  # Responsive: a wall-calendar with event titles inside the day cells when
  # the terminal is wide enough; the compact grid + agenda otherwise.
  defp print_month_grid(events) do
    {_rows, cols} = tty_size()
    if cols >= 120, do: print_big_grid(events, cols), else: print_small_grid(events)
  end

  defp print_big_grid(events, cols) do
    today = Date.utc_today()
    cell = min(26, div(cols - 9, 7))

    by_day =
      events
      |> Enum.reject(&is_nil(&1["date"]))
      |> Enum.map(&{Date.from_iso8601!(&1["date"]), &1})
      |> Enum.filter(fn {d, _} -> d.month == today.month and d.year == today.year end)
      |> Enum.group_by(fn {d, _} -> d.day end, fn {d, ev} ->
        {short_event(ev), Date.compare(d, today) != :gt}
      end)

    first = Date.beginning_of_month(today)
    offset = Date.day_of_week(first) - 1

    weeks =
      (List.duplicate(nil, offset) ++ Enum.to_list(1..Date.days_in_month(today)))
      |> Enum.chunk_every(7, 7, List.duplicate(nil, 6))

    month_name = Elixir.Calendar.strftime(today, "%B %Y")
    width = cell * 7 + 6
    IO.puts(:stderr, IO.ANSI.format(["\n", :bright, String.pad_leading(month_name, div(width + String.length(month_name), 2)), :reset]))

    IO.puts(
      :stderr,
      IO.ANSI.format([
        :faint,
        Enum.map_join(~w(Mon Tue Wed Thu Fri Sat Sun), " ", &String.pad_trailing(&1, cell)),
        :reset
      ])
    )

    sep = IO.ANSI.format([:faint, String.duplicate("─", width), :reset]) |> IO.iodata_to_binary()

    # Uniform slot height for every week — the busiest day sets it (cap 3),
    # empty weeks still get the same padding so the grid rows line up.
    height =
      by_day
      |> Map.values()
      |> Enum.map(&length/1)
      |> Enum.max(fn -> 1 end)
      |> min(3)
      |> max(1)

    for week <- weeks do
      IO.puts(:stderr, sep)

      day_line =
        Enum.map_join(week, " ", fn
          nil ->
            String.duplicate(" ", cell)

          day ->
            text = String.pad_trailing(String.pad_leading("#{day}", 2), cell)

            cond do
              day == today.day ->
                IO.iodata_to_binary(IO.ANSI.format_fragment([:inverse, text, :inverse_off]))

              Map.has_key?(by_day, day) ->
                IO.iodata_to_binary(IO.ANSI.format_fragment([:yellow, :bright, text, :reset]))

              true ->
                IO.iodata_to_binary(IO.ANSI.format_fragment([:faint, text, :reset]))
            end
        end)

      IO.puts(:stderr, day_line)

      for i <- 0..(height - 1)//1 do
        line =
          Enum.map_join(week, " ", fn day ->
            today? = day == today.day

            case day && Enum.at(Map.get(by_day, day, []), i) do
              nil ->
                blank = String.duplicate(" ", cell)

                if today?,
                  do: IO.iodata_to_binary(IO.ANSI.format_fragment([:inverse, blank, :inverse_off])),
                  else: blank

              {label, out?} ->
                text = String.pad_trailing(truncate("· " <> label, cell - 1), cell)
                color = if out?, do: :green, else: :yellow
                style = if today?, do: [:inverse, color], else: [color]
                IO.iodata_to_binary(IO.ANSI.format_fragment(style ++ [text, :reset, :inverse_off]))
            end
          end)

        IO.puts(:stderr, line)
      end
    end

    IO.puts(:stderr, sep <> "\n")
  end

  defp short_event(ev) do
    case ev["kind"] do
      "episode" ->
        se = if ev["season"], do: "S#{ev["season"]}E#{ev["episode"]}", else: "E#{ev["episode"]}"
        "#{ev["title"]} #{se}"

      "digital" ->
        "#{ev["title"]} · digital"

      _ ->
        "#{ev["title"]} · theater"
    end
  end

  # The current month as a grid: today reversed, drop days in marquee gold.
  defp print_small_grid(events) do
    today = Date.utc_today()

    drop_days =
      events
      |> Enum.reject(&is_nil(&1["date"]))
      |> Enum.map(&Date.from_iso8601!(&1["date"]))
      |> Enum.filter(&(&1.month == today.month and &1.year == today.year))
      |> MapSet.new(& &1.day)

    month_name = Elixir.Calendar.strftime(today, "%B %Y")
    first = Date.beginning_of_month(today)
    offset = Date.day_of_week(first) - 1

    cells =
      List.duplicate("  ", offset) ++
        for day <- 1..Date.days_in_month(today) do
          text = String.pad_leading("#{day}", 2)

          cond do
            day == today.day ->
              IO.ANSI.format_fragment([:inverse, text, :inverse_off]) |> IO.iodata_to_binary()

            MapSet.member?(drop_days, day) ->
              IO.ANSI.format_fragment([:yellow, :bright, text, :reset]) |> IO.iodata_to_binary()

            true ->
              IO.ANSI.format_fragment([:faint, text, :reset]) |> IO.iodata_to_binary()
          end
        end

    IO.puts(:stderr, IO.ANSI.format(["\n  ", :bright, String.pad_leading(month_name, 14), :reset]))
    IO.puts(:stderr, IO.ANSI.format([:faint, "  Mo Tu We Th Fr Sa Su", :reset]))

    cells
    |> Enum.chunk_every(7)
    |> Enum.each(fn week -> IO.puts(:stderr, "  " <> Enum.join(week, " ")) end)

    IO.puts(:stderr, "")
  end

  # Agenda rows carry the weekday and a color-coded status (needs --ansi):
  #   Thu Sep 03 · Silo S03E10 · tomorrow      (yellow countdown)
  #   Sun Aug 30 · Lanterns S01E03 · out ▶     (green — watchable now)
  #   waiting    · Mutiny — digital TBA        (faint)
  defp describe_event(%{"date" => nil} = event) do
    IO.iodata_to_binary(IO.ANSI.format([:faint, "waiting    · #{event["label"]}", :reset]))
  end

  defp describe_event(event) do
    date = Date.from_iso8601!(event["date"])
    day = Elixir.Calendar.strftime(date, "%a %b %d")

    line =
      case Date.compare(date, Date.utc_today()) do
        :gt -> [day, " · ", event["label"], :yellow, days_until(event["date"]), :reset]
        :eq -> [day, " · ", event["label"], :green, :bright, " · today!", :reset]
        :lt -> [day, " · ", event["label"], :green, " · out ▶", :reset]
      end

    IO.iodata_to_binary(IO.ANSI.format(line))
  end

  defp calendar_row do
    case length(Laev.Calendar.cached_events()) do
      0 -> "⧉ Calendar — when your saved titles drop"
      1 -> "⧉ Calendar — 1 drop this week"
      n -> "⧉ Calendar — #{n} drops this week"
    end
  rescue
    _ -> "⧉ Calendar — when your saved titles drop"
  end

  # How many are still to watch — the number you actually want off a shelf of
  # things you mean to get to. A count of everything saved only goes up.
  defp saved_row do
    entries = Laev.Watchlist.all()

    case {length(entries), Enum.count(entries, &(not watched_entry?(&1)))} do
      {0, _} -> "◴ Saved — empty (ctrl-s on any title saves it)"
      {n, 0} -> "◴ Saved — #{n} saved · all watched"
      {_, left} -> "◴ Saved — #{left} left"
    end
  end

  # In-progress first (most recent), then fresh pins, watched movies last.
  # A hundred rows a page.
  #
  # The whole record is seventeen hundred titles and still growing; a list that
  # long is not a list, it is a wall, and most visits only want the top of it.
  @completed_page 100

  defp completed_row do
    case Laev.Shelf.completed_count() do
      0 -> []
      n -> {:completed, "✓ Completed — #{n} you've finished"}
    end
  end

  # Everything watched, newest first: what the Watchlist is the other half of.
  #
  # Ordered by when it was watched rather than by name, because the question
  # this page answers is "what was I watching around then" — you scroll back
  # through a run of films and recognise the week. A sync stamps every mark
  # with today, so the dates come from laev's own history and from MyAnimeList
  # where it knows better; the rest sit after them, undated rather than
  # pretending.
  defp completed_menu(shown \\ @completed_page, initial \\ 0) do
    clear_screen()
    rows = Laev.Shelf.completed()

    if rows == [] do
      IO.puts(:stderr, "\n  nothing finished yet — this fills up as you watch")
      main_menu()
    else
      page = Enum.take(rows, shown)
      items = if length(rows) > shown, do: page ++ [:more], else: page

      header =
        "✓ completed · #{length(page)} of #{length(rows)} · newest first · " <>
          "enter watches again · ctrl-o info · esc"

      case pick(items, &completed_label/1, header, &completed_poster/1, initial, ["ctrl-o"]) do
        nil ->
          main_menu()

        # Land on the first row that was not there a moment ago.
        {nil, :more} ->
          completed_menu(shown + @completed_page, shown)

        {"ctrl-o", :more} ->
          completed_menu(shown, initial)

        {"ctrl-o", row} ->
          open_completed(row)
          completed_menu(shown, Enum.find_index(items, &(&1 == row)) || 0)

        # Plain enter, written out: with keys to expect, `pick/7` hands back
        # `{key, item}`, and `watch_again/1` takes a row. This clause read
        # `row ->` and gave it the tuple, which has no clause and took the app
        # down — the same way the anime entry picker did. There was a bare
        # `:more ->` beside it too, from before the shape changed, which could
        # not match a tuple and so could never run.
        {nil, row} ->
          watch_again(row)
      end
    end
  end

  defp completed_label(:more), do: "⋯ show #{@completed_page} more"

  defp completed_label(row) do
    "#{completed_mark(row.kind)} #{row.title}#{faint(completed_when(row))}"
  end

  defp completed_mark(:film), do: "🎬"
  defp completed_mark(:series), do: "📺"
  defp completed_mark(:anime), do: "🌸"

  # The date where one is known, and nothing where it isn't — a mark whose only
  # timestamp is the last sync is not a date anybody watched anything on.
  defp completed_when(%{dated?: true, at: at}) do
    case DateTime.from_unix(at) do
      {:ok, moment} -> " · #{DateTime.to_date(moment)}"
      _ -> ""
    end
  end

  defp completed_when(_row), do: ""

  defp completed_poster(:more), do: nil

  defp completed_poster(%{type: "mal"}), do: nil

  defp completed_poster(%{type: type, id: id}) do
    case Laev.Cards.get(type, id) do
      %{} = card -> entry_preview(%{"title" => card[:title]}, card[:poster])
      _ -> nil
    end
  end

  defp open_completed(%{kind: :anime, mal_id: mal_id, title: title}),
    do: browse(entry_page_url(%{mal_id: mal_id, title: title}))

  defp open_completed(%{type: type, id: id, title: title}), do: open_media_page(type, id, title)

  # Anime is marked by MyAnimeList entry, and playing needs the TMDB show the
  # entry belongs to; without one there is nothing here to play, so it opens
  # the page instead of failing.
  defp watch_again(%{kind: :anime, mal_id: mal_id, title: title} = row) do
    case Laev.AnimeMap.tmdb(mal_id) do
      {"tv", tmdb_id, _season} when is_integer(tmdb_id) ->
        play_title(%{type: "tv", id: tmdb_id, title: title})

      _ ->
        open_completed(row)
        completed_menu()
    end
  end

  defp watch_again(%{type: type, id: id, title: title}),
    do: play_title(%{type: type, id: id, title: title})

  defp saved_menu(initial \\ 0) do
    clear_screen()
    entries = Laev.Watchlist.all() |> Enum.sort_by(&watchlist_rank/1)

    if entries == [] do
      IO.puts(:stderr, "\n  nothing saved yet — hover any title anywhere and press ctrl-s to save it")
      main_menu()
    else
      result =
        pick(
          entries,
          &describe_saved/1,
          "◴ saved · enter watches · ctrl-w watched · ctrl-d removes · ctrl-o info",
          &entry_preview(&1, &1["poster"]),
          initial,
          ["ctrl-d", "ctrl-w", "ctrl-o"]
        )

      case result do
        nil ->
          main_menu()

        {"ctrl-w", %{"type" => type} = entry} when type in ["franchise", "collection"] ->
          # A pinned list isn't something you finish.
          saved_menu(Enum.find_index(entries, &(&1 == entry)) || 0)

        {"ctrl-w", entry} ->
          ctx = entry_title_ctx(entry)
          Laev.Position.set_watched(ctx, not Laev.Position.finished?(ctx))
          Laev.Sync.live_push()
          saved_menu(Enum.find_index(entries, &(&1 == entry)) || 0)

        {"ctrl-o", %{"type" => type} = entry} when type in ["franchise", "collection"] ->
          saved_menu(Enum.find_index(entries, &(&1 == entry)) || 0)

        {"ctrl-o", entry} ->
          open_media_page(entry["type"], entry["tmdb_id"], entry["title"])
          saved_menu(Enum.find_index(entries, &(&1 == entry)) || 0)

        {"ctrl-d", entry} ->
          Laev.Watchlist.remove(entry["type"], entry["tmdb_id"])
          Laev.Sync.live_push()
          index = Enum.find_index(entries, &(&1 == entry)) || 1
          saved_menu(max(index - 1, 0))

        {nil, %{"type" => type} = entry} when type in ["franchise", "collection"] ->
          index = Enum.find_index(entries, &(&1 == entry)) || 0
          open_pinned_franchise(entry, fn -> saved_menu(index) end)

        {nil, entry} ->
          index = Enum.find_index(entries, &(&1 == entry)) || 0
          screen(fn -> saved_menu(index) end)
          # And the player's menu offers it back, so watching one of twenty
          # saved titles does not mean finding the other nineteen again.
          Laev.Nav.mark_list("Saved", fn -> saved_menu(index) end)

          play_title(%{
            type: entry["type"],
            id: entry["tmdb_id"],
            title: entry["title"],
            year: entry["year"]
          })
      end
    end
  end

  defp watchlist_rank(entry) do
    resume = Laev.Resume.get(entry["type"], entry["tmdb_id"])

    cond do
      watched_entry?(entry) -> {2, 0}
      resume -> {0, -(resume["updated_at"] || 0)}
      true -> {1, -(entry["added_at"] || 0)}
    end
  end

  # Watched at title level — a film played through, or anything ctrl-w marked.
  # Not per-episode: a series with one watched episode is still in progress.
  defp watched_entry?(entry), do: Laev.Position.finished?(entry_title_ctx(entry))

  defp entry_title_ctx(entry) do
    %{type: entry["type"], tmdb_id: entry["tmdb_id"], season: nil, episode: nil}
  end

  # Reopen a pinned list: curated ones by name, TMDB's own by collection id.
  # A curated franchise that has since been renamed simply won't be found, so
  # say so rather than leaving a row that does nothing.
  defp open_pinned_franchise(entry, on_back) do
    franchise =
      case entry["type"] do
        "franchise" -> Laev.Franchises.by_name(entry["tmdb_id"])
        "collection" -> tmdb_collection(entry["tmdb_id"])
      end

    case franchise do
      nil ->
        IO.puts(:stderr, IO.ANSI.format([:yellow, "\n  that list isn't available any more.\n", :reset]))
        IO.gets("  press enter to go back… ")
        on_back.()

      franchise ->
        case franchise_screen(franchise, on_back) do
          title when is_map(title) ->
            screen(fn -> open_pinned_franchise(entry, on_back) end)
            play_title(title)
          other -> other
        end
    end
  end

  defp describe_saved(%{"type" => type} = entry) when type in ["franchise", "collection"] do
    IO.ANSI.format([
      :bright,
      "🎬 #{entry["title"]}",
      :reset,
      :faint,
      "  #{if type == "franchise", do: "curated list", else: "the series"}",
      :reset
    ])
    |> IO.iodata_to_binary()
  end

  defp describe_saved(entry) do
    kind = if entry["type"] == "tv", do: "series", else: "movie"

    progress =
      case Laev.Resume.get(entry["type"], entry["tmdb_id"]) do
        nil ->
          ""

        resume ->
          at = Laev.Position.resume_at(entry_ctx(resume))
          entry_ep(resume) <> if(at, do: " · at #{at}", else: "")
      end

    text =
      "#{entry["title"]} (#{entry["year"] || "?"}) · #{kind}#{progress}" <>
        faint(seasons_watched(%{type: entry["type"], id: entry["tmdb_id"]})) <> entry_badge(entry)

    # Same treatment as search and Featured: watched sinks into the
    # background rather than sitting there in full white with a tick.
    if watched_entry?(entry),
      do: IO.iodata_to_binary(IO.ANSI.format_fragment([:faint, "✓ ", text, :reset])),
      else: text
  end

  defp play_next_episode(entry) do
    IO.puts(:stderr, "#{entry["title"]}#{entry_ep(entry)} — finding sources…")
    play_entry(entry, rd_opts(entry["season"], entry["episode"]))
  end

  # Version line under the greeting. Capped at 2s and silent on any failure
  # so the menu never waits on GitHub; the result is cached between launches.
  # Said at the top of the menu rather than at the end of a source search: a
  # lapsed subscription is the explanation for everything that would go wrong
  # next, and the best moment to learn it is before trying.
  defp print_subscription_status do
    case subscription_state() do
      {:expired, detail} ->
        IO.puts(
          :stderr,
          IO.ANSI.format([:red, "  ✗ debrid subscription isn't active", :reset, :faint, " — #{detail}\n", :reset])
        )

      _ ->
        :ok
    end
  end

  # What is known, and if nothing is yet, two seconds of asking.
  #
  # `Laev.Account.warm/0` runs at boot, but it is a network call and the menu
  # does not wait for it — so on the launch that matters, the one where the
  # plan ran out overnight, there was nothing cached to say. Then the first
  # thing the user heard about it was a play where every release came back
  # unplayable, which reads as fifty broken releases rather than one expired
  # subscription.
  defp subscription_state do
    case Laev.Account.blocked() do
      {:expired, _detail} = expired ->
        expired

      _ ->
        task = Laev.Scope.async(fn -> Laev.Account.ensure() end)

        case Task.yield(task, 2_000) || Task.shutdown(task, :brutal_kill) do
          {:ok, status} -> status
          _ -> :unknown
        end
    end
  end

  defp print_update_status do
    task = Laev.Scope.async(fn -> Laev.UpdateCheck.status() end)

    case Task.yield(task, 2000) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:current, version}} ->
        IO.puts(:stderr, IO.ANSI.format([:faint, "  v#{version} — up to date\n", :reset]))

      # A build that is in front of every release: the local one, with whatever
      # is not pushed yet in it. Saying "up to date" here is how you come to
      # test yesterday's binary and wonder why the fix is not in it.
      {:ok, {:ahead, current, latest}} ->
        IO.puts(
          :stderr,
          IO.ANSI.format([
            :cyan,
            "  ✦ v#{current} — local build",
            :reset,
            :faint,
            ", ahead of v#{latest} on GitHub\n",
            :reset
          ])
        )

      {:ok, {:update, current, latest}} ->
        IO.puts(
          :stderr,
          IO.ANSI.format([
            :yellow,
            "  ⬆ v#{current} → v#{latest} available: ",
            :reset,
            "https://github.com/alexdont/laev/releases/latest\n"
          ])
        )

      _ ->
        :ok
    end
  end

  @weekdays ~w(Monday Tuesday Wednesday Thursday Friday Saturday Sunday)
  @adjectives ~w(beautiful lovely wonderful cozy splendid fine quiet)

  defp greeting do
    user = System.get_env("USER") || System.get_env("USERNAME") || "you"
    {date, {hour, minute, _}} = :calendar.local_time()

    hello =
      cond do
        hour < 5 -> "Good Night"
        hour < 12 -> "Good Morning"
        hour < 17 -> "Good Afternoon"
        hour < 22 -> "Good Evening"
        true -> "Good Night"
      end

    {h12, ampm} = if hour >= 12, do: {hour - 12, "PM"}, else: {hour, "AM"}
    h12 = if h12 == 0, do: 12, else: h12
    day = Enum.at(@weekdays, :calendar.day_of_the_week(date) - 1)

    IO.ANSI.format([
      "\n  🍿 ",
      :bright,
      hello,
      :reset,
      ", ",
      :bright,
      :cyan,
      user,
      :reset,
      ".\n     It's ",
      :yellow,
      "#{h12}:#{pad2(minute)} #{ampm}",
      :reset,
      " on a ",
      :magenta,
      Enum.random(@adjectives),
      :reset,
      " ",
      :green,
      day,
      :reset,
      "!\n"
    ])
  end

  # How many past searches to keep (and show).
  @search_history_max 100

  defp menu_search do
    if System.find_executable("fzf"), do: menu_search_fzf(), else: menu_search_plain()
  end

  defp menu_search_plain do
    case IO.gets("search for: ") do
      :eof ->
        back()

      line ->
        case String.trim(line) do
          "" -> back()
          query -> watch([query])
        end
    end
  end

  # The search prompt, with the last searches listed under it, newest first.
  # Typing narrows the list; ↑↓ then walk what's left, each step highlighting a
  # row *and* putting it in the bar — so typing a few letters and pressing ↓
  # completes to the full title, which can still be edited before enter runs it
  # (a typo stays in the list: walk to it, fix it, and both versions are kept).
  # ↑ past the top clears the bar and restores the full list.
  #
  # The catch is that the bar is also fzf's filter, so filling it from the list
  # would re-filter by the full title and drop the sibling matches. Starting the
  # walk therefore turns the search off (`disable-search`), which freezes the
  # matches as they are and leaves the bar as a plain text field; editing the
  # bar, or ↑ back past the top, turns it on again. The alternatives are all
  # worse: search() keeps the list but strands the highlight, and re-syncing
  # the highlight with pos() races fzf's asynchronous search.
  defp menu_search_fzf do
    hist = search_history_path()
    prune_search_history(hist)

    header = "type to narrow · ↑↓ recalls (edit it, or enter to run it) · ctrl-d forgets · esc backs out"

    # fzf always parks its cursor on a row, so "nothing selected yet" is drawn
    # by hiding the pointer (--pointer=) and neutralising the current-line
    # colors: until ↓ is pressed the list is just a list. The pointer doubles
    # as the "is a walk in progress" flag — empty means not walking, so the
    # first ↓ takes the top row instead of stepping past it, and that holds
    # even if something was typed first. With nothing matching what was typed
    # there is nothing to walk to, so ↓ leaves the bar alone.
    down =
      ~s[test "$FZF_MATCH_COUNT" -gt 0 || exit; ] <>
        ~s[test -n "$FZF_POINTER" && echo "down+replace-query" ] <>
        ~s[|| echo "disable-search+replace-query+change-pointer(▌)"]

    up =
      ~s[test "$FZF_POS" -le 1 && echo "enable-search+clear-query+change-pointer()" ] <>
        ~s[|| echo "up+replace-query"]

    # Editing a recalled title has to start filtering again, but the walk edits
    # the bar too, so the two are told apart by what the bar holds: a walk step
    # leaves it exactly equal to the row it just took, while typing or deleting
    # makes it differ. Any such edit drops back to "nothing selected", with the
    # list narrowed to the new text, so the next ↓ walks those matches instead
    # of the frozen ones.
    change = ~s[test "$FZF_QUERY" = "$FZF_CURRENT_ITEM" || echo "enable-search+change-pointer()"]

    # No --history: laev owns this file, so ctrl-d can edit it in place (with
    # --history fzf rewrites the file from its own in-memory copy on exit and
    # silently resurrects whatever was deleted). The path reaches fzf's own
    # bind shell as an env var — the outer sh's positional args don't exist
    # there.
    fzf =
      ~s(fzf --print-query --tac --no-multi --reverse --height=~60% ) <>
        ~s(--pointer= --color=current-fg:-1,current-bg:-1,current-hl:-1 ) <>
        ~s(--prompt='search for: ' --header="$2" ) <>
        ~s[--bind 'down:transform:#{down}' ] <>
        ~s[--bind 'up:transform:#{up}' ] <>
        ~s[--bind 'change:transform:#{change}' ] <>
        ~s[--bind 'ctrl-d:execute-silent(grep -vxF -- {} "$LAEV_HIST" > "$LAEV_HIST.tmp"; ] <>
        ~s[mv "$LAEV_HIST.tmp" "$LAEV_HIST")+reload(cat "$LAEV_HIST")' ] <>
        ~s(< "$1")

    result = System.cmd("sh", ["-c", fzf, "sh", hist, header], env: [{"LAEV_HIST", hist}])

    case result do
      # 0 and 1 both mean the prompt was accepted (1 = the list was empty or
      # nothing matched). Anything else is esc/ctrl-c.
      {out, code} when code in [0, 1] ->
        case String.trim(search_choice(out)) do
          "" ->
            back()

          query ->
            remember_search(hist, query)
            watch([query])
        end

      _ ->
        back()
    end
  end

  # Move a search to the top of the list (newest), whether it's new or one
  # that was picked out of the list again, and hold the file at its cap.
  defp remember_search(path, query) do
    kept = path |> search_history_lines() |> Enum.reject(&(&1 == query))

    write_search_history(path, Enum.take(kept ++ [query], -@search_history_max))
  rescue
    _ -> :ok
  end

  # --print-query prints the bar first, then the highlighted row. Only the bar
  # counts: it is what the user is looking at and editing, walking the list
  # fills it, and with search disabled the highlighted row is unrelated to
  # freshly typed text. An empty bar therefore means nothing was picked — no
  # walk, nothing typed — which is why enter on an untouched prompt backs out
  # rather than quietly running whatever fzf happened to park its cursor on.
  defp search_choice(out), do: out |> String.split("\n", parts: 2) |> hd()

  defp search_history_path do
    dir = Laev.Scope.dir()
    Path.join(dir, "search_history")
  end

  # Collapse repeats (keeping each query's most recent position) and cap the
  # file, so the list doesn't fill with the same title typed five times. Also
  # guarantees the file exists — fzf reads it as its list.
  defp prune_search_history(path) do
    entries = search_history_lines(path)

    pruned =
      entries
      |> Enum.reverse()
      |> Enum.uniq()
      |> Enum.take(@search_history_max)
      |> Enum.reverse()

    if pruned != entries or not File.exists?(path), do: write_search_history(path, pruned)
    :ok
  end

  defp search_history_lines(path) do
    case File.read(path) do
      {:ok, body} -> body |> String.split("\n") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
      _ -> []
    end
  end

  defp write_search_history(path, lines) do
    File.mkdir_p!(Path.dirname(path))
    File.write(path, Enum.map_join(lines, "", &(&1 <> "\n")))
  rescue
    _ -> :ok
  end

  # True when stdout is a terminal (a human), false when piped (a frontend).
  # Normally "is stdout a terminal". The exception is a session handed over by
  # `laev update`: a child of the BEAM gets a pipe for stdout, so it would decide
  # it was being scripted — while the terminal is still right there on stdin and
  # stderr, which is all the UI and fzf ever use.
  defp tty?, do: System.get_env("LAEV_INTERACTIVE") == "1" or IO.ANSI.enabled?()

  # Esc backs out to the main menu everywhere (piped/scripted runs exit).
  # Esc: one step out, not all the way home. An empty stack *is* home, which is
  # what esc at the top level should do, and a piped run has nowhere to go back
  # to at all.
  defp back do
    cond do
      not tty?() -> System.halt(0)
      fun = Laev.Nav.pop() -> fun.()
      true -> main_menu()
    end
  end

  # Full-screen feel (mov-cli style): each menu screen replaces what came
  # before instead of stacking under the log noise. Wipes the visible screen
  # and the scrollback, then homes the cursor. Only ever called on a tty.
  defp clear_screen, do: IO.write(:stderr, "\e[2J\e[3J\e[H")

  # ── search ────────────────────────────────────────────────────────

  defp search(argv) do
    {opts, query} = search_args(argv, "search")
    sources = run_search(query, opts)

    pretty? = opts[:pretty] || (tty?() and !opts[:json])

    if pretty? do
      print_sources(sources)
      IO.puts(:stderr, ~s(\nto pick one and play it: laev watch "#{query}"))
    else
      IO.puts(Jason.encode!(sources))
    end
  end

  defp search_args(argv, cmd) do
    {opts, args, invalid} =
      OptionParser.parse(argv,
        strict: [backend: :string, limit: :integer, pretty: :boolean, json: :boolean]
      )

    check_invalid(invalid)
    query = Enum.join(args, " ")
    if query == "", do: die(~s(#{cmd} needs a query: laev #{cmd} "the matrix"))
    {opts, query}
  end

  defp run_search(query, opts) do
    backend =
      Map.get(@backends, opts[:backend] || "apibay") ||
        die("unknown backend: #{opts[:backend]} (apibay | nyaa | anime)")

    case Sources.search(query, backend: backend) do
      {:ok, sources} ->
        if opts[:limit], do: Enum.take(sources, opts[:limit]), else: sources

      {:error, reason} ->
        die("search failed: #{inspect(reason)}")
    end
  end

  defp print_sources([]), do: IO.puts("no sources found")

  defp print_sources(sources) do
    sources
    |> Enum.with_index(1)
    |> Enum.each(fn {s, i} ->
      IO.puts(String.pad_leading("#{i}", 3) <> ". " <> describe(s))
    end)
  end

  # ── watch (interactive) ───────────────────────────────────────────

  defp watch(argv), do: run_watch(argv)

  # Same flow as watch, but the chosen stream is saved to disk instead of
  # played. The mode is read at the single point where playback happens
  # (finish_play/4), so the whole title/source pipeline is shared.
  defp download(argv) do
    Process.put(:laev_mode, :download)
    run_watch(argv)
  end

  defp run_watch(argv) do
    {opts, query} = watch_args(argv)

    unless Providers.any_configured?() do
      die("no debrid provider configured (RD_TOKEN or TORBOX_API_KEY) — run: laev setup")
    end

    if opts[:auto], do: Process.put(:laev_auto, true)
    if opts[:binge], do: Process.put(:laev_binge, true)

    cond do
      opts[:raw] ->
        watch_raw(query, opts)

      not Tmdb.configured?() ->
        IO.puts(:stderr, "TMDB_API_KEY not set — falling back to raw torrent search")
        watch_raw(query, opts)

      true ->
        watch_title(query)
    end
  end

  defp watch_args(argv) do
    {opts, args, invalid} =
      OptionParser.parse(argv,
        strict: [backend: :string, limit: :integer, raw: :boolean, auto: :boolean, binge: :boolean]
      )

    check_invalid(invalid)
    query = Enum.join(args, " ")
    if query == "", do: die(~s(watch needs a query: laev watch "the matrix"))
    {opts, query}
  end

  defp watch_raw(query, opts) do
    case run_search(query, opts) do
      [] -> die("no sources found for \"#{query}\"")
      sources -> probe_and_pick(sources, [], nil)
    end
  end

  # An IMDb id is a perfectly good way to name a title — it is what you have
  # when you came from IMDb, and unlike a name it is unambiguous, which is the
  # whole point for the two 2026 films called Runner.
  @imdb_id ~r/^\s*(tt\d{6,})\s*$/i

  # The title-first flow: TMDB titles → (season → episode for TV) → sources.
  defp watch_title(query) do
    case Regex.run(@imdb_id, query) do
      [_, imdb_id] -> watch_imdb(String.downcase(imdb_id))
      _ -> watch_by_name(query)
    end
  end

  defp watch_imdb(imdb_id) do
    # The curated file first: it is right where TMDB's reverse lookup is wrong.
    # tt13207736 resolves on TMDB to an entity that 404s when fetched, while the
    # curated list knows it means four separate shows.
    case Laev.Franchises.by_imdb(imdb_id) do
      nil ->
        watch_imdb_via_tmdb(imdb_id)

      franchise ->
        case franchise_screen(franchise, fn -> back() end) do
          title when is_map(title) ->
            screen(fn -> watch_imdb(imdb_id) end)
            play_title(title)

          other ->
            other
        end
    end
  end

  defp watch_imdb_via_tmdb(imdb_id) do
    case Tmdb.find_imdb(imdb_id) do
      {:ok, title} ->
        IO.puts(:stderr, IO.ANSI.format([:faint, "  #{imdb_id} → #{title.title} (#{title.year || "?"})", :reset]))
        play_title(title)

      _ ->
        no_sources("nothing on TMDB filed under #{imdb_id}")
    end
  end

  defp watch_by_name(query) do
    # A trailing year ("in the gray 2026") kills TMDB's text match — strip it
    # and use it to rank instead (soft, ±1: release dates shift).
    {q, year} = split_year(query)

    # The results of a search are a list like any other: the player's menu
    # offers them back rather than making you type the query again. That is the
    # list to come back to, which is not the same thing as the screen esc goes
    # to — see `featured_browse/1`.
    Laev.Nav.mark_list("search: #{query}", fn -> watch_title(query) end)

    case pick_title(q, year, 1, []) do
      nil ->
        back()

      title ->
        screen(fn -> watch_title(query) end)
        play_title(title)
    end
  end

  # Everything downstream of "which title": details → (episodes) → sources.
  defp play_title(title) do
    details =
      case fetch_details(title) do
        {:ok, details} -> details
        {:error, reason} -> die(tmdb_error(reason, "lookup"))
      end

    if anime?(details) do
      play_anime(title, details)
    else
      play_standard(title, details)
    end
  end

  # The one play-context builder — every play path goes through this (or
  # entry_ctx/1 for resume entries) so the shape can't drift between them.
  defp build_ctx(type, tmdb_id, title, opts) do
    %{
      type: type,
      tmdb_id: tmdb_id,
      title: title,
      season: opts[:season],
      episode: opts[:episode],
      poster_path: opts[:poster_path],
      anime: opts[:anime] || false,
      search_title: opts[:search_title],
      # Anime is marked as MyAnimeList counts it, so the MAL entry — not the
      # TMDB show — is what its position file is named after.
      mal_id: opts[:mal_id]
    }
  end

  defp entry_ctx(entry) do
    build_ctx(entry["type"], entry["tmdb_id"], entry["title"],
      season: entry["season"],
      episode: entry["episode"],
      poster_path: entry["poster_path"],
      anime: entry["anime"] || false,
      search_title: entry["search_title"],
      mal_id: entry["mal_id"]
    )
  end

  defp play_standard(title, details) do
    imdb = Tmdb.imdb_id(details)

    {season, episode} =
      case title.type do
        "movie" -> {nil, nil}
        "tv" -> pick_episode(details, title[:season])
      end

    ctx =
      build_ctx(title.type, title.id, title.title,
        season: season,
        episode: episode,
        poster_path: details["poster_path"]
      )

    # An old show is usually one torrent for the whole season, and the next
    # episode is already inside the one just played — the continue path has
    # reused it for a while; picking the episode from a list deserves the same.
    case reuse_pack(ctx, rd_opts(season, episode)) do
      :played ->
        :ok

      :no ->
        verify_episode(ctx)
        progress = play_progress()

        # Bracketed here rather than inside `title_sources/6`: a film is looked
        # for under its original title as well as its English one, and a show
        # by id as well as by name, so the searching that a play does is
        # several queries and one stage.
        Laev.Progress.stage(progress, :searching, query: title.title)

        sources =
          title_sources(title.type, title_variants(details, title.title), title.year, imdb, season, episode)

        Laev.Progress.event(progress, :found, releases: length(sources), late: 0)

        probe_and_pick(sources, [progress: progress] ++ rd_opts(season, episode), ctx)
    end
  end

  # ── anime ─────────────────────────────────────────────────────────
  # Anime lives on different trackers (Nyaa/AnimeTosho), uses absolute episode
  # numbers (no seasons), and matches best by AniDB id — so route it through
  # Kitsu instead of the live-action season/episode flow.

  # Japanese and animated, or anything MyAnimeList has an entry for.
  #
  # The language test alone calls Tomb Raider King live action: a Korean webtoon
  # animated by Japanese studios and aired on Fuji TV, so TMDB files it as `ko`
  # — and laev sent it down the live-action path, where there is no scrobbler,
  # no MyAnimeList rating row, and marks land under the TMDB show. It was on the
  # list the whole time, so it ended up tracked twice: two rows for one show on
  # the Watchlist, neither of them complete.
  #
  # The cross-id list is the authority on what anime is, and it knows the Korean
  # and Chinese animation MAL carries. Asking it costs nothing — the file is
  # already on disk — and the anime path serves this show better anyway:
  # eighteen sources for the finale where the live-action search found none.
  defp anime?(%{"original_language" => "ja", "genres" => genres} = details) when is_list(genres) do
    Enum.any?(genres, &(&1["id"] == 16)) or on_mal?(details)
  end

  defp anime?(details), do: on_mal?(details)

  defp on_mal?(%{"id" => id} = details) when is_integer(id) do
    Laev.AnimeMap.anime?(if(Map.has_key?(details, "name"), do: "tv", else: "movie"), id)
  end

  defp on_mal?(_details), do: false

  defp play_anime(title, details) do
    IO.puts(:stderr, "anime — matching on Kitsu for episode list + AniDB id…")
    kitsu = kitsu_pick(title.title)
    search_title = (kitsu.anime && kitsu.anime.title) || title.title
    # The entry the user just picked *is* the MyAnimeList entry, and the match
    # carries its id — so marks, scrobbles and the episode ticks all land on the
    # same anime with nothing inferred from a title.
    mal_id = kitsu.anime && kitsu.anime[:mal_id]

    case {title.type, kitsu.episodes} do
      {"movie", _} ->
        ctx = anime_ctx(title, details, nil, search_title, mal_id)
        q = Sources.anime_movie_query(search_title)

        case Sources.search(q, backend: :anime) do
          {:ok, sources} ->
            tor = case Sources.torrentio_anime_movie(kitsu.kitsu_id) do
              {:ok, list} -> list
              _ -> []
            end

            with_library(q, tor ++ sources) |> probe_and_pick([], ctx)

          {:error, reason} ->
            no_sources("anime source search failed: #{inspect(reason)}")
        end

      {"tv", []} ->
        # Not on Kitsu (or no episodes listed) — the live-action flow still
        # works via Torrentio's IMDb-id lookup.
        IO.puts(:stderr, "not matched on Kitsu — falling back to the standard flow")
        play_standard(title, details)

      {"tv", episodes} ->
        episodes = enrich_episodes(episodes, Kitsu.episode_details(kitsu.anime))

        # Episodes count from one inside this anime, which is exactly how MAL
        # counts them — so the ticks here are the same marks the list import
        # wrote, with no translation in between. Without a MAL id (nothing
        # matched) it falls back to the TMDB key, so a play still saves.
        ctx_of = fn ep -> episode_ctx(title, mal_id, ep.number) end
        rt_of = fn ep -> runtime_seconds(Map.get(ep, :runtime)) end
        describe = fn ep -> watched_label(ctx_of.(ep), describe_anime_episode(ep), rt_of.(ep)) end

        reconcile_watched(episodes, ctx_of, rt_of)

        initial = first_unwatched(episodes, ctx_of, rt_of, &(not Map.get(&1, :future, false)))

        episode =
          pick_episodes(episodes, describe, "#{search_title} — which episode?", ctx_of, rt_of, initial) ||
            back()

        n = episode.number
        ctx = anime_ctx(title, details, n, search_title, mal_id)

        # The torrent you played last time usually holds this episode too —
        # anime ships as season batches, and an episode-numbered search can't
        # even see them ("MARRIAGETOXIN 07" finds nothing; the batch is named
        # "(01-13)"). Same reuse the continue path has always had.
        case reuse_pack(ctx, rd_opts(ctx.season, n)) do
          :played ->
            :ok

          :no ->
            progress = play_progress()
            sources = anime_episode_sources(search_title, n, kitsu.kitsu_id, progress)
            q = Sources.anime_episode_query(search_title, n)

            with_library(q, sources)
            |> probe_and_pick([progress: progress] ++ rd_opts(ctx.season, n), ctx)
        end
    end
  end

  defp episode_ctx(title, mal_id, number) when is_integer(mal_id),
    do: %{type: title.type, tmdb_id: title.id, season: nil, episode: number, mal_id: mal_id}

  defp episode_ctx(title, _mal_id, number),
    do: %{type: title.type, tmdb_id: title.id, season: nil, episode: number}

  defp anime_ctx(title, details, episode, search_title, mal_id) do
    build_ctx(title.type, title.id, title.title,
      episode: episode,
      poster_path: details["poster_path"],
      anime: true,
      search_title: search_title,
      # The picked entry *is* the season here, and its title is the only place
      # that says which one — so a release and a file out of a pack can both be
      # held to it. Nil for a base entry, which is how it was for every entry
      # until now, sequels included.
      season: Sources.season_hint(search_title),
      mal_id: mal_id || mal_id_for(%{type: title.type, tmdb_id: title.id, title: title.title, search_title: search_title})
    )
  end

  # Anime seasons live as separate Kitsu entries ("Attack on Titan",
  # "… Season 2", "… Final Season") — so the entry picker IS the season
  # selector. Auto-picks when there's only one match.
  defp kitsu_pick(name) do
    case Kitsu.search(name) do
      {:ok, []} ->
        %{anime: nil, episodes: [], kitsu_id: nil}

      {:ok, [only]} ->
        kitsu_selected(only)

      {:ok, results} ->
        # Chronological, not by title — "Part 2"/"Final Season" naming makes
        # alphabetical order useless; year is the real season order. Stable
        # sort keeps same-year entries (S1 + its Part 2) in sane order.
        # Year ascending, but within a year the main TV season comes before
        # its ONA/OVA/special/movie spin-offs (watch order, not clutter first).
        results = Enum.sort_by(results, &{&1.year || "9999", subtype_rank(&1.subtype), &1.title})

        pick_anime_entry(name, results)

      _ ->
        %{anime: nil, episodes: [], kitsu_id: nil}
    end
  end

  # Which entry of an anime, and ctrl-w to mark a whole one off.
  #
  # Anime has no season picker: a TMDB season is not what MyAnimeList counts,
  # so this list — the TV series, its later cours, the film, the specials — is
  # where a season is chosen. It took every other key and not that one, so
  # finishing a 26-episode series you had watched elsewhere meant opening it
  # and ticking twenty-six rows, when the season picker next door has done it
  # in one keypress for ages.
  defp pick_anime_entry(name, results, initial \\ 0) do
    hint = "#{name} — which season/entry? · ctrl-w marks one watched · ctrl-o opens it"

    case pick(results, &describe_kitsu/1, hint, & &1.poster, initial, ["ctrl-w", "ctrl-o"]) do
      nil ->
        back()

      {"ctrl-w", entry} ->
        toggle_anime_entry_watched(entry)
        pick_anime_entry(name, results, Enum.find_index(results, &(&1 == entry)) || 0)

      # The entry under the cursor, not the show's first season. ctrl-o only
      # worked on the row outside this list, which resolves to one entry for
      # the whole show — so from a list naming season one and season two there
      # was no way to open season two.
      {"ctrl-o", entry} ->
        browse(entry_page_url(entry))
        pick_anime_entry(name, results, Enum.find_index(results, &(&1 == entry)) || 0)

      # Plain enter. Written out rather than left to a catch-all, because a
      # catch-all here is what broke it: `pick/7` returns the item itself, but
      # the moment it is given `expect` keys it returns `{key, item}` instead —
      # and this clause used to read `anime ->`, from before there were any
      # keys to expect. So selecting a season handed `{nil, entry}` to
      # `kitsu_selected/1`, which asked a tuple for `[:mal_id]`, and the whole
      # app went down on `Access.get/3`. Every anime with more than one entry,
      # which is most of them.
      {nil, anime} ->
        kitsu_selected(anime)
    end
  end

  @doc false
  def entry_page_url(entry) do
    case entry[:mal_id] do
      mal_id when is_integer(mal_id) -> "https://myanimelist.net/anime/#{mal_id}"
      _ -> mal_url(entry[:title])
    end
  end

  # A whole entry, the way ctrl-w takes a whole season: every episode of it
  # marked, or — if it was already finished — every one unmarked. The count
  # comes from MyAnimeList where it knows it and from Kitsu otherwise, and the
  # progress goes up to MyAnimeList too, so the site agrees with the terminal.
  @doc false
  def toggle_anime_entry_watched(entry) do
    selected = kitsu_selected(entry)
    mal_id = selected.anime[:mal_id]
    total = anime_entry_total(selected, mal_id)

    cond do
      total in [nil, 0] ->
        IO.puts(:stderr, IO.ANSI.format([:faint, "  no episode count for that entry yet", :reset]))
        :ok

      true ->
        watched = anime_entry_watched(mal_id, entry)
        mark? = watched < total

        Enum.each(1..total, fn number ->
          Laev.Position.set_watched(anime_entry_ctx(entry, mal_id, number), mark?)
        end)

        if is_integer(mal_id) do
          Laev.Position.set_watched(%{mal_id: mal_id}, mark?)
          if mark?, do: Laev.MAL.set_progress(mal_id, total, total)
        end

        Laev.Sync.live_push()
        :ok
    end
  end

  defp anime_entry_total(selected, mal_id) do
    cond do
      is_integer(mal_id) and is_integer(Laev.Anime.episodes(mal_id)) -> Laev.Anime.episodes(mal_id)
      selected.episodes != [] -> length(selected.episodes)
      true -> selected.anime[:episode_count]
    end
  end

  # Read from disk, not through the page cache: that one holds its answer for a
  # couple of seconds, which is exactly long enough for a second press of
  # ctrl-w to see the count from before the first and mark everything again
  # instead of clearing it.
  defp anime_entry_watched(mal_id, _entry) when is_integer(mal_id),
    do: Map.get(Laev.Position.anime_marks(), mal_id, 0)

  defp anime_entry_watched(_mal_id, _entry), do: 0

  defp anime_entry_ctx(entry, mal_id, number) when is_integer(mal_id),
    do: %{type: "tv", tmdb_id: entry[:tmdb_id], season: nil, episode: number, mal_id: mal_id}

  defp anime_entry_ctx(entry, _mal_id, number),
    do: %{type: "tv", tmdb_id: entry[:tmdb_id], season: 1, episode: number}

  # Non-interactive variant for resume/next-episode flows: the stored
  # search_title re-matches its own entry first, so no picker needed.
  defp kitsu_lookup(name) do
    case Kitsu.search(name) do
      {:ok, [anime | _]} -> kitsu_selected(anime)
      _ -> %{anime: nil, episodes: [], kitsu_id: nil}
    end
  end

  defp kitsu_selected(anime) do
    # AniList-sourced entries (Kitsu down/slow) have no Kitsu id. Recover one
    # from the MAL id — Kitsu's own mapping API first, the cross-id list when
    # Kitsu has never heard of the show, which for anything recent it hasn't.
    # Torrentio's anime path is keyed by Kitsu id; AnimeTosho by AniDB id, and
    # that one is the difference between the show's whole feed — every episode,
    # every batch — and text queries the engines can't match ("MARRIAGETOXIN
    # 08" found nothing while episode 8 sat in forty releases).
    mal_id = anime[:mal_id]

    kitsu_id =
      anime.id ||
        case mal_id && Kitsu.kitsu_id_from_mal(mal_id) do
          {:ok, id} -> id
          _ -> Laev.AnimeMap.kitsu_id(mal_id)
        end

    %{anime: anime, episodes: kitsu_episode_list(anime), kitsu_id: kitsu_id}
  end

  # TV seasons sort ahead of everything else within a year; movies next,
  # then the OVA/ONA/special extras. Handles AniList (TV/TV_SHORT/MOVIE/
  # SPECIAL/OVA/ONA) and Kitsu (TV/movie/special/…) casing.
  defp subtype_rank(subtype) do
    case subtype |> to_string() |> String.downcase() do
      t when t in ["tv", "tv_short"] -> 0
      "movie" -> 1
      _ -> 2
    end
  end

  defp describe_kitsu(a) do
    eps = if a.episode_count, do: " · #{a.episode_count} eps", else: ""
    "#{a.title} (#{a.year || "?"}) · #{a.subtype}#{eps}"
  end

  defp kitsu_episode_list(%{episode_count: count}) when is_integer(count) and count > 0,
    do: Enum.map(1..count, &%{number: &1, name: nil})

  # No count and no Kitsu id to fetch an episode list from (AniList entry).
  defp kitsu_episode_list(%{id: nil}), do: []

  defp kitsu_episode_list(anime) do
    {:ok, episodes} = Kitsu.episodes(anime.id)
    episodes
  end

  # Returns episode-specific releases first, then the show's batch packs
  # (either can contain the episode; RD's file picker extracts it).
  defp anime_episode_sources(search_title, episode, kitsu_id, progress \\ nil) do
    parent = self()

    # Answered as soon as the quick sites have, with the slow ones arriving
    # afterwards — `probe_and_pick/5` takes them into the list before it
    # chooses its next page, so starting sooner costs nothing in sources. A
    # title Nyaa is slow on was 17 s of searching before anything was checked.
    {:ok, sources, _scope, report} =
      Sources.anime_episode_search(search_title, episode,
        kitsu_id: kitsu_id,
        search_title: search_title,
        report: true,
        progress: progress,
        early_ms: @early_search_ms,
        on_late: fn releases ->
          Laev.Progress.event(progress, :late, releases: length(releases))
          send(parent, {:late_sources, releases})
        end
      )

    say_failed(Keyword.get(report, :failed, []))
    late = Keyword.get(report, :late, 0)

    cond do
      # Answering early is only worth anything if there is something to answer
      # with. Nothing yet and sites still out means waiting is the whole job:
      # going on with an empty list ends the play — `probe_and_pick/5` has
      # nothing to probe — while the releases were a second away. Measured
      # without a Kitsu id, where Torrentio contributes nothing and all three
      # text queries were still running at the window.
      sources == [] and late > 0 ->
        IO.puts(:stderr, faint("  nothing yet — waiting for #{late} #{if late == 1, do: "site", else: "sites"}"))
        await_late_sources(progress)

      late > 0 ->
        IO.puts(:stderr, faint("  #{late} more #{if late == 1, do: "site", else: "sites"} still answering — checking what is here"))
        sources

      true ->
        sources
    end
  end

  # What the slow sites send, for a play that has nothing else to go on. The
  # wait is the search's own budget: by then every indexer has been given up
  # on and there is nothing left to arrive.
  defp await_late_sources(progress, waited \\ 0) do
    receive do
      {:late_sources, more} ->
        Laev.Progress.event(progress, :found, releases: length(more), late: 0)
        more
    after
      @late_source_wait_ms ->
        if waited > 0, do: [], else: await_late_sources(progress, waited + 1)
    end
  end

  # A site that did not answer, said out loud. An anime episode is searched for
  # three ways on one tracker, so one refusal from it takes the whole text
  # search with it and leaves Torrentio alone — and a short list of sources, or
  # none, then reads as "this episode does not exist". It is worth one faint
  # line to say which it was.
  defp say_failed([]), do: :ok

  defp say_failed(failed) do
    IO.puts(:stderr, IO.ANSI.format([:faint, "  ", Enum.map_join(failed, "; ", &failure_text/1), :reset]))
  end

  defp failure_text({site, status}) when is_atom(site) and is_integer(status),
    do: "#{site} answered #{status} — showing what the rest had"

  defp failure_text(:no_answer), do: "an indexer ran out of time — showing what the rest had"

  defp failure_text(%{__exception__: true} = exception),
    do: "an indexer failed: #{Exception.message(exception)}"

  defp failure_text(other), do: "an indexer failed: #{inspect(other)}"

  # Fold per-episode titles/air dates into the bare numbered list, and
  # append upcoming episodes the count doesn't include yet (with air dates,
  # so "when's the next one?" is answered right in the picker).
  defp enrich_episodes(episodes, details) when map_size(details) > 0 do
    known = MapSet.new(episodes, & &1.number)

    enriched =
      Enum.map(episodes, fn ep -> Map.merge(ep, Map.get(details, ep.number) || %{}) end)

    upcoming =
      details
      |> Enum.reject(fn {n, _} -> MapSet.member?(known, n) end)
      |> Enum.map(fn {n, d} -> Map.put(d, :number, n) end)

    Enum.sort_by(enriched ++ upcoming, & &1.number)
  end

  defp enrich_episodes(episodes, _details), do: episodes

  defp describe_anime_episode(ep) do
    name = Map.get(ep, :name)

    date =
      case Map.get(ep, :airdate) do
        nil ->
          ""

        d ->
          case {Map.get(ep, :future), days_until(d)} do
            {true, ""} -> " · airs #{d}"
            {true, countdown} -> " · #{d}#{countdown}"
            {_, _} -> " · #{d}"
          end
      end

    "E#{pad2(ep.number)}#{if name in [nil, ""], do: "", else: " #{name}"}#{date}"
  end

  defp title_sources("movie", %{search: [primary | alternates], accept: accept}, year, imdb, _season, _episode) do
    q = movie_query(primary, year)

    # A film uploaded under its original name is found by nothing else: the
    # English title returns none of it. Searched in addition, never instead —
    # and an alternate that finds nothing is normal, not a dead end.
    extra = Enum.flat_map(alternates, &extra_sources(movie_query(&1, year)))

    q
    |> with_library(find_sources(q, imdb && {:movie, imdb}) ++ extra)
    |> Enum.filter(&source_names_title?(&1, accept, year, :movie))
  end

  defp title_sources("tv", %{search: [primary | alternates], accept: accept} = titles, year, imdb, season, episode) do
    q = Sources.episode_query(Sources.query_title(primary), season, episode)

    extra =
      Enum.flat_map(alternates, fn alt ->
        extra_sources(Sources.episode_query(Sources.query_title(alt), season, episode))
      end)

    q
    |> with_library(find_sources(q, torrentio_series(titles, imdb, season, episode)) ++ extra)
    |> Enum.filter(&source_names_title?(&1, accept, year, :tv))
  end

  # What to ask Torrentio for, which is not always what TMDB says.
  #
  # A Netflix anthology is one IMDb series with four seasons and four separate
  # TMDB shows — and the scene numbers releases IMDb's way. TMDB then carries no
  # IMDb id for any of them, so without the override there is nothing to ask
  # Torrentio with at all, and the text search alone finds a fraction of what
  # exists: one release for Monsters S2E7 against Torrentio's fifteen.
  defp torrentio_series(%{tmdb_id: id}, imdb, season, episode) do
    case Laev.Franchises.imdb_override("tv", id) do
      %{imdb_id: override, season: override_season} -> {:series, override, override_season, episode}
      _ -> imdb && {:series, imdb, season, episode}
    end
  end

  defp torrentio_series(_titles, imdb, season, episode), do: imdb && {:series, imdb, season, episode}

  defp movie_query(title, year),
    do: Enum.join(Enum.reject([Sources.query_title(title), year], &is_nil/1), " ")

  # A second (or third) spelling of the title. Unlike the main search, coming
  # back empty is expected — most films have one name that works.
  defp extra_sources(query) do
    IO.puts(:stderr, "also searching: #{query}")

    case Sources.search(query, backend: :apibay) do
      {:ok, sources} -> sources
      _ -> []
    end
  end

  # Torrentio answers by IMDb id, so what comes back is already the right
  # title whatever the uploader called it. Everything else arrived from a text
  # query and has to prove it names this one.
  defp source_names_title?(%{provider: "Torrentio" <> _}, _titles, _year, _kind), do: true

  defp source_names_title?(source, titles, year, kind),
    do: Sources.release_ok?(source.name, titles, year, kind)

  # What to search for, and what to accept — deliberately different sizes.
  #
  # Accepting is free, so it takes every name TMDB knows: its own, the
  # original-language one, and every regional title. A release named "Entrega
  # Al Límite" is still Runner.
  #
  # Searching costs a request per name, so it takes two at most: what TMDB
  # calls it, and the original title when that differs. Between them they
  # cover the case this is for — a film whose releases are all named in its
  # own language.
  defp title_variants(details, fallback) do
    primary = details["title"] || details["name"] || fallback
    original = details["original_title"] || details["original_name"]

    regional = regional_titles(details)
    accept = primary |> Sources.acceptable_titles([original | Enum.map(regional, &elem(&1, 1))]) |> clean_titles(fallback)

    %{
      search: clean_titles([primary, second_query(primary, original, regional, accept)], fallback),
      accept: accept,
      tmdb_id: details["id"]
    }
  end

  defp regional_titles(details) do
    case details["alternative_titles"] do
      %{"titles" => titles} when is_list(titles) -> Enum.map(titles, &{&1["iso_3166_1"], &1["title"]})
      %{"results" => titles} when is_list(titles) -> Enum.map(titles, &{&1["iso_3166_1"], &1["title"]})
      _ -> []
    end
  end

  # The one other name worth spending a request on. Normally the original
  # title — but a title written in another script is no use to an indexer
  # whose releases are all ASCII, so a romanised alias stands in for it:
  # "O Paketas", not "Ο Πακετάς". An English-market alias is preferred over
  # whichever happens to come first.
  defp second_query(primary, original, regional, accept) do
    usable = fn title -> is_binary(title) and title in accept and title != primary and latin?(title) end

    cond do
      usable.(original) -> original
      alias = Enum.find_value(regional, fn {iso, t} -> iso in ["US", "GB"] and usable.(t) and t end) -> alias
      true -> Enum.find_value(regional, fn {_iso, t} -> usable.(t) and t end)
    end
  end

  defp latin?(title) when is_binary(title), do: Sources.query_title(title) =~ ~r/[a-z]/i
  defp latin?(_title), do: false

  # A pinned or half-watched row is a title like any other, so it can be priced
  # the same way — which is where "is that thing out in HD yet?" gets asked in
  # the first place.
  defp entry_preview(%{"type" => type} = entry, poster) when type in ["movie", "tv"] do
    {poster, %{type: type, id: entry["tmdb_id"], titles: [entry["title"]], year: entry["year"]}}
  end

  defp entry_preview(_entry, poster), do: poster

  defp clean_titles(titles, fallback) do
    case titles |> Enum.reject(&(is_nil(&1) or &1 == "")) |> Enum.uniq_by(&String.downcase/1) do
      [] -> [fallback]
      cleaned -> cleaned
    end
  end

  # Torrents already in the user's debrid account come first — instant and
  # guaranteed to play. Dedup by hash, keeping the library entry.
  defp with_library(query, found) do
    library = query |> RD.library() |> Enum.map(&Sources.account_source/1)

    # Rank the merged list: library entries arrive in RD-account order (most
    # recently added first), which looks like random tier/size jumble in the
    # picker — the score puts them 4K-first, bigger-first like everything.
    (library ++ found)
    |> Enum.uniq_by(& &1.hash)
    |> Sources.rank()
  end

  defp rd_opts(season, episode) do
    Enum.reject([season: season, episode: episode], fn {_k, v} -> is_nil(v) end)
  end

  # ── featured (trending on TMDB) ───────────────────────────────────

  defp featured do
    unless Providers.any_configured?() do
      die("no debrid provider configured (RD_TOKEN or TORBOX_API_KEY) — run: laev setup")
    end

    unless Tmdb.configured?() do
      die("featured needs TMDB_API_KEY — add it to #{Config.path()} or the environment")
    end

    case pick(["movies", "shows", "anime", "lists"], &featured_label/1, "what are you in the mood for?") do
      "movies" -> featured_browse("movie")
      "shows" -> featured_browse("tv")
      "anime" -> anime_season_menu()
      "lists" -> curated_menu()
      nil -> back()
    end
  end

  defp featured_label("lists"), do: "Lists — curated franchises & collections, start to finish"
  defp featured_label(kind), do: String.capitalize(kind)

  # The curated lists, browsable. They were only ever reachable by searching
  # something inside one — fine for "what else is in this franchise", useless
  # for "have I seen all of these", which is the question a list of two hundred
  # animated features exists to answer. Each row carries how much of it is
  # behind you, read from the marks without fetching anything.
  defp curated_menu(initial \\ 0) do
    lists = Enum.sort_by(Laev.Franchises.all(), &{-length(&1.entries), &1.name})

    case pick(lists, &describe_curated/1, "curated lists · enter opens one · esc goes back", nil, initial) do
      nil ->
        back()

      franchise ->
        at = Enum.find_index(lists, &(&1 == franchise)) || 0
        screen(fn -> curated_menu(at) end)

        case franchise_screen(franchise, fn -> curated_menu(at) end) do
          title when is_map(title) -> play_title(title)
          other -> other
        end
    end
  end

  defp describe_curated(franchise) do
    entries = franchise.entries
    watched = Enum.count(entries, &seen?(%{type: &1.type, id: &1.tmdb_id}))

    progress =
      cond do
        watched == length(entries) -> " · all watched"
        watched > 0 -> " · #{watched}/#{length(entries)} watched"
        true -> ""
      end

    "🎬 #{String.pad_trailing(franchise.name, 18)}" <>
      IO.iodata_to_binary(
        IO.ANSI.format_fragment([:faint, " #{length(entries)} titles", progress, :reset])
      )
  end

  # Anime is published and talked about in quarters, so "popular right now" is
  # only one of the lists worth having. The others are the seasons themselves,
  # named — "the previous season" tells you nothing, Summer 2026 does.
  @season_page 12
  # Anime television starts in 1963 (Astro Boy); there is nothing to page into
  # below that, so the row stops being offered.
  @season_floor 1960

  defp anime_season_menu(count \\ @season_page, initial \\ 0) do
    seasons = Laev.Season.recent(count)
    {oldest_year, _} = List.last(seasons)
    items = [:airing | seasons] ++ if(oldest_year > @season_floor, do: [:more], else: [])

    header = "anime — which season? · type a year to jump to it"

    case pick(items, &describe_season_choice/1, header, nil, initial) do
      nil ->
        back()

      :airing ->
        featured_browse(:anime)

      # Land on the first season that wasn't there a moment ago.
      :more ->
        anime_season_menu(count + @season_page, count + 1)

      season ->
        featured_browse({:anime_season, season})
    end
  end

  defp describe_season_choice(:airing), do: "▸ airing now — the most popular this week"
  defp describe_season_choice(:more), do: "⋯ earlier seasons"

  defp describe_season_choice(season) do
    label = Laev.Season.label(season)

    if season == Laev.Season.current(),
      do: "#{label}" <> IO.iodata_to_binary(IO.ANSI.format_fragment([:faint, "  · this season", :reset])),
      else: label
  end

  defp featured_browse(type) do
    # Registered as the way back *after* something has been picked, never
    # before: `back/0` runs the screen it pops, so a page that pushes itself
    # and then calls `back/0` on esc pops itself and draws itself again. That
    # is a locked app — esc on trending movies redrew trending movies, however
    # many times it was pressed, and the only way out was to play something.
    case pick_featured(type, 1, []) do
      nil ->
        back()

      title ->
        screen(fn -> featured_browse(type) end)
        Laev.Nav.mark_list(featured_header(type), fn -> featured_browse(type) end)
        play_title(title)
    end
  end

  defp pick_featured(type, page, acc) do
    {results, more?} =
      case featured_page(type, page) do
        {:ok, results, more?} -> {results, more?}
        {:error, reason} -> die(tmdb_error(reason, "trending lookup"))
      end

    titles = Enum.uniq_by(acc ++ results, &{&1.type, &1.id})
    items = if more?, do: titles ++ [:more], else: titles

    case pick_with_save(items, featured_header(type)) do
      :more -> pick_featured(type, page + 1, titles)
      other -> other
    end
  end

  defp featured_page({:anime_season, season}, page), do: Tmdb.discover_anime_season(season, page)
  defp featured_page(:anime, page), do: Tmdb.discover_anime(page)
  defp featured_page(type, page), do: Tmdb.trending(type, page)

  defp featured_header({:anime_season, season}), do: "#{Laev.Season.label(season)} anime"
  defp featured_header(:anime), do: "popular anime"
  defp featured_header("movie"), do: "trending movies this week"
  defp featured_header("tv"), do: "trending shows this week"

  defp split_year(query) do
    Laev.Search.title_and_year(query)
  end

  # Show a page of TMDB titles (year-matches first when a year was given),
  # with a "more results" entry while further pages exist.
  # TMDB does not cross-match British/American spellings ("In the Grey" is
  # invisible to a "gray" query), so search every spelling variant and merge.
  # The rules themselves are `Laev.Search` — public, because a web app wants
  # the same ones and roki had rewritten all of them to get them.
  defdelegate spelling_variants(query), to: Laev.Search, as: :variants
  defdelegate canonical(title), to: Laev.Search

  defp pick_title(q, year, page, acc) do
    {results, more?} =
      q
      |> spelling_variants()
      |> Enum.map(fn variant ->
        case Tmdb.search(variant, page) do
          {:ok, results, more?} -> {results, more?}
          {:error, reason} -> die(tmdb_error(reason, "search"))
        end
      end)
      |> then(fn pages ->
        {Enum.flat_map(pages, &elem(&1, 0)), Enum.any?(pages, &elem(&1, 1))}
      end)

    titles = Enum.uniq_by(acc ++ results, &{&1.type, &1.id})

    cond do
      titles == [] and not more? ->
        die("no movies or shows on TMDB match \"#{q}\"")

      titles == [] ->
        pick_title(q, year, page + 1, acc)

      true ->
        titles = rank_titles(titles, q, year)
        items = if more?, do: titles ++ [:more], else: titles

        # Any result being part of a curated franchise puts the whole franchise
        # at the top, above the ordinary results. Matching is by TMDB id rather
        # than by what was typed, so searching one film offers its franchise:
        # "order of the phoenix" surfaces Harry Potter just as "harry potter"
        # does, with the film itself still the first ordinary result.
        # A title is often in more than one list — Spider-Man is its own
        # franchise and part of Marvel — so offer each, narrowest first. With
        # nothing curated, TMDB's own collection stands in, which covers the
        # series it groups correctly without anyone having to list them.
        # Both kinds, narrowest first. A curated match used to suppress TMDB's
        # own collection entirely, which was fine while every curated list was
        # a franchise — but "Animation" matches almost any cartoon, and it
        # would have stood in front of the four Shrek films someone searching
        # Shrek actually wanted. Smaller list first is the same rule the
        # curated index already sorts by.
        franchises =
          (Laev.Franchises.detect(titles) ++ List.wrap(tmdb_collection_franchise(titles)))
          |> Enum.uniq_by(& &1.name)
          |> Enum.sort_by(&length(&1.entries))

        items = Enum.map(franchises, &{:franchise, &1}) ++ items

        header =
          "what to watch? (#{length(titles)} results" <>
            if(more?, do: ", more available)", else: ", all shown)")

        case pick_with_save(items, header) do
          :more -> pick_title(q, year, page + 1, titles)
          {:franchise, franchise} -> franchise_screen(franchise, fn -> pick_title(q, year, page, titles) end)
          other -> other
        end
    end
  end

  # Which series the results are really about. Reading only the top hit was
  # wrong twice over: "pirate" led with Space Pirate Captain Harlock and
  # offered that, while "pirates" led with a film in no collection at all and
  # so offered nothing, even with five Pirates of the Caribbean films sitting
  # in the results. Weighing the whole page settles it — the series most of
  # the matches belong to wins, and the best-ranked one breaks a tie.
  defp likeliest_collection(titles) do
    titles
    |> Enum.filter(&(&1.type == "movie"))
    |> Enum.take(8)
    |> Laev.Scope.async_stream(&collection_id_of/1, max_concurrency: 8, timeout: 15_000, on_timeout: :kill_task)
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {{:ok, {id, votes}}, rank} when is_integer(id) -> [{id, {rank, votes}}]
      _ -> []
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.max_by(fn {_id, hits} -> {length(hits), -best_rank(hits)} end, fn -> nil end)
    |> case do
      {id, hits} -> if convincing?(hits), do: id
      nil -> nil
    end
  end

  defp best_rank(hits), do: hits |> Enum.map(&elem(&1, 0)) |> Enum.min()

  # Two films of one series among the results is evidence by itself. A single
  # film is only evidence when it is the best result *and* a widely-seen one:
  # searching "dead man's chest" should offer Pirates of the Caribbean, while
  # "pirate" — which returns no Pirates films at all, just obscure films of
  # that name — shouldn't have the one series among them dressed up as the
  # answer. Vote count is the steadier measure of that; popularity moves daily.
  @franchise_hint_votes 2_000

  defp convincing?(hits) do
    length(hits) > 1 or
      Enum.any?(hits, fn {rank, votes} -> rank == 0 and votes >= @franchise_hint_votes end)
  end

  defp collection_id_of(%{id: id}) do
    case fetch_details(%{type: "movie", id: id}) do
      {:ok, %{"belongs_to_collection" => %{"id" => collection_id}} = details} ->
        {collection_id, details["vote_count"] || 0}

      _ ->
        nil
    end
  end

  # TMDB files most series in a "collection" of its own, and for the ones it
  # gets right that is as good as a curated list — so the collection becomes a
  # franchise with the same shape, and the rest of the flow can't tell the
  # difference. It keys off the films rather than the query, which is what
  # makes searching "dead man's chest" offer Pirates of the Caribbean.
  defp tmdb_collection(collection_id) do
    case Tmdb.collection(collection_id) do
      {:ok, %{"parts" => parts, "name" => name}} when length(parts) > 1 ->
        collection_franchise(collection_id, name, parts)

      _ ->
        nil
    end
  end

  defp tmdb_collection_franchise(titles) do
    with collection_id when is_integer(collection_id) <- likeliest_collection(titles) do
      tmdb_collection(collection_id)
    else
      _ -> nil
    end
  end

  # One of TMDB's collections, in the shape of a curated franchise, so the row,
  # the list and the pinning are all the same code.
  defp collection_franchise(collection_id, name, parts) do
    %{
      name: String.replace(name, ~r/ Collection$/, ""),
      source: :tmdb,
      id: collection_id,
      tiers: [],
      entries:
        parts
        |> Enum.map(
          &%{
            type: "movie",
            tmdb_id: &1["id"],
            season: nil,
            title: &1["title"],
            date: &1["release_date"] || "",
            tiers: []
          }
        )
        |> Enum.sort_by(&if(&1.date in [nil, ""], do: "9999", else: &1.date))
    }
  end

  # The curated franchise behind a search result. A franchise big enough to have
  # tiers asks which list first — sixty-odd Marvel titles is not something to
  # open flat on someone — and everything else goes straight to the list.
  defp franchise_screen(franchise, on_back) do
    if Laev.Franchises.tiered?(franchise) do
      options =
        Enum.map(franchise.tiers, fn tier ->
          count = length(Laev.Franchises.entries(franchise, tier.key))
          {tier.key, "#{tier.label} — #{count} titles" <> if(tier.blurb, do: " · #{tier.blurb}", else: "")}
        end)

      case pick(options, &elem(&1, 1), "#{franchise.name} — which list?") do
        nil -> on_back.()
        {tier, _} -> franchise_list(franchise, tier, on_back)
      end
    else
      franchise_list(franchise, "all", on_back)
    end
  end


  # Titles are taken from TMDB so the list looks like every other picker — same
  # posters, same years — while the curated file decides only membership, order
  # and which tier a title belongs to.
  defp franchise_list(franchise, tier, on_back) do
    entries = Laev.Franchises.entries(franchise, tier)

    # Through the card cache, like the Watchlist: a curated list of two hundred
    # films is two hundred TMDB lookups the first time and none after it, which
    # is the difference between half a minute of waiting and none.
    cards = load_cards(Enum.map(entries, &{&1.type, &1.tmdb_id}), &IO.puts(:stderr, IO.ANSI.format([:faint, "  #{&1}", :reset])))
    titles = Enum.map(entries, &franchise_title(&1, cards))

    label =
      case Laev.Franchises.tier_label(franchise, tier) do
        nil -> franchise.name
        name -> "#{franchise.name} · #{name}"
      end

    case pick_with_save(titles, "#{label} — #{franchise_summary(titles)}", first_unwatched_title(titles)) do
      # Esc goes back a level: to the tier chooser where there is one, and to
      # the search results where there isn't.
      nil ->
        if Laev.Franchises.tiered?(franchise),
          do: franchise_screen(franchise, on_back),
          else: on_back.()

      {:franchise, _} ->
        franchise_list(franchise, tier, on_back)

      chosen ->
        chosen
    end
  end

  # What the list holds, and what is left of it: "207 titles, 541h · 34 left,
  # 140h". The pair is the point — a count of what remains means little without
  # knowing it is an evening or a fortnight.
  defp franchise_summary(titles) do
    left = Enum.reject(titles, &seen?/1)
    total = runtime_sum(titles)
    remaining = runtime_sum(left)

    # Both pairs, always. Suppressing "left" on a list you haven't started is
    # exactly backwards: that is the list where how much there is to get
    # through is the whole question.
    if left == [],
      do: "#{length(titles)} titles, #{hours(total)} · all watched",
      else: "#{length(titles)} titles, #{hours(total)} · #{length(left)} left, #{hours(remaining)}"
  end

  # Marked with a + when TMDB has no runtime for some of them, rather than
  # reporting a total that is quietly short.
  defp runtime_sum(titles) do
    known = Enum.map(titles, &Map.get(&1, :seconds))
    {sum, unknown} = {known |> Enum.reject(&is_nil/1) |> Enum.sum(), Enum.count(known, &is_nil/1)}

    {sum, unknown > 0}
  end

  defp hours({seconds, partial?}) do
    text = if seconds >= 3600, do: "#{div(seconds, 3600)}h", else: "#{div(seconds, 60)}m"
    if partial?, do: text <> "+", else: text
  end

  defp season_title(name, nil), do: name
  defp season_title(name, season), do: "#{name} · Season #{season}"

  defp franchise_title(entry, cards) do
    case Map.fetch(cards, {entry.type, entry.tmdb_id}) do
      {:ok, details} ->
        %{
          id: entry.tmdb_id,
          type: entry.type,
          season: entry.season,
          title: season_title(entry[:rename] || details["title"] || details["name"] || entry.title, entry.season),
          year: Tmdb.year(details["release_date"] || details["first_air_date"]),
          poster: Tmdb.poster_url(details["poster_path"], "w342"),
          overview: details["overview"],
          vote: details["vote_average"],
          popularity: details["popularity"],
          seconds: entry_runtime(details, entry)
        }

      _ ->
        # TMDB unreachable for this one — the curated file still knows what it is.
        %{
          id: entry.tmdb_id,
          type: entry.type,
          season: entry.season,
          title: season_title(entry.title, entry.season),
          year: Tmdb.year(entry.date),
          poster: nil,
          overview: nil,
          vote: nil,
          popularity: nil,
          seconds: nil
        }
    end
  end

  # How long this entry is, from the details the list already fetched — so the
  # running time of a 207-title franchise costs nothing beyond what opening it
  # costs anyway. nil where TMDB doesn't say, which the header owns up to
  # rather than quietly under-counting.
  defp entry_runtime(%{"runtime" => minutes}, %{type: "movie"}) when is_integer(minutes) and minutes > 0,
    do: minutes * 60

  defp entry_runtime(details, %{type: "tv", season: season}) do
    case {episode_minutes(details), episodes_in(details, season)} do
      {minutes, count} when is_integer(minutes) and is_integer(count) and minutes > 0 and count > 0 ->
        minutes * 60 * count

      _ ->
        nil
    end
  end

  defp entry_runtime(_details, _entry), do: nil

  defp episode_minutes(%{"episode_run_time" => [minutes | _]}) when is_integer(minutes) and minutes > 0,
    do: minutes

  defp episode_minutes(%{"last_episode_to_air" => %{"runtime" => minutes}}) when is_integer(minutes) and minutes > 0,
    do: minutes

  defp episode_minutes(_details), do: nil

  # A franchise entry is either a whole series or one of its seasons.
  defp episodes_in(details, nil), do: details["number_of_episodes"]

  defp episodes_in(details, season) do
    (details["seasons"] || [])
    |> Enum.find(&(&1["season_number"] == season))
    |> case do
      %{"episode_count" => count} -> count
      _ -> nil
    end
  end

  defp title_poster(:more), do: nil
  # Anything that isn't a title has no poster: the paging row, both section
  # dividers, a franchise row. Written as one guard rather than a clause per
  # sentinel, because the clause-per-sentinel version is a crash waiting for the
  # next sentinel — which is exactly how `⌄ on hold` took the page down.
  defp title_poster(row) when not is_map(row), do: nil

  # {poster, meta}: the meta is what the quality watcher needs to ask the
  # indexers about this row — including every name the title answers to, so
  # the tally counts this film's releases and not its neighbour's.
  defp title_poster(title) do
    {title.poster, %{type: title.type, id: title.id, titles: [title.title], year: title.year}}
  end

  # Exact-title matches first (newest first — a remake outranks the original),
  # then the rest by TMDB popularity. A requested year trumps both, softly
  # (±1: release dates shift between regions and announcements).
  defdelegate rank_titles(titles, query, year), to: Laev.Search, as: :rank

  # ctrl-h moves a row from one section to another, and the list on screen was
  # built with the old answer baked into it. Re-derived from the rows already in
  # hand rather than rebuilt: rebuilding means seventy TMDB lookups, and nobody
  # presses a key to wait twenty seconds. A list with no sections sorts to
  # exactly what it was — every row ranks the same and the sort is stable.
  defp rehold(items, title) do
    flipped = Map.update(title, :held, true, &(not &1))

    items
    |> Enum.map(fn item -> if item == title, do: flipped, else: item end)
    |> Enum.filter(&(&1 not in [:caught_up, :on_hold]))
    |> divide_sections()
  end

  # A header that counts something has to be asked again each time the list
  # changes underneath it, or it keeps saying 33 while showing 32.
  defp header_text(header, items) when is_function(header, 1), do: header.(items)
  defp header_text(header, _items), do: header

  # Title picker with saving: ctrl-s toggles the hovered title
  # (📌 appears immediately), cursor stays put; enter selects as usual.
  defp pick_with_save(items, header, initial \\ 0) do
    describe = fn
      :more -> describe_title_item(:more)
      :caught_up -> describe_title_item(:caught_up)
      :on_hold -> describe_title_item(:on_hold)
      t -> pin_mark(t) <> describe_title_item(t)
    end

    result =
      pick(
        items,
        describe,
        header_text(header, items) <> " · ctrl-s saves · ctrl-w watched · ctrl-h holds · ctrl-o info",
        &title_poster/1,
        initial,
        # ctrl-h rather than something free: it is the mnemonic, and Backspace
        # keeps deleting — fzf binds both to the same edit, and only ctrl-h is
        # taken here.
        ["ctrl-s", "ctrl-w", "ctrl-h", "ctrl-o"]
      )

    case result do
      nil ->
        nil

      # A divider is scenery. Any key aimed at it leaves the list exactly as it
      # was, including enter — there is nothing there to play.
      {_key, divider} when divider in [:caught_up, :on_hold] ->
        pick_with_save(items, header, Enum.find_index(items, &(&1 == divider)) || 0)

      divider when divider in [:caught_up, :on_hold] ->
        pick_with_save(items, header, Enum.find_index(items, &(&1 == divider)) || 0)

      {"ctrl-s", :more} ->
        pick_with_save(items, header, Enum.find_index(items, &(&1 == :more)) || 0)

      {"ctrl-o", :more} ->
        pick_with_save(items, header, Enum.find_index(items, &(&1 == :more)) || 0)

      {"ctrl-s", {:franchise, franchise} = row} ->
        # Pinning a franchise pins the list, not a title: it comes back on the
        # watchlist as one row that reopens the whole thing.
        Laev.Watchlist.toggle(franchise_pin(franchise))
        Laev.Sync.live_push()
        pick_with_save(items, header, Enum.find_index(items, &(&1 == row)) || 0)

      {"ctrl-w", {:franchise, _} = row} ->
        # A list isn't something you finish.
        pick_with_save(items, header, Enum.find_index(items, &(&1 == row)) || 0)

      {"ctrl-w", :more} ->
        pick_with_save(items, header, Enum.find_index(items, &(&1 == :more)) || 0)

      {"ctrl-h", row} when not is_map(row) ->
        pick_with_save(items, header, Enum.find_index(items, &(&1 == row)) || 0)

      {"ctrl-h", title} ->
        at = Enum.find_index(items, &(&1 == title)) || 0
        hold_title(title)
        Laev.Sync.live_push()
        moved = rehold(items, title)
        # Hold the cursor where it was rather than following the row: the one
        # below slides up into it, so putting three things down in a row is three
        # keypresses. Clamped, because the list can only get shorter above you.
        pick_with_save(moved, header, min(at, max(length(moved) - 1, 0)))

      {"ctrl-w", title} ->
        ctx = title_ctx(title)
        watched? = not Laev.Position.finished?(ctx)
        Laev.Position.set_watched(ctx, watched?)
        push_anime_mark(title, watched?)
        Laev.Sync.live_push()
        pick_with_save(items, header, Enum.find_index(items, &(&1 == title)) || 0)

      {"ctrl-o", {:franchise, _} = row} ->
        # Opening a reference page only means something for a title.
        pick_with_save(items, header, Enum.find_index(items, &(&1 == row)) || 0)

      {"ctrl-o", title} ->
        open_media_page(title.type, title.id, title.title)
        pick_with_save(items, header, Enum.find_index(items, &(&1 == title)) || 0)

      {"ctrl-s", title} ->
        # Pinning pre-warms the calendar cache in the background, so the
        # calendar opens instantly instead of fetching per-title on entry.
        if Laev.Watchlist.toggle(title) == :added do
          Laev.Calendar.warm(%{
            "type" => title.type,
            "tmdb_id" => title.id,
            "title" => title.title
          })
        end

        Laev.Sync.live_push()
        pick_with_save(items, header, Enum.find_index(items, &(&1 == title)) || 0)

      {nil, item} ->
        item
    end
  end

  defp pin_mark({:franchise, f}) do
    pin = franchise_pin(f)
    if Laev.Watchlist.has?(pin.type, pin.id), do: "≡ ", else: ""
  end

  defp pin_mark(t),
    do: if(Laev.Watchlist.has?(t.type, t.id), do: "≡ ", else: "")

  # A curated franchise is remembered by name; one of TMDB's own collections by
  # its id, since there is nothing in the file to look it up in later.
  defp franchise_pin(franchise) do
    case Map.get(franchise, :source) do
      :tmdb -> %{type: "collection", id: franchise.id, title: franchise.name, year: nil, poster: nil}
      _ -> %{type: "franchise", id: franchise.name, title: franchise.name, year: nil, poster: nil}
    end
  end

  defp describe_title_item(:more), do: "⋯ more results"

  # Where the shelf stops being things to watch and starts being things to wait
  # for. Dim, and wide enough to read as a line rather than a row.
  defp describe_title_item(:caught_up),
    do: faint("⌄ caught up " <> String.duplicate("─", 28))

  defp describe_title_item(:on_hold),
    do: faint("⌄ on hold " <> String.duplicate("─", 30))

  defp describe_title_item({:franchise, f}) do
    films = Enum.count(f.entries, &(&1.type == "movie"))
    shows = length(f.entries) - films
    kind = if Map.get(f, :source) == :tmdb, do: "the series", else: "curated list"

    IO.ANSI.format([
      :bright,
      "🎬 #{f.name} — #{kind}",
      :reset,
      :faint,
      "  #{franchise_makeup(films, shows)} · in release order",
      :reset
    ])
    |> IO.iodata_to_binary()
  end

  defp describe_title_item(title), do: describe_title(title)

  # "0 films · 4 TV" is noise on an all-television franchise, and so is the
  # other way round.
  defp franchise_makeup(films, shows) do
    [
      films > 0 && "#{films} #{if films == 1, do: "film", else: "films"}",
      shows > 0 && "#{shows} TV"
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  # What the list shows as watched — a position past 85% of the episode's own
  # runtime — is written down as watched, here where the real runtime is in
  # hand. The counters that scan the directory never see a runtime, so without
  # this a season reads "everything watched" on one screen and "7 of 10" on the
  # next, and never settles.
  defp reconcile_watched(episodes, ctx_of, rt_of) do
    promoted = Enum.count(episodes, &(Laev.Position.promote_finished(ctx_of.(&1), rt_of.(&1)) == :promoted))
    if promoted > 0, do: Laev.Sync.live_push()
    :ok
  end

  defp fetch_details(%{type: "movie", id: id}), do: Tmdb.movie(id)
  defp fetch_details(%{type: "tv", id: id}), do: Tmdb.tv(id)

  defp pick_episode(details, preselect) do
    seasons = Enum.filter(details["seasons"] || [], &(&1["season_number"] > 0))
    if seasons == [], do: no_sources("TMDB lists no seasons for this show")

    show = details["name"] || details["title"] || ""

    # A franchise list names the season it means, so don't ask again.
    season =
      case preselect && Enum.find(seasons, &(&1["season_number"] == preselect)) do
        nil -> pick_season(details, seasons, show)
        chosen -> chosen
      end
    season_number = season["season_number"]

    episodes =
      case Tmdb.season(details["id"], season_number) do
        {:ok, %{"episodes" => episodes}} when episodes != [] ->
          remember_season(details["id"], season_number, episodes)
        {:ok, _} -> no_sources("TMDB lists no episodes for season #{season_number}")
        {:error, reason} -> die(tmdb_error(reason, "season lookup"))
      end

    ctx_of = fn e ->
      %{type: "tv", tmdb_id: details["id"], season: season_number, episode: e["episode_number"]}
    end

    rt_of = fn e -> runtime_seconds(e["runtime"]) end
    describe = fn e -> watched_label(ctx_of.(e), describe_episode(e), rt_of.(e)) end

    reconcile_watched(episodes, ctx_of, rt_of)
    initial = first_unwatched(episodes, ctx_of, rt_of, &tmdb_aired?/1)

    episode =
      pick_episodes(episodes, describe, "#{show} S#{pad2(season_number)} — which episode?", ctx_of, rt_of, initial) ||
        back()

    {season_number, episode["episode_number"]}
  end

  # Which key the hint should name for "mark through here".
  #
  # Both are bound everywhere; only the advice changes. macOS terminals send
  # Option as a composed character rather than as Meta unless somebody has gone
  # into the settings and said otherwise, so alt-w never reaches fzf there and
  # the hint was telling Mac users to press a key that does nothing.
  @doc false
  def through_key do
    case :os.type() do
      {:unix, :darwin} -> "ctrl-g"
      _ -> "alt-w"
    end
  end

  # TMDB/AniList give episode runtime in minutes; nil when unknown (then
  # only a "done" marker counts as watched).
  defp runtime_seconds(min) when is_integer(min) and min > 0, do: min * 60
  defp runtime_seconds(_), do: nil

  # Episode picker with two watched-state shortcuts (for fixing marks and
  # bulk catch-up):
  #   ctrl-w          toggle the highlighted episode watched/unwatched
  #   alt-w / ctrl-g  mark the highlighted episode AND every earlier one —
  #                   "I've seen everything up to here" in one press
  # `ctx_of` maps an episode to its position ctx, `rt_of` to runtime seconds.
  # Reopens at the same row after a change. (ctrl-shift-w is indistinguishable
  # from ctrl-w in a terminal, so a second key carries the bulk action.)
  defp pick_episodes(items, describe, header, ctx_of, rt_of, initial) do
    hint = header <> " · ctrl-w toggles · #{through_key()} marks through here"

    case pick(items, describe, hint, nil, initial, ["ctrl-w", "alt-w", "ctrl-g"]) do
      nil ->
        nil

      {"ctrl-w", ep} ->
        ctx = ctx_of.(ep)
        Laev.Position.set_watched(ctx, not Laev.Position.watched?(ctx, rt_of.(ep)))
        push_anime_progress(ctx)
        Laev.Sync.live_push()
        reopen_episodes(items, describe, header, ctx_of, rt_of, ep)

      {key, ep} when key in ["alt-w", "ctrl-g"] ->
        index = Enum.find_index(items, &(&1 == ep)) || 0

        for e <- Enum.take(items, index + 1),
            do: Laev.Position.set_watched(ctx_of.(e), true)

        push_anime_progress(ctx_of.(ep))

        Laev.Sync.live_push()
        reopen_episodes(items, describe, header, ctx_of, rt_of, ep)

      {nil, ep} ->
        ep
    end
  end

  defp reopen_episodes(items, describe, header, ctx_of, rt_of, ep) do
    pick_episodes(items, describe, header, ctx_of, rt_of, Enum.find_index(items, &(&1 == ep)) || 0)
  end

  # A watched episode reads as a grayed-out "✓ …" line so finished vs. unseen
  # is obvious at a glance (fzf renders the ANSI because pickers pass --ansi);
  # unwatched keeps a 2-space indent so the ✓ column stays aligned.
  # Where the cursor opens: the first episode you haven't watched. Five of
  # twelve seen puts it on six, so enter starts watching instead of making you
  # walk down the list every time you come back to a show.
  #
  # It prefers one that has actually aired — being parked on next month's
  # episode is no more useful than being parked on the first. When everything
  # aired is watched it falls back to the next one due, whose row carries the
  # date; when nothing is watched at all, or everything is, it stays at the
  # top, which is where a rewatch starts.
  defp first_unwatched(items, ctx_of, rt_of, aired?) do
    unwatched = Enum.reject(items, &Laev.Position.watched?(ctx_of.(&1), rt_of.(&1)))
    target = Enum.find(unwatched, aired?) || List.first(unwatched)

    (target && Enum.find_index(items, &(&1 == target))) || 0
  end

  # An undated episode counts as available, the same way the pre-play check
  # treats it: TMDB lists plenty of them, and refusing would be worse.
  defp tmdb_aired?(%{"air_date" => date}) when is_binary(date) and date != "",
    do: date <= Date.to_iso8601(Date.utc_today())

  defp tmdb_aired?(_episode), do: true

  defp watched_label(ctx, text, runtime_s) do
    if Laev.Position.watched?(ctx, runtime_s) do
      IO.iodata_to_binary(IO.ANSI.format_fragment([:faint, "✓ ", text, :reset]))
    else
      "  " <> text
    end
  end

  defp find_sources(query, torrentio) do
    IO.puts(:stderr, "searching sources: #{query}")
    opts = if torrentio, do: [backend: :apibay, torrentio: torrentio], else: [backend: :apibay]

    case Sources.search(query, Keyword.put(opts, :report, true)) do
      {:ok, [], report} ->
        say_failed(Keyword.get(report, :failed, []))
        no_sources("no sources found for \"#{query}\"")

      {:ok, sources, report} ->
        say_failed(Keyword.get(report, :failed, []))
        sources

      {:error, reason} ->
        no_sources("source search failed: #{inspect(reason)}")
    end
  end

  # Every play writes to Resume and Position, so the pickers already know what
  # you've seen — they just never said so outside the episode lists. A finished
  # film goes faint with a ✓, exactly like a watched episode; anything started
  # and not finished says where you left off. Shows are never greyed: laev
  # can't tell a finished series from one you stopped watching, and guessing
  # wrong would hide something you meant to continue.
  defp describe_title(t) do
    kind = if t.type == "tv", do: "series", else: "movie"
    rating = if t.vote && t.vote > 0, do: " · ★ #{Float.round(t.vote * 1.0, 1)}"
    # A row that already knows exactly where it stands says so; everything else
    # falls back to counting what laev has marked.
    progress = t[:note] || seasons_watched(t)

    text = "#{t.title} (#{t.year || "?"}) · #{kind}#{rating}#{watch_progress(t)}#{faint(progress)}#{quality_badge(t)}"

    if seen?(t),
      do: IO.iodata_to_binary(IO.ANSI.format_fragment([:faint, "✓ ", text, :reset])),
      else: text
  end

  # What the indexers had last time this title was looked at. Read from disk
  # only — the list must never wait on a search — so it is blank the first
  # time and there from then on, which is also how "finally out in HD" shows
  # up: the tally is re-taken every six hours.
  defp quality_badge(%{type: type, id: id}) when is_integer(id) do
    case Laev.Quality.badge(Laev.Quality.cached(type, id)) do
      nil -> ""
      badge -> " · " <> badge
    end
  end

  defp quality_badge(_title), do: ""

  defp entry_badge(%{"type" => type, "tmdb_id" => id}), do: quality_badge(%{type: type, id: id})
  defp entry_badge(_entry), do: ""

  # Putting something down, which is neither finished nor in progress. For a show
  # that is laev's own record; for an anime it is MyAnimeList's status, because
  # that is where anime lives — pushed under the same setting that scrobbles what
  # you watch, and written to the local copy too so the page is right now rather
  # than at the next import.
  defp hold_title(%{mal_id: mal_id}) when is_integer(mal_id) do
    held? = Laev.Anime.get(mal_id)[:status] == "on_hold"
    status = if held?, do: "watching", else: "on_hold"
    Laev.Anime.set_status(mal_id, status)
    push_anime_status(mal_id, status)
    :ok
  end

  defp hold_title(%{type: type, id: id}) when type in ["movie", "tv"] and is_integer(id) do
    Laev.Holds.toggle(type, id)
    :ok
  end

  defp hold_title(_title), do: :ok

  defp push_anime_status(mal_id, status) do
    if Laev.MAL.authenticated?() and Config.mal_scrobble?() do
      Laev.Scope.spawn(fn -> Laev.MAL.set_status(mal_id, status) end)
    end

    :ok
  end

  # Marking an anime watched here says so on MyAnimeList too — that is the list
  # that holds anime, and laev already updates it as you watch, under the same
  # setting (LAEV_MAL_SCROBBLE). Unmarking puts it back to *watching* with the
  # count it has, so the two never disagree about something you just said.
  #
  # Off the keypress's path: a list that waits on an HTTP round trip to redraw is
  # a list that stutters.
  defp push_anime_mark(%{mal_id: mal_id}, watched?) when is_integer(mal_id) do
    if Laev.MAL.authenticated?() and Config.mal_scrobble?() do
      episodes = anime_marks() |> Map.get(mal_id, 0)
      total = Laev.Anime.episodes(mal_id)

      Laev.Scope.spawn(fn ->
        {count, cap} = if watched?, do: {total || episodes, total}, else: {episodes, nil}

        case Laev.MAL.set_progress(mal_id, count, cap) do
          {:ok, fields} -> adopt_list_status(mal_id, fields)
          _ -> :ok
        end
      end)
    end

    :ok
  end

  defp push_anime_mark(_title, _watched?), do: :ok

  defp learned_total(mal_id) do
    case Laev.Anime.learn(mal_id) do
      %{} = fields -> fields[:episodes]
      _ -> nil
    end
  end

  @doc false
  # Ticking episodes here is the same act as watching them, so it goes up to
  # MyAnimeList the same way — and it did not, which is why a series ticked
  # through in the terminal sat on the site saying "watching, 3 of 26". The
  # count is whatever is marked now, with the total alongside it, so the last
  # episode flips the entry to completed rather than leaving it watching
  # forever.
  def push_anime_progress(ctx) do
    mal_id = ctx[:mal_id]

    if is_integer(mal_id) and Laev.MAL.authenticated?() and Config.mal_scrobble?() do
      count = Laev.Position.anime_marks() |> Map.get(mal_id, 0)
      # Asked for where it isn't already known: without a total, the last
      # episode of a series looks like any other and the entry stays "watching"
      # forever — which is the whole complaint.
      total = Laev.Anime.episodes(mal_id) || learned_total(mal_id)

      if count > 0 do
        Laev.Scope.spawn(fn ->
          case Laev.MAL.set_progress(mal_id, count, total) do
            {:ok, fields} -> adopt_list_status(mal_id, fields)
            _ -> :ok
          end
        end)
      end
    end

    :ok
  end






  # A row carrying a MAL id is an anime row, and its mark belongs on the MAL
  # entry — the same key the list import and playback both write.
  defp title_ctx(%{mal_id: mal_id} = title) when is_integer(mal_id),
    do: %{type: title[:type], tmdb_id: title[:id], season: nil, episode: nil, mal_id: mal_id}

  defp title_ctx(%{type: type, id: id}) when type in ["movie", "tv"] and is_integer(id),
    do: %{type: type, tmdb_id: id, season: nil, episode: nil}

  defp title_ctx(_), do: %{type: nil, tmdb_id: nil, season: nil, episode: nil}

  # Where you left off, for something already started — the episode you reached
  # for a series, the timestamp for a film. Nothing for a title you've never
  # played, and nothing for a finished one (its position reads as done).
  defp watch_progress(%{type: type, id: id}) when is_integer(id) do
    case Laev.Resume.get(type, id) do
      nil ->
        ""

      resume ->
        case Laev.Position.resume_at(entry_ctx(resume)) do
          nil -> entry_ep(resume)
          at -> entry_ep(resume) <> " · at #{at}"
        end
    end
  end

  defp watch_progress(_), do: ""

  # How much of a show is behind you, for a row that can't say "watched".
  #
  # A series you have seen two seasons of is neither unwatched nor finished, and
  # the list used to show it exactly like one never started. Where laev knows how
  # long a season was it says how many are complete; where it doesn't — a show
  # imported but never opened here — it counts the episodes instead, which is
  # true either way.
  defp seasons_watched(%{type: "tv", id: id} = title) when is_integer(id) do
    case Map.get(marks_by_show(), {"tv", id}) do
      nil ->
        anime_watched_note(title)

      seasons ->
        complete = Enum.count(seasons, fn {season, marked} -> complete_season?(id, season, marked) end)
        episodes = seasons |> Map.values() |> Enum.sum()

        cond do
          complete > 0 -> " · #{complete} season#{if complete > 1, do: "s"} watched"
          episodes > 0 -> " · #{episodes} episode#{if episodes > 1, do: "s"} watched"
          true -> ""
        end
    end
  end

  defp seasons_watched(%{type: "movie"} = title), do: anime_watched_note(title)
  defp seasons_watched(_title), do: ""




  defp faint(""), do: ""
  defp faint(text), do: IO.iodata_to_binary(IO.ANSI.format_fragment([:faint, text, :reset]))

  # The season list had no idea where you were: a season watched end to end
  # looked exactly like one never started, on the screen whose entire job is
  # telling you which is which. It says so now, and ctrl-w marks one off the way
  # every other list lets you.
  defp pick_season(details, seasons, show, initial \\ nil) do
    describe = &describe_season(details["id"], &1)
    hint = "#{show} — which season? · ctrl-w marks one watched"
    initial = initial || first_unwatched_season(details["id"], seasons)

    case pick(seasons, describe, hint, nil, initial, ["ctrl-w"]) do
      nil ->
        back()

      {"ctrl-w", season} ->
        toggle_season_watched(details["id"], season)
        pick_season(details, seasons, show, Enum.find_index(seasons, &(&1 == season)) || 0)

      {nil, season} ->
        season
    end
  end

  defp describe_season(tmdb_id, s) do
    number = s["season_number"]
    count = if s["episode_count"], do: " · #{s["episode_count"]} episodes"
    {watched, aired} = season_progress(tmdb_id, number, s["episode_count"])
    text = "S#{pad2(number)} #{s["name"]}#{count}"

    cond do
      aired > 0 and watched >= aired ->
        IO.iodata_to_binary(IO.ANSI.format_fragment([:faint, "✓ ", text, :reset]))

      watched > 0 ->
        text <> IO.iodata_to_binary(IO.ANSI.format_fragment([:faint, " · #{watched} watched", :reset]))

      true ->
        "  " <> text
    end
  end

  # The cursor opens on the season you would continue — the first one not watched
  # through, partial ones included — the way the episode list already opens on
  # the next episode. Nobody arrows back to season one of a show they are three
  # seasons into; and with everything behind you, the last season is the one to
  # be standing in.
  @doc false
  def first_unwatched_season(tmdb_id, seasons) do
    Enum.find_index(seasons, fn season ->
      {watched, aired} = season_progress(tmdb_id, season["season_number"], season["episode_count"])
      aired == 0 or watched < aired
    end) || max(length(seasons) - 1, 0)
  end

  # How much of a season is behind you: episodes marked watched, out of the ones
  # that have aired. The aired count is what laev recorded the last time it
  # looked at the season; TMDB's episode_count stands in for a season it has
  # never opened, which counts unaired episodes and so only ever understates
  # progress — better than claiming a half-watched season is finished.
  defp season_progress(tmdb_id, season, episode_count) do
    aired = Laev.Seasons.aired(tmdb_id, season) || episode_count || 0

    watched =
      if aired > 0 do
        Enum.count(1..aired, fn episode ->
          Laev.Position.finished?(%{type: "tv", tmdb_id: tmdb_id, season: season, episode: episode})
        end)
      else
        0
      end

    {watched, aired}
  end

  # ctrl-w on a season: all of it, or none of it. Marks every aired episode,
  # since that is what the greying reads — there is no season-level flag, and
  # inventing one would leave two places to disagree about the same fact.
  #
  # Asks TMDB how much has aired unless laev already knows, because the count on
  # the season list includes episodes that haven't come out — marking a season
  # watched should not quietly tick off next month's finale. One request, on a
  # key the user pressed deliberately, and the answer is kept for the display.
  defp toggle_season_watched(tmdb_id, season) do
    number = season["season_number"]

    if is_nil(Laev.Seasons.aired(tmdb_id, number)) do
      with {:ok, %{"episodes" => episodes}} when episodes != [] <- Tmdb.season(tmdb_id, number),
           do: remember_season(tmdb_id, number, episodes)
    end

    {watched, aired} = season_progress(tmdb_id, number, season["episode_count"])
    mark? = not (aired > 0 and watched >= aired)

    if aired > 0 do
      Enum.each(1..aired, fn episode ->
        Laev.Position.set_watched(%{type: "tv", tmdb_id: tmdb_id, season: number, episode: episode}, mark?)
      end)

      Laev.Sync.live_push()
    end

    :ok
  end

  defp describe_episode(e) do
    # days_until is empty for past dates, so aired episodes show just the
    # date and unaired ones get the countdown — same as the anime picker.
    date = if e["air_date"] not in [nil, ""], do: " · #{e["air_date"]}#{days_until(e["air_date"])}"
    "E#{pad2(e["episode_number"])} #{e["name"]}#{date}"
  end

  defp days_until(iso_date) do
    case Date.from_iso8601(iso_date) do
      {:ok, date} ->
        case Date.diff(date, Date.utc_today()) do
          0 -> " · today!"
          1 -> " · tomorrow"
          n when n > 1 -> " · in #{n}d"
          _ -> ""
        end

      _ ->
        ""
    end
  end

  defp pad2(n), do: String.pad_leading("#{n}", 2, "0")

  # Probe sources on RD one page at a time and only offer the ones that
  # actually play. A playable entry carries its resolved stream, so Enter
  # plays instantly. Playable finds carry over between pages; probing more
  # is an explicit picker choice, not an endless background churn.
  @probe_page 8

  # The progress a terminal play reports through: the clock starts before the
  # search, because "searching 0.8s" measured from the end of searching is not
  # a measurement of anything.
  #
  # Events come back as messages, which is the only shape that works here —
  # the probing runs its tasks in the caller, so nothing can be printed from
  # this process while it happens. They are folded and said in one line at the
  # end, where they explain the wait that just happened.
  #
  # `LAEV_PROGRESS=on` prints each event as it arrives instead, from whichever
  # process reports it.
  defp play_progress do
    parent = self()
    # Read straight from the environment rather than registered as a setting:
    # this is a trace for working out where a slow play went, not something to
    # offer anybody in the settings screen.
    loud? = System.get_env("LAEV_PROGRESS") in ["on", "1", "true"]

    progress =
      Laev.Progress.new(fn event ->
        if loud?, do: IO.puts(:stderr, faint("  · #{event.at_ms}ms #{inspect(Map.delete(event, :at_ms))}"))
        send(parent, {:laev_progress, event})
      end)

    # Kept here as well as passed along: the end of a play — `finish_play/4` —
    # is reached from four places that no longer have the options the search
    # was given, and the last event is the one that turns "checking 8/8" into
    # "checked 8 in 1.5s". A play is one process in the terminal, which is what
    # makes this the right place for it and not a global.
    Process.put(:laev_progress, progress)
    progress
  end

  defp current_progress, do: Process.get(:laev_progress)

  # Everything the play has reported so far, folded into the one line that says
  # where the wait went. Drained rather than watched, because this process was
  # busy doing the work the events are about.
  defp progress_line(line \\ Laev.Progress.Line.new()) do
    receive do
      {:laev_progress, event} -> progress_line(Laev.Progress.Line.update(line, event))
    after
      0 -> line
    end
  end

  # Where the wait went, in one line, before the player opens. Said once and
  # only when there is something to say: a play served from a release already
  # in the account has no stages worth a sentence.
  defp say_progress do
    Laev.Progress.stage(current_progress(), :playing)
    Process.delete(:laev_progress)

    case progress_line() |> Laev.Progress.Line.render() do
      "" -> :ok
      line -> IO.puts(:stderr, faint("  " <> line))
    end
  end

  # Late arrivals from a search that answered early, taken into the list before
  # the next page is chosen — so starting sooner costs nothing in sources.
  defp with_late_arrivals(sources) do
    receive do
      {:late_sources, more} -> with_late_arrivals(Sources.rank(sources ++ more))
    after
      0 -> sources
    end
  end

  defp probe_and_pick(sources, rd_opts, ctx, playable_so_far \\ [], sub_task \\ nil)

  defp probe_and_pick([], _rd_opts, _ctx, [], _sub_task) do
    no_sources("no playable sources — try another title or release")
  end

  defp probe_and_pick(sources, rd_opts, ctx, playable_so_far, sub_task) do
    check_subscription()
    sources = sources |> with_late_arrivals() |> within_ceiling()

    # Auto-pick does not need a page.
    #
    # The pick is the best-ranked source that resolved, within the ceiling —
    # so probing eight and taking the head of them and probing them in order
    # until one answers choose the same release. The page cost about
    # forty-eight Real-Debrid requests and the wall time of its slowest
    # member, to decide something the first answer already decided.
    #
    # The page is still what the picker is made of, so asking for the list
    # comes back here with manual_pick? set and gets one.
    if auto_pick?(ctx, playable_so_far) do
      auto_play(sources, rd_opts, ctx)
    else
      do_probe_and_pick(sources, rd_opts, ctx, playable_so_far, sub_task)
    end
  end

  # Every source about to be tried goes through the same subscription, so the
  # one question worth asking is asked before the first of them rather than
  # answered fifty times over. Checked once a day — see `Laev.Account`, which
  # re-checks when the date turns so a session left open overnight can't go on
  # trusting yesterday's answer.
  defp check_subscription do
    case Laev.Account.ensure() do
      {:expired, detail} ->
        no_sources(
          "your debrid subscription isn't active — " <>
            detail <> ". Renew it, then run `laev doctor` to check."
        )

      _ ->
        :ok
    end
  end

  # Strict mode only. Normally nothing is filtered: every release is found and
  # listed, and the ceiling decides which one starts by itself — so the 4K you
  # didn't want automatically is still there under "try another source". Strict
  # drops the higher ones before anything is checked, for people who will never
  # watch them and would rather not spend the check.
  defp within_ceiling(sources) do
    cap = Config.max_resolution()

    if Config.strict_resolution?() and cap do
      case Sources.at_most(sources, cap) do
        # Everything was over the line. Saying so beats an empty list that
        # looks like the film has no sources at all.
        [] when sources != [] ->
          no_sources("nothing at #{resolution_label(cap)} or below — #{length(sources)} found above it " <>
                       "(Settings → only list sources within the ceiling)")

        kept ->
          kept
      end
    else
      sources
    end
  end

  # --auto: no source picker — walk the ranked list and play the first
  # source that actually resolves (RD.resolve_best stops at the first hit,
  # so nothing beyond it is probed).
  # Auto unless somebody has asked to choose — `--auto` forces it, the setting
  # is on by default, and anything already probed means we are partway through a
  # picker rather than starting a play.
  defp auto_pick?(ctx, playable_so_far) do
    playable_so_far == [] and
      (Process.get(:laev_auto) || (Config.auto_source?() and not manual_pick?(ctx)))
  end

  defp auto_play(sources, rd_opts, ctx) do
    sub_task = if Process.get(:laev_mode, :play) == :play, do: start_subtitle_task(ctx)
    IO.puts(:stderr, "auto — best source first…")

    notify = fn
      {:trying, name} ->
        IO.puts(:stderr, "  → #{String.slice(name, 0, 70)}")

      # Said rather than silent: two things are now being checked at once, and
      # the reason is that the first one is taking its time.
      {:hedging, name} ->
        IO.puts(:stderr, IO.ANSI.format([:faint, "  → also trying #{String.slice(name, 0, 56)}", :reset]))

      {:skipped, name, reason} ->
        IO.puts(:stderr, "  ✗ #{String.slice(name, 0, 55)} — #{unplayable_reason(reason)}")
    end

    case Providers.resolve_best(sources, Keyword.put(rd_opts, :notify, notify)) do
      {:ok, stream, source, _skipped} ->
        # What was not tried is remembered, so "try another source" opens a
        # picker and checks a page then — rather than a page being checked
        # every time on the chance that somebody might ask.
        save_probe_state(ctx, [{source, stream}], Enum.reject(sources, &(&1.hash == source.hash)), rd_opts)
        finish_play(ctx, source, stream, sub_task)

      {:error, {:all_failed, _skipped}} ->
        if sub_task, do: Task.shutdown(sub_task, :brutal_kill)
        no_sources("no playable sources — try again without --auto to see the full list")
    end
  end

  defp do_probe_and_pick(sources, rd_opts, ctx, playable_so_far, sub_task) do
    # Fetch subtitles in the background while sources are being probed, so
    # the network round-trips overlap instead of delaying the mpv launch.
    sub_task = sub_task || start_subtitle_task(ctx)
    # Quality-diverse page: some of every resolution tier gets probed up
    # front, so picking 1080p never requires wading through all the 4Ks.
    {page, rest} = Sources.probe_page(sources, @probe_page)

    IO.puts(
      :stderr,
      "checking #{length(page)} sources (#{length(rest)} more unchecked)…"
    )

    parent = self()

    notify = fn {:result, index, source, result} ->
      case result do
        {:ok, stream} ->
          IO.puts(:stderr, "  ✓ #{source.name}#{provider_tag(stream)}")
          send(parent, {:playable, index, source, stream})

        {:error, reason} ->
          IO.puts(:stderr, "  ✗ #{source.name} — #{unplayable_reason(reason)}")
      end
    end

    Providers.probe_sources(Enum.with_index(page), Keyword.put(rd_opts, :notify, notify))
    # Global re-rank on every page: appended pages would otherwise stack
    # below earlier finds (a page-2 4K under a page-1 720p).
    # Track languages are read here, in one concurrent batch, because ranking
    # uses them — a release you can watch with your subtitles must not sink as
    # wrong-language before the list is ordered.
    probed =
      collect_playable()
      |> Providers.attach_tracks()
      |> Enum.map(fn {source, stream} -> {with_track_langs(source, stream), stream} end)

    playable = Sources.rank_playable(playable_so_far ++ probed)

    case {playable, rest} do
      {[], []} ->
        no_sources("no playable sources — try another title or release")

      {[], rest} ->
        IO.puts(:stderr, "none playable yet — checking the next page…")
        probe_and_pick(rest, rd_opts, ctx, [], sub_task)

      {playable, rest} ->
        offer_playable(playable, rest, rd_opts, ctx, sub_task)
    end
  end

  # The source picker over already-probed results. The probe session is
  # remembered per title (process-local), so "try another source" from the
  # post-play menu comes straight back here — every checked source still
  # listed, "check more" continuing from the unprobed remainder — instead
  # of re-searching and re-probing the same pages.
  # With auto-source on, the list is still built — probed, track languages read,
  # ranked — and then the top of it is simply played. Everything that made the
  # list stays remembered, so "try another source" opens exactly the picker this
  # skipped, with nothing re-probed.
  #
  # Not once the user has asked to choose for this episode, though: "try another
  # source" and "check more sources" both mean "show me the list", and playing
  # the same best pick again in answer to that is no answer at all. Remembered
  # per episode, so the next one still starts by itself.
  defp offer_playable([_best | _] = playable, rest, rd_opts, ctx, sub_task) do
    save_probe_state(ctx, playable, rest, rd_opts)

    case Config.auto_source?() and not manual_pick?(ctx) && auto_choice(playable, resolution_cap(ctx)) do
      {:play, pick, note} ->
        play_best(pick, note, playable, ctx, sub_task)

      {:ask, reason} ->
        IO.puts(:stderr, IO.ANSI.format([:yellow, "  #{reason} — pick one yourself:", :reset]))
        offer_picker(playable, rest, rd_opts, ctx, sub_task)

      _ ->
        # Asking for the list after auto played means asking for a list, and
        # the auto path only checked the one it played — so the page is checked
        # now rather than offering a list of one and a button to get the rest.
        if length(playable) <= 1 and rest != [] do
          do_probe_and_pick(rest, rd_opts, ctx, playable, sub_task)
        else
          offer_picker(playable, rest, rd_opts, ctx, sub_task)
        end
    end
  end

  defp offer_playable(playable, rest, rd_opts, ctx, sub_task),
    do: offer_picker(playable, rest, rd_opts, ctx, sub_task)

  defp manual_pick?(ctx), do: ctx && Process.get({:laev_manual, sources_key(ctx)}, false)
  defp mark_manual_pick(ctx), do: ctx && Process.put({:laev_manual, sources_key(ctx)}, true)

  defp play_best({source, stream}, note, playable, ctx, sub_task) do
    IO.puts(
      :stderr,
      IO.ANSI.format([
        :faint,
        "  best of #{length(playable)}#{note}: ",
        :reset,
        String.slice(source.name, 0, 64),
        :faint,
        "  (⇄ try another source to change it)",
        :reset
      ])
    )

    finish_play(ctx, source, stream, sub_task)
  end

  # The best release you actually want: the top of the ranked list that is not
  # above the ceiling. An untagged release passes, since refusing everything
  # whose name doesn't say 2160p would throw away most of the list.
  #
  # When nothing fits — a new film that is 4K-only for a week — the smallest
  # thing above it is played rather than nothing, and the line says so, because
  # silently ignoring the ceiling is how you end up waiting on an 86GB remux you
  # explicitly asked not to be given.
  @doc false
  # Public only so the suite can hold it to account: this is what decides what
  # plays when nobody is asked.
  #
  # Two things it will not start on your behalf, both for the same reason —
  # starting the wrong file wastes more of your evening than being asked does:
  #
  #   * anything above the ceiling. A 4K-only release the week a film lands is
  #     exactly what someone capped at 1080p does not want begun for them.
  #   * a cam rip, at any resolution. A phone pointed at a screen is not a
  #     quality tier, and "1080p" in its name doesn't make it watchable.
  #
  # In both cases the full list is shown instead, which is where the answer
  # actually is: either the 4K you'll take anyway, or the confirmation that
  # nothing decent exists yet.
  def auto_choice(playable, cap) do
    usable =
      Enum.filter(playable, fn {source, _stream} ->
        Sources.resolution_at_most?(source.resolution, cap) and source.source != "CAM"
      end)

    cond do
      usable != [] -> {:play, hd(usable), note_for(cap)}
      Enum.all?(playable, fn {source, _} -> source.source == "CAM" end) -> {:ask, "nothing but cam rips so far"}
      true -> {:ask, "nothing at #{resolution_label(cap)} or below"}
    end
  end

  defp note_for(nil), do: ""
  defp note_for(cap), do: " at #{resolution_label(cap)} or below"

  defp resolution_label("2160p"), do: "4K"
  defp resolution_label(resolution), do: resolution

  defp offer_picker(playable, rest, rd_opts, ctx, sub_task) do
    items = if rest == [], do: playable, else: playable ++ [:more]

    case pick(items, &describe_playable/1, "which source? (all checked + playable)") do
      nil ->
        if sub_task, do: Task.shutdown(sub_task, :brutal_kill)
        back()

      :more ->
        mark_manual_pick(ctx)
        probe_and_pick(rest, rd_opts, ctx, playable, sub_task)

      {source, stream} ->
        remember_resolution(ctx, source)
        finish_play(ctx, source, stream, sub_task)
    end
  end

  defp save_probe_state(nil, _playable, _rest, _rd_opts), do: :ok

  # Kept so "try another source" doesn't re-probe, but not kept forever: a
  # release that resolved an hour ago may be a takedown by now.
  defp save_probe_state(ctx, playable, rest, rd_opts),
    do: SessionCache.put({:laev_sources, sources_key(ctx)}, {playable, rest, rd_opts})

  defp sources_key(ctx), do: {ctx.type, ctx.tmdb_id, ctx[:season], ctx[:episode]}

  defp finish_play(ctx, source, stream, sub_task) do
    say_progress()

    case Process.get(:laev_mode, :play) do
      :download ->
        if sub_task, do: Task.shutdown(sub_task, :brutal_kill)
        download_stream(stream)

      :play ->
        Player.play(
          ctx,
          stream.url,
          await_subtitles(sub_task) ++ position_args(ctx, stream.filename) ++ Laev.Skip.script_args()
        )

        Laev.NowPlaying.mark(ctx, stream)
        save_resume(ctx, source)
        track_playback(ctx)

        IO.puts(:stderr, "playing in mpv: #{stream.filename}")

        binge? = Process.get(:laev_binge) || Config.autoplay?()

        if binge? and ctx && is_integer(ctx.episode),
          do: binge_wait(ctx),
          else: post_play_menu(ctx, stream)
    end
  end

  # ── binge mode (auto-next on episode end) ─────────────────────────
  # laev stays alive watching the position file the Lua tracker writes:
  # "done" (mpv hit eof) → countdown → next episode, auto-picked. A stale
  # file (no save for 25s while the tracker saves every 5s) means the user
  # closed mpv mid-episode — binge ends quietly.

  defp binge_wait(ctx) do
    IO.puts(
      :stderr,
      IO.ANSI.format([
        :faint,
        "binge mode: next episode starts when this one ends (Ctrl-C quits laev, mpv keeps playing)",
        :reset
      ])
    )

    watch_for_eof(ctx, System.os_time(:second))
  end

  defp watch_for_eof(ctx, started_at) do
    Process.sleep(3_000)

    cond do
      Laev.Position.finished?(ctx) ->
        countdown_next(ctx)

      stale?(ctx, started_at) ->
        IO.puts(:stderr, "mpv closed mid-episode — leaving binge mode")

      true ->
        watch_for_eof(ctx, started_at)
    end
  end

  # No position save for 25s (tracker writes every 5s) = mpv is gone. The
  # started_at grace period covers mpv's startup before the first save.
  defp stale?(ctx, started_at) do
    now = System.os_time(:second)

    case Laev.Position.last_saved_at(ctx) do
      nil -> now - started_at > 60
      mtime -> now - mtime > 25
    end
  end

  defp countdown_next(ctx) do
    case next_target(ctx) do
      nil ->
        mark_series_if_done(ctx, nil)
        IO.puts(:stderr, "\n  ✓ that was the last episode available — binge complete")

      next ->
        preview = %{ctx | season: next.season, episode: next.episode}
        IO.puts(:stderr, "")

        for n <- 10..1//-1 do
          IO.write(:stderr, "\r  ⚡ next: #{playing_desc(preview)} in #{n}s… (Ctrl-C stops) ")
          Process.sleep(1_000)
        end

        IO.puts(:stderr, "")
        Process.put(:laev_auto, true)
        play_to(ctx, next)
    end
  end

  # ── post-play controls (mov-cli style) ────────────────────────────
  # mpv runs detached, so instead of exiting we stay on a control screen
  # while the video plays: chain into the next episode, replay, go back to
  # picking, or quit. Esc/quit leaves mpv running.

  defp post_play_menu(nil, _stream), do: :ok

  defp post_play_menu(ctx, stream) do
    if tty?() do
      clear_screen()

      IO.puts(
        :stderr,
        IO.ANSI.format([
          "\n  ▶ ",
          :bright,
          "Now Playing",
          :reset,
          ": ",
          :cyan,
          playing_desc(ctx),
          :reset,
          "\n"
        ])
      )

      # The launch-time stinger alert gets wiped by this screen — repeat it
      # here, where it stays visible for the whole watch. Cache-warm by the
      # pre-launch task, so this never waits on TMDB.
      case Laev.Skip.stinger_parts(ctx) do
        [] ->
          :ok

        parts ->
          IO.puts(
            :stderr,
            IO.ANSI.format([
              :yellow,
              "  🎬 #{Laev.Skip.stinger_label(parts)}",
              :reset,
              :faint,
              " — worth staying through the credits\n",
              :reset
            ])
          )
      end

      episodic? = is_integer(ctx.episode)
      next = if episodic?, do: next_target(ctx)
      if episodic?, do: mark_series_if_done(ctx, next)

      # The list this came from, if it came from one: a franchise or collection
      # the title itself belongs to...
      list = browse_list(ctx)
      # ...and, separately, the list it was *picked* from — the search results,
      # Saved, the Watchlist. Those are not derivable from the title, so they
      # are remembered when the pick happens (`Laev.Nav.mark_list/2`).
      origin = Laev.Nav.list()

      # Nothing left in this show? Then the next thing is the next entry in the
      # list this came from — the point of a curated list is watching it in
      # order, and leaving the player to go and find season three by hand is
      # exactly what it was meant to save you.
      onward = if is_nil(next), do: next_in_list(ctx, onward_list(ctx))

      items =
        List.flatten([
          if(next, do: [{:next, "⏭  #{next.label}"}], else: []),
          if(onward, do: [{:onward, "⏭  next in #{onward.list} — #{onward.entry.title}"}], else: []),
          # Next is one answer; the list is the question. Watching Toy Story 2
          # does not mean Toy Story 3 is what you want tonight, and the row
          # above is the only way back into the list you came from without
          # leaving the player and finding it again by hand.
          if(list, do: [{:list, "≡  #{list.name} — pick another from the list"}], else: []),
          if(origin, do: [{:origin, "≡  back to #{origin.name}"}], else: []),
          {:play, "▶  play — from where you stopped"},
          # The two ratings sit either side of the browser row on purpose. Next
          # to each other, "this episode" and "the whole series" are one careless
          # keypress apart, and that mistake is invisible until you look at your
          # ratings weeks later.
          # Shown whether or not you're linked, dimmed when you aren't: a feature
          # nobody can see is a feature nobody has, and "log in" is a better
          # answer to a keypress than silence is.
          [{:tmdb_rate, rating_row("rate #{if episodic?, do: "this episode", else: "it"} on TMDB")}],
          if(ctx[:anime],
            do: [{:mal_open, "★  open in MyAnimeList — in browser"}],
            else: [{:imdb, "★  open in IMDb — in browser"}]
          ),
          # Always, not only on a finale: deciding what you make of a show as a
          # whole isn't something that only happens on its last episode. Anime
          # is scored where anime is scored — MAL holds the list the score
          # belongs to, and it is the series it scores, never the episode.
          cond do
            ctx[:anime] and Laev.MAL.configured?() ->
              [{:mal_rate, mal_rating_row(mal_rate_label(ctx))}]

            ctx.type == "tv" ->
              [{:tmdb_rate_series, rating_row("rate the whole series on TMDB")}]

            true ->
              []
          end,
          {:switch, "⇄  try another source"},
          if(episodic? and ctx.episode > 1, do: [{:previous, "⏮  previous episode"}], else: []),
          # ≡ rather than ☰, and ⇉ rather than ⚡: both of those are East-Asian
          # Wide, so they take two cells where every other glyph here takes one
          # and their rows sit a column further right than the rest.
          if(episodic?, do: [{:select, "≡  episodes — choose another"}], else: []),
          if(next, do: [{:binge, "⇉  autoplay — chain next episodes"}], else: []),
          if(episodic?,
            do: [{:search, "⌕  search — find something else"}],
            else: [{:select, "⌕  search — find something else"}]
          ),
          {:home, "⌂  home — back to the menu (keeps playing)"},
          {:quit, "✕  quit"}
        ])

      case pick(items, &elem(&1, 1), "what next? · esc goes back to the menu") do
        {:next, _} -> play_to(ctx, next)
        {:onward, _} -> play_next_in_list(onward.entry)

        {:origin, _} ->
          # Esc inside it comes back here, the same as every other list row.
          screen(fn -> post_play_menu(ctx, stream) end)
          origin.open.()

        {:list, _} ->
          # Esc anywhere inside the list comes back here, so going to look is
          # free — the same way every other screen that opens a list behaves.
          screen(fn -> post_play_menu(ctx, stream) end)

          case franchise_screen(list, fn -> post_play_menu(ctx, stream) end) do
            title when is_map(title) -> play_title(title)
            other -> other
          end

        {:binge, _} ->
          Process.put(:laev_binge, true)
          binge_wait(ctx)
        {:play, _} -> reopen(ctx, stream)
        {:switch, _} -> switch_source(ctx)
        {:previous, _} -> play_adjacent(ctx, -1)
        {:select, _} -> reselect(ctx)
        {:imdb, _} ->
          open_imdb(ctx)
          post_play_menu(ctx, stream)
        {:mal_open, _} ->
          open_mal(ctx)
          post_play_menu(ctx, stream)
        {:mal_rate, _} ->
          if Laev.MAL.authenticated?(), do: rate_on_mal(ctx), else: explain_mal_login()
          post_play_menu(ctx, stream)

        {:tmdb_rate, _} ->
          if Tmdb.account?(), do: rate_on_tmdb(ctx), else: explain_tmdb_login()
          post_play_menu(ctx, stream)

        {:tmdb_rate_series, _} ->
          if Tmdb.account?(), do: rate_series_on_tmdb(ctx), else: explain_tmdb_login()
          post_play_menu(ctx, stream)
        {:search, _} -> menu_search()
        # Home is home, not one step towards it. `back/0` pops a single screen
        # and runs it, so this row did exactly what esc does on the line below
        # — from a play reached through search → results, "home" landed back on
        # the results. `main_menu/0` clears the stack itself, which is what
        # makes it the way home from however deep this is.
        {:home, _} -> main_menu()
        {:quit, _} -> quit_laev()
        # Esc backs out a level here like it does everywhere else, rather than
        # ending the session — mpv is detached, so the main menu is usable
        # (search something, queue what's next) while the current thing plays.
        _ -> back()
      end
    end
  end

  # Reached from Now Playing when laev didn't launch this itself — an mpv it
  # adopted on startup, from before the stream was recorded. The source is
  # still in the history, so re-resolve it the way `continue` does.
  defp reopen(ctx, %{url: url}) when not is_binary(url) do
    case Laev.Resume.get(ctx.type, ctx.tmdb_id) do
      nil -> play_entry(ctx_entry(ctx), rd_opts(ctx[:season], ctx[:episode]))
      entry -> continue_entry(entry)
    end
  end

  # Same URL again, and the position args start it wherever the tracker last
  # saved — so this reopens what you were watching rather than restarting it.
  # It was called "replay", which said the opposite of what it does.
  defp reopen(ctx, stream) do
    args =
      subtitle_args(ctx) ++
        Laev.Skip.window_args(ctx) ++
        Laev.Skip.stinger_args(ctx) ++
        position_args(ctx, stream.filename) ++ Laev.Skip.script_args()

    Player.play(ctx, stream.url, args)
    Laev.NowPlaying.mark(ctx, stream)
    track_playback(ctx)
    IO.puts(:stderr, "playing in mpv: #{stream.filename}")
    post_play_menu(ctx, stream)
  end

  # The entry after this one in whatever list it belongs to — a curated
  # franchise, or one of TMDB's own collections, which laev already treats the
  # same way. nil when the title is in no list, or is the last thing in it.
  @doc false
  def next_in_list(ctx, list) do
    with %{} = franchise <- list,
         entries <- Laev.Franchises.entries(franchise, "all"),
         index when is_integer(index) <- Enum.find_index(entries, &same_entry?(&1, ctx)),
         %{} = entry <- Enum.at(entries, index + 1),
         # TMDB's collections carry the announced ones too: finishing Little
         # Fockers offered Focker-in-Law, a month before it existed, and the
         # only thing waiting behind that row was a source search that could
         # not succeed. The list still shows it — knowing what is coming is
         # the point of a list — but it is not handed to anyone as next.
         true <- released?(entry) do
      %{list: franchise.name, entry: entry}
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  # The list an "and then this one" can honestly come from: the narrowest that
  # is a franchise rather than a filmography. Adding the Animation list made
  # this distinction matter — it is the only list Toy Story 2 belongs to by
  # name, and the film after it in release order across eight studios is
  # Fantasia 2000. Its TMDB collection knows the real answer, so when the only
  # curated match is broad, that is what is asked.
  @doc false
  def onward_list(%{type: type, tmdb_id: id}) do
    narrow =
      %{type: type, id: id}
      |> Laev.Franchises.all_for_title()
      |> Enum.reject(&Laev.Franchises.broad?/1)
      |> List.first()

    # A curated franchise still wins outright where there is one — the Marvel
    # list is hand-ordered for exactly this, and Iron Man is meant to lead to
    # The Incredible Hulk rather than to Iron Man 2. TMDB's collection is the
    # answer only when no curated franchise claims the film.
    narrow || collection_for(type, id)
  end

  def onward_list(_ctx), do: nil

  # The list to open and look through, which a filmography is perfectly good
  # for — "Animation, pick another" is a real answer where "Animation, next"
  # is not. The narrow list still wins when there is one: somebody three films
  # into a franchise means that franchise.
  @doc false
  def browse_list(%{type: type, tmdb_id: id} = ctx) do
    onward_list(ctx) || (%{type: type, id: id} |> Laev.Franchises.all_for_title() |> List.first())
  end

  def browse_list(_ctx), do: nil



  # TMDB files most film series in a collection of its own; for the ones it gets
  # right that is the same thing as a curated list.
  defp collection_for("movie", id) do
    with {:ok, %{"belongs_to_collection" => %{"id" => collection_id}}} <- fetch_details(%{type: "movie", id: id}) do
      tmdb_collection(collection_id)
    else
      _ -> nil
    end
  end

  defp collection_for(_type, _id), do: nil

  # Undated entries are let through, the way the episode checks let an undated
  # episode through: TMDB has plenty of them, and refusing is the worse mistake.
  defp released?(%{date: date}) when is_binary(date) and date != "",
    do: date <= Date.to_iso8601(Date.utc_today())

  defp released?(_entry), do: true

  # A curated list can name a single season of a show, so the season has to
  # match too — otherwise finishing season two would offer season two again.
  defp same_entry?(entry, ctx) do
    entry.type == ctx.type and entry.tmdb_id == ctx.tmdb_id and
      (is_nil(entry.season) or entry.season == ctx[:season])
  end

  # Straight into it, rather than dropping you on a list: a film just plays, and
  # a show goes to the first episode you haven't seen — which is what "next"
  # means when the last thing you did was finish the one before.
  defp play_next_in_list(%{type: "tv"} = entry) do
    season = entry.season || 1

    with {:ok, %{"episodes" => episodes}} when episodes != [] <- Tmdb.season(entry.tmdb_id, season),
         %{"episode_number" => number} <- next_unwatched_episode(entry.tmdb_id, season, episodes) do
      clear_screen()
      IO.puts(:stderr, "#{entry.title} S#{pad2(season)}E#{pad2(number)} — finding sources…")

      play_entry(
        %{
          "type" => "tv",
          "tmdb_id" => entry.tmdb_id,
          "season" => season,
          "episode" => number,
          "title" => entry.title
        },
        rd_opts(season, number)
      )
    else
      # Nothing unwatched, or TMDB unreachable: open it and let them choose.
      _ -> play_title(%{type: "tv", id: entry.tmdb_id, title: entry.title, year: nil, season: entry.season})
    end
  end

  defp play_next_in_list(entry),
    do: play_title(%{type: entry.type, id: entry.tmdb_id, title: entry.title, year: nil})

  defp next_unwatched_episode(tmdb_id, season, episodes) do
    Enum.find(episodes, fn episode ->
      number = episode["episode_number"]

      is_integer(number) and tmdb_aired?(episode) and
        not Laev.Position.watched?(
          %{type: "tv", tmdb_id: tmdb_id, season: season, episode: number},
          runtime_seconds(episode["runtime"])
        )
    end)
  end

  # Finishing the last episode finishes the *anime* — and only the anime.
  #
  # A MAL entry is one season by construction, so its last episode really is
  # its end, and the list flips to completed at the same moment. A TMDB show is
  # never finished on laev's say-so: "nothing next" is not "nothing ever", and
  # even TMDB's own status can't be trusted for it — it files most K-dramas as
  # Ended the week their first run closes, which is how finishing season one of
  # a returning show got it marked watched and thrown off the Watchlist. A show
  # with every aired season behind you sits in *caught up*, and the watched
  # mark is yours to ctrl-w — films stay automatic, since playing a film to the
  # end is finishing it by any definition.
  defp mark_series_if_done(%{type: "tv", tmdb_id: id, mal_id: nil} = ctx, nil) when is_integer(id) do
    card = Laev.Cards.get("tv", id) || %{}
    marks = Map.get(Laev.Position.episode_marks(), {"tv", id}, %{})

    if Laev.Position.finished?(ctx) and concluded?(card) and seasons_complete?(card, marks) do
      series = %{ctx | season: nil, episode: nil}

      unless Laev.Position.finished?(series) do
        Laev.Position.set_watched(series, true)
        Laev.Sync.live_push()
      end
    end

    :ok
  end

  defp mark_series_if_done(%{mal_id: mal_id} = ctx, nil) when is_integer(mal_id) do
    if Laev.Position.finished?(ctx) do
      series = %{ctx | season: nil, episode: nil}

      unless Laev.Position.finished?(series) do
        Laev.Position.set_watched(series, true)
        Laev.Sync.live_push()
      end
    end

    :ok
  end

  defp mark_series_if_done(_ctx, _next), do: :ok

  # Next/previous episode: rebuild the play context with episode ± 1 and
  # rerun the full source flow (which respects --auto and re-enters this
  # menu after launch — that's the binge loop).
  # Play a specific season/episode target (from next_target). Rolls into the
  # next season when a season ended.
  defp play_to(ctx, %{season: s, episode: e}) do
    ctx = %{ctx | season: s, episode: e}
    clear_screen()
    IO.puts(:stderr, "#{playing_desc(ctx)} — finding sources…")
    play_entry(ctx_entry(ctx), rd_opts(ctx.season, ctx.episode))
  end

  defp play_adjacent(ctx, -1) do
    ctx = %{ctx | episode: ctx.episode - 1}
    clear_screen()
    IO.puts(:stderr, "#{playing_desc(ctx)} — finding sources…")
    play_entry(ctx_entry(ctx), rd_opts(ctx.season, ctx.episode))
  end

  # What "next" points at: the next episode in this season, the first episode
  # of the next season when this season is done, or nil when there's genuinely
  # nothing left (last aired episode / last season). Cached per title+ep so
  # re-showing the menu doesn't re-hit the network.
  defp next_target(%{episode: e} = ctx) when is_integer(e) do
    key = {:next_target, ctx.tmdb_id, ctx.season, e, ctx[:anime]}

    case SessionCache.fetch(key, @airing_ttl_s, fn -> compute_next_target(ctx) end) do
      nil ->
        # "That was the last one" is the one answer worth paying for twice.
        # It is also the answer that goes stale the moment an episode drops,
        # so drop the counts behind it and ask TMDB again before saying it.
        SessionCache.forget({:season_count, ctx.tmdb_id, ctx.season})
        SessionCache.forget({:anime_count, ctx[:search_title] || ctx.title})
        compute_next_target(ctx)

      target ->
        target
    end
  end

  defp next_target(_ctx), do: nil

  defp compute_next_target(%{anime: true} = ctx) do
    # Anime uses absolute numbering within the picked entry; the next entry
    # (sequel season) is a separate manual pick, so we only roll within it. The
    # MyAnimeList entry's own episode count comes free and exact; Kitsu is asked
    # only for an anime the list has never held.
    count = Laev.Anime.episodes(ctx[:mal_id]) || anime_episode_count(ctx[:search_title] || ctx.title)

    if is_integer(count) and ctx.episode >= count,
      do: nil,
      else: %{season: ctx.season, episode: ctx.episode + 1, label: "next episode"}
  end

  defp compute_next_target(%{season: s} = ctx) when is_integer(s) do
    cur = tv_season_episode_count(ctx.tmdb_id, s)

    cond do
      # More (aired) episodes left in this season.
      is_integer(cur) and ctx.episode < cur ->
        %{season: s, episode: ctx.episode + 1, label: "next episode"}

      # Season finished — roll into the next season if it has aired episodes.
      is_integer(cur) and tv_season_episode_count(ctx.tmdb_id, s + 1) not in [nil, 0] ->
        %{season: s + 1, episode: 1, label: "next season (S#{pad2(s + 1)})"}

      # Couldn't read counts — offer optimistically; a dead end is handled
      # gracefully at play time.
      is_nil(cur) ->
        %{season: s, episode: ctx.episode + 1, label: "next episode"}

      # This season is done and there's no next season: the end.
      true ->
        nil
    end
  end

  defp compute_next_target(ctx),
    do: %{season: ctx.season, episode: ctx.episode + 1, label: "next episode"}

  # Every season laev looks at is written down, because the home screen can't
  # look: it never fetches, and "the last episode plus one" is not a fact.
  defp remember_season(tmdb_id, season, episodes) do
    Laev.Seasons.put(tmdb_id, season, Enum.count(episodes, &tmdb_aired?/1))
    episodes
  end

  # Does this episode exist, and is it out? Asked of TMDB at the moment you
  # choose an episode — from the list, from "next", from "previous", from Up
  # Next — rather than trusted from whatever the session last heard. A run
  # left open for a week drove the menu that offered it; only this answer
  # decides whether laev goes hunting for sources.
  #
  # Anime is exempt: it plays by absolute episode number against Kitsu, which
  # doesn't line up with TMDB's per-season numbering, so there is nothing here
  # to check it against without blocking legitimate plays.
  defp verify_episode(%{type: "tv", tmdb_id: id, season: season, episode: episode} = ctx)
       when is_integer(id) and is_integer(season) and is_integer(episode) do
    if ctx[:anime] do
      :ok
    else
      case episode_status(id, season, episode) do
        :aired ->
          :ok

        {:unaired, date} ->
          no_sources("#{playing_desc(ctx)} isn't out yet — airs #{date}#{days_until(date)}")

        :missing ->
          no_sources("TMDB doesn't list #{playing_desc(ctx)}")

        # A network blip is not evidence that an episode doesn't exist.
        :unknown ->
          :ok
      end
    end
  end

  defp verify_episode(_ctx), do: :ok

  # Freshly, but once per click: the source hunt that follows asks for the
  # same season again, and a minute is far too short to hide a new episode.
  defp episode_status(tmdb_id, season, episode) do
    episodes =
      SessionCache.fetch({:season_eps, tmdb_id, season}, @verify_ttl_s, fn ->
        case Tmdb.season(tmdb_id, season) do
          {:ok, %{"episodes" => eps}} when is_list(eps) -> remember_season(tmdb_id, season, eps)
          _ -> nil
        end
      end)

    case episodes && Enum.find(episodes, &(&1["episode_number"] == episode)) do
      nil when is_nil(episodes) -> :unknown
      nil -> :missing
      # Listed but undated happens on TMDB; that is not a reason to refuse.
      %{"air_date" => date} when date in [nil, ""] -> :aired
      %{"air_date" => date} -> if date <= Date.to_iso8601(Date.utc_today()), do: :aired, else: {:unaired, date}
    end
  end

  # Aired episodes in a TMDB season (air_date on or before today), or nil on
  # failure. Cached in-process.
  defp tv_season_episode_count(tmdb_id, season) do
    SessionCache.fetch({:season_count, tmdb_id, season}, @airing_ttl_s, fn ->
      case Tmdb.season(tmdb_id, season) do
        {:ok, %{"episodes" => eps}} when is_list(eps) ->
          # Today is read here, not at cache time: a session open past
          # midnight would otherwise keep yesterday's idea of "aired".
          today = Date.to_iso8601(Date.utc_today())
          Enum.count(eps, &(&1["air_date"] not in [nil, ""] and &1["air_date"] <= today))

        _ ->
          nil
      end
    end)
  end

  defp anime_episode_count(title) do
    SessionCache.fetch({:anime_count, title}, @airing_ttl_s, fn ->
      case Kitsu.search(title) do
        {:ok, [%{episode_count: c} | _]} when is_integer(c) and c > 0 -> c
        _ -> nil
      end
    end)
  end

  # Bad source (broken file, wrong audio, stutters): re-run the source flow
  # for the same title/episode and pick a different release. Position memory
  # is keyed by title, so the new source resumes at the same second — and
  # track memory correctly resets (ids don't carry across releases).
  defp switch_source(ctx) do
    clear_screen()
    # Asking for another source is asking to choose one, so auto-source stands
    # aside for this episode from here on.
    mark_manual_pick(ctx)

    case ctx && SessionCache.get({:laev_sources, sources_key(ctx)}, @airing_ttl_s) do
      {playable, rest, rd_opts} ->
        IO.puts(
          :stderr,
          "#{playing_desc(ctx)} — every source you already checked (close the old mpv yourself)"
        )

        offer_playable(playable, rest, rd_opts, ctx, start_subtitle_task(ctx))

      _ ->
        IO.puts(:stderr, "#{playing_desc(ctx)} — finding sources (close the old mpv yourself)…")
        play_entry(ctx_entry(ctx), rd_opts(ctx.season, ctx.episode))
    end
  end

  defp reselect(ctx) do
    clear_screen()

    if is_integer(ctx.episode) do
      play_title(%{type: ctx.type, id: ctx.tmdb_id, title: ctx.title, year: nil})
    else
      menu_search()
    end
  end

  # Open the title's IMDb page in the browser (the user rates and logs
  # watched titles there). The IMDb id comes from TMDB's external ids; with
  # no match, fall back to an IMDb search for the title.
  defp open_imdb(ctx) do
    details = title_details(ctx.type, ctx.tmdb_id)
    browse(imdb_url(details, ctx.title))
  end

  # The reference page for a title on any of the list screens — search results,
  # featured, watchlist, calendar and history all carry a type, a TMDB id and a
  # title, just under different key shapes. Anime goes to MyAnimeList and
  # everything else to IMDb, the same split the post-play menu makes; which one
  # it is falls out of the TMDB details already fetched for the IMDb id, so the
  # branch costs no extra request.
  #
  # Neither page needs a MAL key. The anime id comes from AniList's public API
  # and the fallback is a plain MAL search url — MAL_CLIENT_ID is only ever for
  # scrobbling, so this works on an install that never logged in.
  # An anime row is a MyAnimeList row — its id is a MAL id, and there is nothing
  # to ask TMDB about. (Asking anyway is what crashed this: fetch_details has no
  # clause for a type it has never heard of.)
  defp open_media_page("mal", mal_id, _title) when is_integer(mal_id),
    do: browse("https://myanimelist.net/anime/#{mal_id}")

  defp open_media_page(type, tmdb_id, title) do
    details = title_details(type, tmdb_id)

    if anime?(details),
      do: browse(mal_page(type, tmdb_id, title)),
      else: browse(imdb_url(details, title))
  end

  defp title_details(type, tmdb_id) do
    case fetch_details(%{type: type, id: tmdb_id}) do
      {:ok, details} -> details
      _ -> %{}
    end
  end

  defp imdb_url(details, title) do
    case Tmdb.imdb_id(details) do
      imdb when is_binary(imdb) -> "https://www.imdb.com/title/#{imdb}/"
      _ -> "https://www.imdb.com/find/?q=#{URI.encode_www_form(title || "")}"
    end
  end

  # Which MAL entry a TMDB show *is* depends on which part of it you watched. MAL
  # keeps Lupin III as seven separate anime where TMDB keeps one show with seven
  # seasons, and a search by name lands on the 1971 original no matter what —
  # which is how a row reading 100 hours opened a 23-episode series with nothing
  # watched in it. So ask the marks instead: the season you have watched most of
  # is the one the row is about, and the cross-id list names its MAL entry
  # exactly. Only when nothing is known does it fall back to searching.
  defp mal_page(type, tmdb_id, title), do: Laev.Anime.page_url(type, tmdb_id, title)

  defp mal_url(title) do
    case mal_id_for(%{title: title}) do
      id when is_integer(id) -> "https://myanimelist.net/anime/#{id}"
      _ -> "https://myanimelist.net/anime.php?q=#{URI.encode_www_form(title || "")}"
    end
  end

  defp browse(url) do
    browser_open(url)
    IO.puts(:stderr, "opened in browser: #{url}")
  end

  # Anime → its MyAnimeList page (or a MAL search when the id is unknown),
  # the anime-native equivalent of the IMDb page for movies/shows.
  defp open_mal(ctx) do
    case ctx[:mal_id] do
      mal_id when is_integer(mal_id) -> browse("https://myanimelist.net/anime/#{mal_id}")
      _ -> browse(mal_url(ctx[:search_title] || ctx.title))
    end
  end

  # Detached, like the mpv launch — the browser must outlive laev.
  defp browser_open(url) do
    case System.find_executable("xdg-open") || System.find_executable("open") do
      nil -> IO.puts(:stderr, "no browser opener found — visit: #{url}")
      opener -> System.cmd("sh", ["-c", ~s("$@" >/dev/null 2>&1 &), "sh", opener, url])
    end
  end

  defp playing_desc(ctx) do
    cond do
      ctx.season && ctx.episode -> "#{ctx.title} S#{pad2(ctx.season)}E#{pad2(ctx.episode)}"
      ctx.episode -> "#{ctx.title} · Ep #{ctx.episode}"
      true -> ctx.title
    end
  end

  # RD hands us a plain HTTPS URL, so downloading is just curl with resume
  # support; its progress bar renders on stderr.
  defp download_stream(stream) do
    dir =
      Laev.Scope.get(:download_dir) ||
        Path.join(System.user_home!(), "Videos")

    File.mkdir_p!(dir)
    dest = Path.join(dir, stream.filename)

    size =
      case stream.filesize do
        n when is_integer(n) and n > 0 -> " (#{Float.round(n / 1.0e9, 2)} GB)"
        _ -> ""
      end

    IO.puts(:stderr, "downloading #{stream.filename}#{size} → #{dest}")

    case System.cmd(
           "curl",
           ["-L", "--fail", "--retry", "3", "-C", "-", "--progress-bar", "-o", dest, stream.url]
         ) do
      {_, 0} ->
        IO.puts(:stderr, "✔ saved to #{dest}")
        IO.puts(Jason.encode!(%{downloaded: dest}))

      {_, code} ->
        die("download failed (curl exit #{code}) — partial file kept, rerun to resume")
    end
  end

  # Position tracking + exact resume: mpv gets a tiny Lua script that saves
  # the playback position every 5s (crash-safe), keyed by title+episode so
  # switching sources resumes from the same spot.
  defp position_args(ctx, filename)
  defp position_args(nil, _filename), do: []

  defp position_args(ctx, filename) do
    case Laev.Position.mpv_args(ctx, filename) do
      {args, nil} ->
        args

      {args, resume_at} ->
        IO.puts(:stderr, "resuming from #{resume_at}")
        args
    end
  end

  # Subtitles and AniSkip windows both need network round-trips — fetch them
  # together in the background while sources are probed / RD resolves.
  defp start_subtitle_task(nil), do: nil

  defp start_subtitle_task(ctx),
    do:
      Laev.Scope.async(fn ->
        subtitle_args(ctx) ++
          Laev.Skip.window_args(ctx) ++ Laev.Skip.stinger_args(ctx)
      end)

  defp await_subtitles(nil), do: []

  defp await_subtitles(task) do
    case Task.yield(task, 45_000) || Task.shutdown(task, :brutal_kill) do
      {:ok, args} ->
        args

      _ ->
        IO.puts(:stderr, "subtitle fetch timed out — playing without")
        []
    end
  end

  # Fetch an external subtitle when a provider is configured (Jimaku for
  # anime, OpenSubtitles otherwise) and hand it to mpv. Silent when no
  # provider is set up — mpv still offers the stream's embedded tracks.
  defp subtitle_args(ctx) do
    case Config.subs_lang() do
      nil ->
        []

      lang ->
        case Laev.SubtitleFetch.fetch(ctx, lang) do
          {:ok, path, label} ->
            IO.puts(:stderr, "subtitles: #{label}")
            ["--sub-file=#{path}"]

          {:error, :no_provider} ->
            # No external subtitle provider configured — that's fine: mpv
            # auto-selects the embedded track in your language (--slang), so
            # this is the normal path, not an error. External subs
            # (OPENSUBTITLES_* / JIMAKU_API_KEY) are only a fallback for
            # releases that ship none. Stay quiet.
            []

          {:error, reason} ->
            IO.puts(:stderr, "no external subtitles (#{sub_reason(reason)}) — embedded tracks still available")
            []
        end
    end
  end

  defp tmdb_error({:tmdb, 401, _}, _op),
    do: "TMDB rejected the key (401) — check TMDB_API_KEY in #{Config.path()}"

  defp tmdb_error(reason, op), do: "TMDB #{op} failed: #{inspect(reason)}"

  defp sub_reason(:not_found), do: "none found for this title"
  defp sub_reason(:no_file), do: "no file for this episode/language"
  defp sub_reason(:opensubtitles_needs_login), do: "OpenSubtitles download needs username+password"
  defp sub_reason({:exception, message}), do: "subtitle fetch crashed: #{message}"
  defp sub_reason(reason), do: inspect(reason)

  # Remember what was played (episode + exact source) so `laev continue`
  # can jump straight back without re-hunting sources.
  defp save_resume(nil, _source), do: :ok

  defp save_resume(ctx, source) do
    entry =
      (Laev.Resume.get(ctx.type, ctx.tmdb_id) || %{})
      |> Map.merge(ctx_entry(ctx))
      |> Map.merge(%{
        "source" => %{"name" => source.name, "magnet" => source.magnet, "hash" => source.hash},
        "updated_at" => System.os_time(:second)
      })

    Laev.Resume.put(ctx.type, ctx.tmdb_id, entry)
  end

  # Picking a source by hand says what quality you want this thing in, louder
  # than a global setting does: going to the list and choosing the 1080p means
  # the next episode should be 1080p too, whatever the ceiling says. Kept on the
  # history entry, so it is per title and travels with sync.
  defp remember_resolution(ctx, %{resolution: resolution}) when is_binary(resolution) do
    if ctx do
      entry = Laev.Resume.get(ctx.type, ctx.tmdb_id) || ctx_entry(ctx)
      Laev.Resume.put(ctx.type, ctx.tmdb_id, Map.put(entry, "pref_resolution", resolution))
    end

    :ok
  end

  defp remember_resolution(_ctx, _source), do: :ok

  # The ceiling for this title: what you last chose for it by hand, else the
  # setting. A choice made for one show doesn't change what every other show
  # starts at.
  defp resolution_cap(ctx) do
    with %{type: type, tmdb_id: id} <- ctx,
         %{"pref_resolution" => resolution} when is_binary(resolution) <- Laev.Resume.get(type, id) do
      resolution
    else
      _ -> Config.max_resolution()
    end
  end

  # A ctx as a resume-style entry map — the inverse of entry_ctx/1, so the
  # post-play menu can feed play contexts back into the entry-based flow.
  defp ctx_entry(ctx) do
    %{
      "type" => ctx.type,
      "tmdb_id" => ctx.tmdb_id,
      "season" => ctx.season,
      "episode" => ctx.episode,
      "title" => ctx.title,
      "poster_path" => ctx[:poster_path],
      "anime" => ctx[:anime] || false,
      "search_title" => ctx[:search_title],
      "mal_id" => ctx[:mal_id]
    }
  end

  defp describe_playable(:more), do: "⋯ check more sources"
  defp describe_playable({source, stream}), do: describe(source, stream)

  defp provider_tag(%{provider: :torbox}), do: "  ⚡TB"
  defp provider_tag(_stream), do: ""

  # Audio languages RD read from the container are authoritative — they
  # replace the release-name guess / Torrentio flags in `:langs`, which is
  # what lang_score ranks on; subtitle languages go to `:subs` so a release
  # watchable with your subs isn't sunk as "wrong language". Only codes the
  # ranking can compare (two-letter) are copied; untagged audio (all `und`)
  # keeps whatever the name said.
  defp with_track_langs(source, %{tracks: %{audio: audio, subs: subs}}) do
    source = Map.put(source, :subs, Tracks.rankable(subs))

    case Tracks.rankable(audio) do
      [] -> source
      langs -> Map.put(source, :langs, langs)
    end
  end

  defp with_track_langs(source, _stream), do: source

  defp collect_playable(acc \\ []) do
    receive do
      {:playable, index, source, stream} -> collect_playable([{index, source, stream} | acc])
    after
      0 ->
        acc
        |> Enum.sort_by(&elem(&1, 0))
        |> Enum.map(fn {_index, source, stream} -> {source, stream} end)
    end
  end

  defp unplayable_reason({:not_cached, _status, _progress}), do: "not cached on Real-Debrid"
  defp unplayable_reason(:known_blocked), do: "blocked (known DMCA takedown)"
  defp unplayable_reason(:infringing), do: "infringing — taken down"
  defp unplayable_reason({:rd, 451, _}), do: "infringing — taken down"
  defp unplayable_reason(:no_video_files), do: "no video file in the torrent"
  defp unplayable_reason(:no_file_for_episode), do: "that pack has no file for this episode"
  defp unplayable_reason(:another_episode), do: "that release is a different episode"
  defp unplayable_reason(:magnet_error), do: "bad magnet link"
  defp unplayable_reason(:no_seeders), do: "dead torrent — no seeders"

  defp unplayable_reason({:torrent_status, "error"}),
    do: "RD couldn't download it (usually no seeders)"

  defp unplayable_reason({:torrent_status, status}), do: "RD download failed (#{status})"
  defp unplayable_reason({:download_timeout, pct}), do: "RD download timed out at #{pct}%"
  defp unplayable_reason({:rd, 401, _}), do: rd_auth_error()
  defp unplayable_reason({:rd, 401}), do: rd_auth_error()
  defp unplayable_reason({:rd, status, _}), do: "Real-Debrid error #{status}"
  defp unplayable_reason({:rd, status}), do: "Real-Debrid error #{status}"
  defp unplayable_reason({:torbox, status, detail}), do: "TorBox: #{detail} (#{status})"
  defp unplayable_reason({:torbox, status}), do: "TorBox error #{status}"

  defp unplayable_reason(:no_provider_configured),
    do: "no debrid provider configured — run: laev setup"
  defp unplayable_reason(reason), do: inspect(reason)

  defp rd_auth_error,
    do: "Real-Debrid rejected the token (401) — check RD_TOKEN in #{Config.path()}"

  # ── stats ─────────────────────────────────────────────────────────

  defp stats do
    IO.puts(:stderr, "reading your history…")
    # Splitting anime from the rest needs the cross-id list, and this is the
    # page that uses it — fetched here, where a one-time pause can say what it
    # is for, rather than from a list that has to stay instant.
    Laev.AnimeMap.ensure(&IO.puts(:stderr, IO.ANSI.format([:faint, "  #{&1}", :reset])))
    s = Laev.Stats.all_time()

    if tty?() do
      # A removal changes every figure on the page, so it is recomputed rather
      # than patched — cheap, since the runtimes it needs are already cached.
      if print_stats(s) == :refresh, do: stats()
    else
      IO.puts(
        Jason.encode!(%{
          seconds: s.seconds,
          in_laev: s.in_laev,
          off_laev: s.off_laev,
          films: s.films,
          episodes: s.episodes,
          shows: s.shows,
          unknown_runtime: s.unknown,
          skipped: s.skipped,
          measured_plays: s.measured,
          marked_by_hand: s.marked,
          anime: s.anime,
          films_and_tv: s.other,
          titles: Enum.map(s.titles, &json_title/1)
        })
      )
    end
  end

  # An anime's id is a MyAnimeList id, and calling that field `tmdb_id` would be
  # a lie to anything reading this. The id is named for what it is, and `source`
  # says which site it belongs to.
  defp json_title(%{type: "mal"} = title) do
    %{title: title.title, type: "anime", source: "mal", id: title.tmdb_id, seconds: title.seconds, off_laev: title.off}
  end

  defp json_title(title) do
    %{
      title: title.title,
      type: title.type,
      source: "tmdb",
      id: title.tmdb_id,
      tmdb_id: title.tmdb_id,
      seconds: title.seconds,
      off_laev: title.off
    }
  end

  # The most-watched list, a page at a time. fzf filters what is loaded, so
  # the page wants to be big enough that typing a title usually finds it
  # without paging first.
  @stats_page 50


  # The windows the list can be narrowed to, smallest first — "what did I watch
  # last week" is a question an all-time list buried in a thousand imported
  # titles cannot answer. A window keeps a title by when you *last* watched it
  # (history and list timestamps); hand marks and imports carry no date, so
  # they appear only in all time — which is exactly the separation wanted: the
  # imported decade stops drowning out this month's evenings.
  @stats_ranges [
    {:week, "last week", 7},
    {:month, "last month", 30},
    {:half_year, "last 6 months", 183},
    {:all, "all time", nil}
  ]

  defp stats_list(titles, shown, initial, range) do
    seen = last_seen_map()
    visible = Enum.filter(titles, &watched_within?(&1, range_days(range), seen))
    rows = Enum.take(visible, shown)

    buttons = Enum.map(@stats_ranges, fn {id, label, days} -> {:range, id, label, range_count(titles, days, seen)} end)
    items = buttons ++ if(length(visible) > shown, do: rows ++ [:more], else: rows)
    initial = initial || length(buttons)

    header =
      "⧗ what you've watched · #{range_label(range)} · #{length(rows)} of #{length(visible)} titles · " <>
        "!marked hides imports · ctrl-o info · ctrl-d forgets · esc"

    case pick(items, &stats_row(&1, range), header, nil, initial, ["ctrl-d", "ctrl-o"]) do
      # Land on the first row that wasn't there a moment ago.
      {nil, :more} ->
        stats_list(titles, shown + @stats_page, length(buttons) + shown, range)

      # Neither key means anything on a paging row.
      {key, :more} when key in ["ctrl-d", "ctrl-o"] ->
        stats_list(titles, shown, initial, range)

      # Picking a window re-draws the list inside it, cursor on its first title.
      {nil, {:range, id, _label, _count}} ->
        stats_list(titles, @stats_page, nil, id)

      {key, {:range, _id, _label, _count} = button} when key in ["ctrl-d", "ctrl-o"] ->
        stats_list(titles, shown, Enum.find_index(items, &(&1 == button)) || 0, range)

      {"ctrl-o", t} ->
        open_media_page(t.type, t.tmdb_id, t.title)
        stats_list(titles, shown, Enum.find_index(items, &(&1 == t)) || initial, range)

      {"ctrl-d", t} ->
        if forget_media(t.type, t.tmdb_id, t.title),
          do: :refresh,
          else: stats_list(titles, shown, Enum.find_index(items, &(&1 == t)) || initial, range)

      _ ->
        :ok
    end
  end

  # The page opens on last week — the question you actually came with — and on
  # all time only when the week has nothing in it, since an empty list teaches
  # nobody that the buttons above it exist.
  defp default_stats_range(titles) do
    if range_count(titles, range_days(:week), last_seen_map()) > 0, do: :week, else: :all
  end

  defp range_days(range), do: @stats_ranges |> List.keyfind(range, 0) |> elem(2)
  defp range_label(range), do: @stats_ranges |> List.keyfind(range, 0) |> elem(1)

  defp range_count(titles, days, seen), do: Enum.count(titles, &watched_within?(&1, days, seen))

  # When each title was last watched: history timestamps for films and shows,
  # the list's own for anime. A title with neither — a hand mark, an import —
  # has no date to its name, and only the all-time window holds it.
  defp last_seen_map do
    SessionCache.fetch(:last_seen, 30, fn ->
      history = Map.new(Laev.Resume.all(), &{{&1["type"], &1["tmdb_id"]}, &1["updated_at"]})
      anime = Map.new(anime_list(), fn {mal_id, entry} -> {{"mal", mal_id}, entry[:updated]} end)

      # A catalogue imported from somewhere that kept the dates — an IMDb
      # export — belongs in the windows on the day it was watched. Without
      # this a decade of ratings is in "all time" and in none of the others,
      # which is not wrong exactly, and is not what anybody wants to see.
      claimed =
        Laev.Position.claimed_dates()
        |> Enum.flat_map(fn {item, at} ->
          case String.split(item, "-", parts: 2) do
            [type, id] -> with {id, ""} <- Integer.parse(id), do: [{{type, id}, at}], else: (_ -> [])
            _ -> []
          end
        end)
        |> Map.new()

      claimed |> Map.merge(history) |> Map.merge(anime)
    end)
  end

  defp watched_within?(_title, nil, _seen), do: true

  defp watched_within?(title, days, seen) do
    case seen[{title.type, title.tmdb_id}] do
      at when is_integer(at) -> at >= System.os_time(:second) - days * 86_400
      _ -> false
    end
  end

  defp stats_row(:more, _range), do: "⋯ show more"

  # The window buttons: the one you are in is lit, the others say how many
  # titles are waiting inside them.
  defp stats_row({:range, id, label, count}, range) do
    if id == range,
      do: "● " <> label,
      else: IO.iodata_to_binary(IO.ANSI.format_fragment([:faint, "○ #{label} · #{count}", :reset]))
  end

  # One row of the most-watched list: title, time, and how it got there.
  defp stats_row(t, _range) do
    counts =
      [
        t.finished > 0 && "#{t.finished} finished",
        t.whole && "watched through",
        t.started > 0 && "#{t.started} in progress",
        # Said out loud, because after an import most of this list is hours laev
        # never watched you spend — and because fzf can then filter on the word:
        # "marked" to see only those, "!marked" to see only what played here.
        t.off > 0 && t.off == t.seconds && "marked"
      ]
      |> Enum.reject(&(&1 == false))
      |> Enum.join(" · ")

    String.pad_trailing(String.slice(t.title, 0, 38), 40) <>
      String.pad_leading(Laev.Stats.duration(t.seconds), 8) <> "  " <> counts
  end

  # One half of the total: what it was, and why it is known to the degree it is.
  defp bucket_line(seconds, label, note) do
    [
      "    ",
      :bright,
      # Nine, because a few thousand hours is four digits and a column that
      # doesn't fit its own numbers stops being a column.
      String.pad_leading(Laev.Stats.duration(seconds), 9),
      :reset,
      "  " <> String.pad_trailing(label, 11),
      :faint,
      "· " <> note,
      :reset,
      "\n"
    ]
  end

  # Anime beside everything else. Only when there is some of each — one line
  # holding the whole total and another holding nothing says less than the
  # headline already did.
  defp print_kinds(%{anime: anime, other: other}) do
    if anime.seconds > 0 and other.seconds > 0 do
      IO.puts(
        :stderr,
        IO.ANSI.format([
          bucket_line(other.seconds, "films & tv", kind_note(other, "show")),
          bucket_line(anime.seconds, "anime", kind_note(anime, "anime"))
        ])
      )
    end
  end

  defp print_kinds(_stats), do: :ok

  defp kind_note(%{films: films, episodes: episodes, shows: shows}, unit) do
    [
      films > 0 && "#{films} #{if films == 1, do: "film", else: "films"}",
      episodes > 0 && "#{episodes} episodes from #{shows} #{plural(unit, shows)}"
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
    |> case do
      "" -> "nothing yet"
      note -> note
    end
  end

  # "anime" is already plural; "show" is not.
  defp plural("anime", _count), do: "anime"
  defp plural(unit, 1), do: unit
  defp plural(unit, _count), do: unit <> "s"

  # Shows, as opposed to hours: how many you have finished and how many you are
  # in the middle of. The first line counts episodes and films, which says
  # nothing about either.
  defp print_shelf_counts do
    tally = watching_tally()

    parts =
      [
        tally.series_finished > 0 && "#{tally.series_finished} series finished",
        tally.anime_finished > 0 && "#{tally.anime_finished} anime finished",
        tally.behind > 0 && "#{tally.behind} watching",
        tally.caught_up > 0 && "#{tally.caught_up} caught up",
        tally.held > 0 && "#{tally.held} on hold"
      ]
      |> Enum.filter(& &1)

    if parts != [] do
      IO.puts(:stderr, IO.ANSI.format([:faint, "  " <> Enum.join(parts, " · ") <> "\n", :reset]))
    end
  end


  # ── the heatmap ───────────────────────────────────────────────────

  # A year at a glance, GitHub-style: a column per week, a row per weekday,
  # today in the bottom-right. Shrinks to whatever the terminal gives it
  # rather than wrapping, because a wrapped calendar is not a calendar.
  @heat_cell 2
  @heat_labels 4

  # Thresholds in seconds, not quantiles: "half an hour" and "a film" mean the
  # same thing every week, while a quantile scale would repaint the whole year
  # differently after one long evening.
  @heat_steps [30 * 60, 90 * 60, 3 * 3600, 5 * 3600]

  defp print_heatmap(cols) do
    weeks = heat_weeks(cols)

    if weeks >= 8 do
      # Whole weeks back from the end of this one, so every column is a full
      # Monday-to-Sunday and today sits in the last.
      today = Laev.Days.today()
      days = Date.day_of_week(today)
      grid = Laev.Days.recent(weeks * 7 - (7 - days))

      # Drawn even when there is nothing in it yet. An empty calendar says
      # "starts here"; a missing one just looks broken.
      before = watched_before_the_log(grid)

      IO.puts(:stderr, IO.ANSI.format([:faint, "  Watched", :reset]))
      IO.puts(:stderr, "")
      Enum.each(heat_rows(grid, before), &IO.puts(:stderr, &1))
      IO.puts(:stderr, heat_legend(grid, before))
      IO.puts(:stderr, "")
    end
  end

  # Days laev can show but not measure. The day-by-day log only starts when it
  # is first written, and the history before that is not recoverable — but the
  # watch history does remember when each title was last played, which is
  # enough to mark the day as one where something happened. Marked, not
  # coloured: how long is genuinely unknown, and inventing a band for it would
  # make the whole grid a guess.
  defp watched_before_the_log(grid) do
    {first, _} = hd(grid)

    Laev.Resume.all()
    |> Enum.flat_map(fn entry ->
      with at when is_integer(at) <- entry["updated_at"],
           {:ok, when_} <- DateTime.from_unix(at) do
        date = when_ |> DateTime.shift_zone!("Etc/UTC") |> DateTime.to_naive() |> NaiveDateTime.to_date()
        if Date.compare(date, first) in [:gt, :eq], do: [date], else: []
      else
        _ -> []
      end
    end)
    |> MapSet.new()
  end

  defp heat_weeks(cols), do: min(53, div(cols - @heat_labels - 4, @heat_cell))

  # Seven rows of cells plus the month strip above them. The grid is padded at
  # the front so the first column starts on a Monday.
  defp heat_rows(grid, before) do
    {first_date, _} = hd(grid)
    pad = Date.day_of_week(first_date) - 1
    cells = List.duplicate(nil, pad) ++ Enum.map(grid, fn {date, secs} -> {date, secs} end)
    columns = Enum.chunk_every(cells, 7, 7, List.duplicate(nil, 7))

    [heat_months(columns) | Enum.map(0..6, &heat_row(&1, columns, before))]
  end

  defp heat_row(weekday, columns, before) do
    label =
      case weekday do
        0 -> "Mon"
        2 -> "Wed"
        4 -> "Fri"
        _ -> ""
      end

    cells =
      Enum.map(columns, fn column ->
        case Enum.at(column, weekday) do
          {date, seconds} -> heat_cell(seconds, MapSet.member?(before, date))
          _ -> String.duplicate(" ", @heat_cell)
        end
      end)

    IO.ANSI.format([:faint, "  " <> String.pad_trailing(label, @heat_labels), :reset, cells])
    |> IO.iodata_to_binary()
  end

  # An empty day is drawn, not skipped: the gaps are the point of a heatmap.
  defp heat_cell(0, false),
    do: IO.ANSI.format([:faint, "·" <> String.duplicate(" ", @heat_cell - 1), :reset])

  # Watched, duration unknown — from before the log existed.
  defp heat_cell(0, true),
    do: IO.ANSI.format([:faint, "▪" <> String.duplicate(" ", @heat_cell - 1), :reset])

  # Cold to hot, not the banner's gradient: a heatmap is read before it is
  # looked at, and everyone already knows red means a lot and blue means a
  # little. Matching the theme cost more than it was worth here.
  @heat_cold {64, 132, 214}
  @heat_hot {226, 58, 36}

  defp heat_cell(seconds, _before) do
    step = Enum.count(@heat_steps, &(seconds >= &1))
    {r, g, b} = lerp_rgb(@heat_cold, @heat_hot, step / length(@heat_steps))

    ["\e[38;2;#{r};#{g};#{b}m", "█" <> String.duplicate(" ", @heat_cell - 1), IO.ANSI.reset()]
  end

  # Month names sit above the column their first week falls in.
  #
  # Painted into a fixed-width strip at an exact offset rather than joined cell
  # by cell: a three-letter name in a two-column cell overruns by one, and
  # joining would push every later month one column further right — eight
  # months in, the labels point at the wrong season. Overrunning into the next
  # cell is fine (months sit four weeks apart, so labels never collide); the
  # drift is not.
  defp heat_months(columns) do
    width = length(columns) * @heat_cell

    strip =
      columns
      |> Enum.with_index()
      |> Enum.reduce({List.duplicate(" ", width), nil}, fn {column, i}, {buffer, last} ->
        month =
          Enum.find_value(column, fn
            {date, _seconds} -> date.month
            _ -> nil
          end)

        if month && month != last,
          do: {paint(buffer, i * @heat_cell, month_abbr(month)), month},
          else: {buffer, last || month}
      end)
      |> elem(0)
      |> Enum.join()
      |> fix_crowded_months()

    IO.ANSI.format([:faint, "  " <> String.duplicate(" ", @heat_labels), strip, :reset])
    |> IO.iodata_to_binary()
  end

  # A grid that starts mid-month gives January a single column, so "Jan" gets
  # painted over by "Feb" two cells later and the strip reads "JaFeb". A label
  # with no room to be itself is worse than no label.
  defp fix_crowded_months(strip) do
    Regex.replace(~r/^([A-Z][a-z]?)(?=[A-Z])/, strip, fn _match, clipped ->
      String.duplicate(" ", String.length(clipped))
    end)
  end

  defp paint(buffer, at, text) do
    chars = String.graphemes(text)

    if at + length(chars) <= length(buffer) do
      chars
      |> Enum.with_index()
      |> Enum.reduce(buffer, fn {char, offset}, acc -> List.replace_at(acc, at + offset, char) end)
    else
      buffer
    end
  end

  defp month_abbr(month), do: Enum.at(~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec), month - 1)

  defp heat_legend(grid, before) do
    measured = Enum.count(grid, fn {_date, seconds} -> seconds > 0 end)
    streak = Laev.Days.streak(grid)
    scale = Enum.map_join(0..length(@heat_steps), fn step -> heat_swatch(step) end)

    counted =
      cond do
        measured > 0 -> "#{measured} of the last #{length(grid)} days"
        MapSet.size(before) > 0 -> "▪ before laev kept a daily log — timed from your next play"
        true -> "nothing yet — this fills in as you watch"
      end

    IO.ANSI.format([
      :faint,
      "  " <> String.duplicate(" ", @heat_labels),
      counted,
      if(streak > 1, do: " · #{streak}-day streak", else: ""),
      "   less ",
      :reset,
      scale,
      :faint,
      " more",
      :reset
    ])
    |> IO.iodata_to_binary()
  end

  defp heat_swatch(0), do: IO.ANSI.format([:faint, "·", :reset]) |> IO.iodata_to_binary()

  defp heat_swatch(step) do
    {r, g, b} = lerp_rgb(@heat_cold, @heat_hot, step / length(@heat_steps))
    "\e[38;2;#{r};#{g};#{b}m█" <> IO.ANSI.reset()
  end

  defp print_stats(%{titles: []}) do
    IO.puts(:stderr, IO.ANSI.format([:yellow, "\n  Nothing watched yet — play something and it lands here.\n", :reset]))
  end

  defp print_stats(s) do
    clear_screen()
    IO.puts(:stderr, IO.ANSI.format(["\n  ⧗ ", :bright, "What you've watched", :reset, "\n"]))

    IO.puts(
      :stderr,
      IO.ANSI.format([
        "  ",
        :bright,
        Laev.Stats.duration(s.seconds),
        :reset,
        " across #{length(s.titles)} titles · #{s.films} films · " <>
          "#{s.episodes} episodes from #{s.shows} #{if s.shows == 1, do: "show", else: "shows"}\n"
      ])
    )

    print_shelf_counts()
    print_kinds(s)

    # Split only when there is something to split: with no hand marks the two
    # lines would say the total twice.
    if s.off_laev > 0 do
      IO.puts(
        :stderr,
        IO.ANSI.format([
          bucket_line(s.in_laev, "in laev", "played here"),
          bucket_line(
            s.off_laev,
            "off laev",
            "#{s.marked} marked watched, counted at full runtime"
          )
        ])
      )
    end

    if s.measured > 0 do
      IO.puts(
        :stderr,
        IO.ANSI.format([
          "  ",
          :bright,
          Laev.Stats.duration(s.skipped),
          :reset,
          " skipped past",
          :faint,
          "  (measured on #{s.measured} #{if s.measured == 1, do: "play", else: "plays"} — laev only counts what it watched you watch)\n",
          :reset
        ])
      )
    end

    {_rows, cols} = tty_size()
    print_heatmap(cols)

    IO.puts(:stderr, IO.ANSI.format([:faint, "  Most time spent", :reset]))


    if s.unknown > 0 do
      IO.puts(
        :stderr,
        IO.ANSI.format([
          :faint,
          "\n  #{s.unknown} finished #{if s.unknown == 1, do: "entry", else: "entries"} had no runtime on TMDB, so they're counted as watched but not timed.",
          :reset
        ])
      )
    end

    # Not the same thing as having no runtime: these are titles laev could not
    # ask about at all. Said out loud, because the total below is short by
    # however long they were, and a short number looks like an answer.
    if s[:unmeasurable] && s.unmeasurable > 0 do
      why = if s[:tmdb] == false, do: "no TMDB key is set", else: "TMDB could not be reached"

      IO.puts(
        :stderr,
        IO.ANSI.format([
          :yellow,
          "\n  #{s.unmeasurable} #{if s.unmeasurable == 1, do: "title", else: "titles"} could not be measured — #{why}. ",
          "The totals above are short by whatever they run to; nothing was written down as zero.",
          :reset
        ])
      )
    end

    IO.puts(:stderr, "")
    # A picker rather than a prompt: esc leaves it the way esc leaves every
    # other screen. Reading a single keypress isn't open to us — a System.cmd
    # child has no controlling terminal, so raw mode can't be set.
    stats_list(s.titles, @stats_page, nil, default_stats_range(s.titles))
  end

  # ── continue watching ─────────────────────────────────────────────

  defp continue(initial \\ 0) do
    unless Providers.any_configured?() do
      die("no debrid provider configured (RD_TOKEN or TORBOX_API_KEY) — run: laev setup")
    end

    case Laev.Resume.all() do
      [] ->
        nothing_here("Nothing in your history yet — watch something and it shows up here.")

      entries ->
        hint = "continue watching · enter resumes · ctrl-d forgets · ctrl-o info"

        case pick(entries, &describe_resume/1, hint, &entry_preview(&1, nil), initial, ["ctrl-o", "ctrl-d"]) do
          nil ->
            back()

          {"ctrl-o", entry} ->
            open_media_page(entry["type"], entry["tmdb_id"], entry["title"])
            continue(Enum.find_index(entries, &(&1 == entry)) || 0)

          {"ctrl-d", entry} ->
            at = Enum.find_index(entries, &(&1 == entry)) || 0
            if forget_entry(entry), do: continue(min(at, length(entries) - 2)), else: continue(at)

          {nil, entry} ->
            screen(fn -> continue(Enum.find_index(entries, &(&1 == entry)) || 0) end)
            continue_entry(entry)
        end
    end
  end

  # Anything past this much watching gets a confirmation before it is erased.
  # Low on purpose: the point is to catch the reflex press, and two minutes is
  # already more than a mis-click ever leaves behind.
  @forget_confirm_seconds 120

  # Remove a title from the history: its place in the list, its saved
  # positions, its watched marks, its time in the stats. Returns whether it
  # went. Anything with real time behind it asks first — ctrl-d sits next to
  # ctrl-o on the same row, and a show can be thirty hours.
  defp forget_entry(entry), do: forget_media(entry["type"], entry["tmdb_id"], entry["title"])

  defp forget_media(type, tmdb_id, title) do
    %{seconds: seconds, entries: count} = Laev.Stats.for_title(type, tmdb_id)

    if seconds <= @forget_confirm_seconds or confirm_forget(type, tmdb_id, title || "this", seconds, count) do
      forget_resume(type, tmdb_id)
      Laev.Position.forget(type, tmdb_id)
      Laev.Sync.live_push()
      true
    else
      false
    end
  end

  # History is keyed by the TMDB title laev played, even for anime — whose marks
  # are keyed by MAL entry. So forgetting an anime has to cross back over, or the
  # row would keep its place in continue watching after its time was dropped.
  defp forget_resume("mal", mal_id) do
    case Laev.AnimeMap.tmdb(mal_id) do
      {type, tmdb_id, _season} -> Laev.Resume.delete(type, tmdb_id)
      {type, tmdb_id} -> Laev.Resume.delete(type, tmdb_id)
      _ -> :ok
    end
  end

  defp forget_resume(type, tmdb_id), do: Laev.Resume.delete(type, tmdb_id)

  defp confirm_forget(type, tmdb_id, title, seconds, count) do
    # Wanting to watch something is not the same as having watched it, so a
    # pin survives — said out loud here, because from this side "forget it"
    # sounds like it should take everything.
    pinned = if Laev.Watchlist.has?(type, tmdb_id), do: " Its place in Saved stays.", else: ""

    IO.puts(
      :stderr,
      IO.ANSI.format([
        "\n  Forget ",
        :bright,
        title,
        :reset,
        "?\n",
        :faint,
        "  Drops #{Laev.Stats.duration(seconds)} across #{count} #{if count == 1, do: "entry", else: "entries"}" <>
          " — its place in continue watching, its watched marks, and its time in your stats." <> pinned <> "\n",
        :reset
      ])
    )

    case IO.gets("  remove it? [y/N] ") do
      line when is_binary(line) -> String.trim(String.downcase(line)) in ["y", "yes"]
      _ -> false
    end
  end

  # Where a dead end goes back to: the list screen that launched the attempt.
  # Set once per screen, so anything downstream — the season picker, the
  # episode picker, the source probe — lands back on the page you came from
  # rather than taking the app down with it.
  # Where esc goes from the screen this one is about to open. A stack rather
  # than a slot, so three levels in, esc is one level out — see `Laev.Nav`.
  defp screen(fun), do: Laev.Nav.push(fun)

  # A title with nothing to play is not an error, it is an answer — most often
  # "this isn't out yet". Say so and go back. Piped runs still get the JSON
  # error and a non-zero exit, so a script driving laev can still tell.
  defp no_sources(message) do
    unless tty?(), do: die(message)

    IO.puts(:stderr, IO.ANSI.format([:yellow, "\n  #{message}\n", :reset]))
    IO.gets("  press enter to go back… ")

    back()
  end

  # An empty shelf is not a failure: in the menu say so and go back, rather
  # than halting the whole app the way a real error does. Piped and scripted
  # runs still get the JSON error and a non-zero exit, so a frontend driving
  # `laev continue` can still tell that there was nothing to play.
  defp nothing_here(message) do
    if tty?() do
      IO.puts(:stderr, IO.ANSI.format([:yellow, "\n  #{message}\n", :reset]))
      IO.gets("  press enter to go back… ")
      back()
    else
      die(message)
    end
  end

  # `laev resume`: straight back into the most recent thing — no picker.
  defp resume do
    unless Providers.any_configured?() do
      die("no debrid provider configured (RD_TOKEN or TORBOX_API_KEY) — run: laev setup")
    end

    case Laev.Resume.all() do
      [] ->
        nothing_here("Nothing in your history yet — watch something and it shows up here.")

      [entry | _] ->
        at =
          case Laev.Position.resume_at(entry_ctx(entry)) do
            nil -> ""
            time -> " · at #{time}"
          end

        IO.puts(:stderr, "resuming #{entry["title"]}#{entry_ep(entry)}#{at}")
        continue_entry(entry)
    end
  end

  defp continue_entry(entry) do
    rd_opts = rd_opts(entry["season"], entry["episode"])
    source = entry["source"]

    IO.puts(:stderr, "trying the source you last played: #{source["name"]}")

    # Subtitles fetch in the background while RD resolves.
    ctx = entry_ctx(entry)
    sub_task = start_subtitle_task(ctx)

    case Providers.resolve_magnet(source["magnet"], rd_opts) do
      {:ok, stream} ->
        Player.play(
          ctx,
          stream.url,
          await_subtitles(sub_task) ++ position_args(ctx, stream.filename) ++ Laev.Skip.script_args()
        )

        Laev.NowPlaying.mark(ctx, stream)

        Laev.Resume.put(
          entry["type"],
          entry["tmdb_id"],
          Map.put(entry, "updated_at", System.os_time(:second))
        )

        track_playback(ctx)

        IO.puts(:stderr, "playing in mpv: #{stream.filename}")
        post_play_menu(ctx, stream)

      {:error, reason} ->
        Task.shutdown(sub_task, :brutal_kill)

        IO.puts(
          :stderr,
          "last source unavailable (#{unplayable_reason(reason)}) — searching fresh sources…"
        )

        play_entry(entry, rd_opts)
    end
  end

  # The season pack already playing, used for the next episode.
  #
  # Skipped once "try another source" has been used for this episode: with no
  # probe state saved for an episode that came straight out of a pack, asking
  # for another source would otherwise land back here and hand over the same
  # file again.
  #
  # The last source for this title is remembered anyway, so when it was a pack
  # the next episode is one resolve away instead of a search, eight probes and a
  # pick. Only when the file that comes back really is the episode asked for:
  # FilePick falls back to the largest file when nothing matches, which would
  # otherwise replay episode 1 and call it 13.
  defp reuse_pack(%{type: "tv", episode: episode} = ctx, rd_opts) when is_integer(episode) do
    with false <- manual_pick?(ctx),
         %{"source" => %{"magnet" => magnet, "name" => name} = source} <-
           Laev.Resume.get(ctx.type, ctx.tmdb_id),
         # A pack may hold the episode wanted; a single release holds the one
         # it names, which is worth reusing when that is this one — the same
         # episode played again, which used to search and probe from scratch.
         # Checked against the *name* rather than by resolving it, so a single
         # release of some other episode costs nothing to pass over.
         true <- Laev.Episodes.reusable?(name, ctx),
         # The pack has to clear the same bar an automatic pick does, or lowering
         # the ceiling mid-season would go on quietly serving 4K from the
         # torrent the season started in.
         true <- Sources.resolution_at_most?(Sources.resolution_of(name), resolution_cap(ctx)),
         {:ok, stream} <- Providers.resolve_magnet(magnet, rd_opts),
         true <- Laev.FilePick.names_episode?(stream.filename, ctx[:season], episode) do
      IO.puts(:stderr, IO.ANSI.format([:faint, "  from the season you're already on: ", :reset, stream.filename]))

      finish_play(ctx, pack_source(source), stream, start_subtitle_task(ctx))
      :played
    else
      _ -> :no
    end
  rescue
    _ -> :no
  end

  defp reuse_pack(_ctx, _rd_opts), do: :no

  defp pack_source(%{"name" => name, "magnet" => magnet} = source),
    do: %{name: name, magnet: magnet, hash: source["hash"]}

  # Run the full source flow for an entry map (a resume entry, or a ctx via
  # ctx_entry/1): fetch details, route anime vs standard, probe, pick, play.
  defp play_entry(entry, rd_opts) do
    type = entry["type"]

    unless Tmdb.configured?() do
      die("searching for sources needs TMDB_API_KEY — " <>
        "add it to #{Config.path()} or the environment")
    end

    details =
      case fetch_details(%{type: type, id: entry["tmdb_id"]}) do
        {:ok, details} -> details
        {:error, reason} -> die(tmdb_error(reason, "lookup"))
      end

    name = details["title"] || details["name"] || entry["title"]
    year = Tmdb.year(details["release_date"] || details["first_air_date"])
    ctx = entry_ctx(entry) |> Map.put(:title, name)

    # An old show is usually one torrent for the whole season, and the file for
    # the next episode is already inside the one just played. Reuse it rather
    # than searching and probing the same handful of sources again — which for
    # a finished show is the same handful every single time.
    case reuse_pack(ctx, rd_opts) do
      :played ->
        :ok

      :no ->
      cond do
        anime?(details) and type == "tv" and is_integer(entry["episode"]) ->
          # The stored search_title is the exact Kitsu entry (= season) the
          # user was watching — re-matching with it skips the season picker.
          kitsu = kitsu_lookup(entry["search_title"] || name)
          search_title = (kitsu.anime && kitsu.anime.title) || name
          n = entry["episode"]
          # Resuming: the stored entry may predate anime moving onto MAL keys, so
          # take the id from the match and carry any position saved under the old
          # key across with it.
          mal_id = (kitsu.anime && kitsu.anime[:mal_id]) || entry["mal_id"]
          ctx =
            Map.merge(ctx, %{
              anime: true,
              search_title: search_title,
              mal_id: mal_id,
              season: Sources.season_hint(search_title)
            })

          Laev.Position.adopt(Map.put(ctx, :mal_id, nil), ctx)

          Sources.anime_episode_query(search_title, n)
          |> with_library(anime_episode_sources(search_title, n, kitsu.kitsu_id))
          |> probe_and_pick(rd_opts(ctx.season, n), ctx)

        anime?(details) and type == "movie" ->
          kitsu = kitsu_lookup(entry["search_title"] || name)
          search_title = (kitsu.anime && kitsu.anime.title) || name
          mal_id = (kitsu.anime && kitsu.anime[:mal_id]) || entry["mal_id"]
          ctx = Map.merge(ctx, %{anime: true, search_title: search_title, mal_id: mal_id})
          Laev.Position.adopt(Map.put(ctx, :mal_id, nil), ctx)
          q = Sources.anime_movie_query(search_title)

          case Sources.search(q, backend: :anime) do
            {:ok, sources} -> with_library(q, sources) |> probe_and_pick([], ctx)
            {:error, reason} -> no_sources("anime source search failed: #{inspect(reason)}")
          end

        true ->
          verify_episode(ctx)

          type
          |> title_sources(title_variants(details, name), year, Tmdb.imdb_id(details), entry["season"], entry["episode"])
          |> probe_and_pick(rd_opts, ctx)
      end
    end
  end

  defp describe_resume(entry) do
    ep =
      cond do
        entry["season"] && entry["episode"] ->
          " · S#{pad2(entry["season"])}E#{pad2(entry["episode"])}"

        entry["episode"] ->
          " · Ep #{entry["episode"]}"

        true ->
          ""
      end

    at =
      case Laev.Position.resume_at(entry_ctx(entry)) do
        nil -> ""
        time -> " · at #{time}"
      end

    "#{entry["title"]}#{ep}#{at} · last: #{String.slice(get_in(entry, ["source", "name"]) || "?", 0, 45)}"
  end

  # Let the user pick an item: fzf when available (arrows + fuzzy filter),
  # else a numbered prompt. Returns the chosen item, or nil on cancel.
  # `preview` maps an item to an image URL (or nil) — rendered next to the
  # list via chafa when both chafa and a URL are available.
  # `initial` restores the cursor to that item index — used by menus that
  # re-render after an action (settings), so the cursor doesn't jump home.
  # `expect`: extra keys (fzf --expect) that resolve the picker; with a
  # non-empty list the return shape becomes {key | nil, item} — nil key
  # means plain enter.
  # `resize`: what a live terminal resize does — :reflow (default) redraws
  # the fzf list at the new size; :abort exits the picker returning
  # :resized so the caller can rebuild static content (banner, calendar
  # grid) and reopen.
  defp pick(items, describe, header, preview \\ nil, initial \\ nil, expect \\ [], resize \\ :reflow) do
    # The picker owns the screen while it draws: a line printed under fzf from
    # a background sync or scrobble scrolls the frame without fzf knowing, and
    # the cursor then sits a row off what you see.
    Laev.Quiet.hold(fn ->
      if System.find_executable("fzf"),
        do: pick_fzf(items, describe, header, preview, initial, expect, resize),
        else: pick_number(items, describe, header, expect)
    end)
  end

  # Runs inside fzf's preview pane: {2} is the poster URL column. Downloads
  # once into a tmp cache, renders with chafa sized to the pane.
  #
  # Two portability guards, both learned from macOS: the cache name falls back
  # from md5sum (GNU) to md5 -q (BSD) to the bare URL, because an empty hash
  # made the "file" the cache directory itself and every preview came out
  # blank; and a failed render retries as block symbols, so a terminal-specific
  # format the local chafa doesn't have degrades to art instead of nothing.
  # QUALITY_FILE is the per-row file the quality watcher writes; it appears a
  # moment after the cursor lands, and fzf is told to redraw the pane then.
  @poster_preview ~S"""
  q="QUALITY_FILE"; [ -s "$q" ] && { cat "$q"; echo; echo; }; url={2}; if [ "$url" = "-" ]; then echo; else d="${TMPDIR:-/tmp}/laev-posters"; mkdir -p "$d"; h=$(printf %s "$url" | md5sum 2>/dev/null | cut -c1-16); [ -n "$h" ] || h=$(printf %s "$url" | md5 -q 2>/dev/null | cut -c1-16); [ -n "$h" ] || h=$(printf %s "$url" | tr -dc 'A-Za-z0-9' | tail -c 24); f="$d/$h"; [ -s "$f" ] || curl -sL "$url" -o "$f" 2>/dev/null; sz=--size=${FZF_PREVIEW_COLUMNS}x${FZF_PREVIEW_LINES}; chafa CHAFA_OPTS $sz "$f" 2>/dev/null || chafa -f symbols --symbols block $sz "$f" 2>/dev/null || echo; fi
  """ |> String.trim()

  @poster_cache_max_age_s 30 * 24 * 3600

  defp prune_posters do
    dir = Path.join(System.tmp_dir!(), "laev-posters")
    cutoff = System.os_time(:second) - @poster_cache_max_age_s

    case File.ls(dir) do
      {:ok, names} ->
        for name <- names,
            path = Path.join(dir, name),
            {:ok, %{mtime: mtime}} <- [File.stat(path, time: :posix)],
            mtime < cutoff do
          File.rm(path)
        end

        :ok

      _ ->
        :ok
    end
  end

  # Inside fzf's preview pipe chafa can't auto-detect terminal graphics, so
  # it silently degrades to colored block characters. Force the pixel
  # protocol by terminal identity instead; block symbols only as last resort.
  # LAEV_POSTERS=ascii swaps the whole thing for colored ASCII art —
  # foreground glyphs only; =ascii-bg additionally paints cell backgrounds.
  defp poster_preview_script(path) do
    term = System.get_env("TERM") || ""
    program = System.get_env("TERM_PROGRAM") || ""

    chafa_opts =
      cond do
        Config.posters() == "ascii" -> "-f symbols -c full --symbols ascii --fg-only"
        Config.posters() == "ascii-bg" -> "-f symbols -c full --symbols ascii"
        String.contains?(term, "foot") -> "-f sixels"
        String.contains?(term, "kitty") or String.contains?(term, "ghostty") -> "-f kitty"
        program in ["ghostty", "kitty", "WezTerm"] -> "-f kitty"
        program == "iTerm.app" or System.get_env("LC_TERMINAL") == "iTerm2" -> "-f iterm"
        true -> "-f symbols --symbols block"
      end

    @poster_preview
    |> String.replace("CHAFA_OPTS", chafa_opts)
    |> String.replace("QUALITY_FILE", quality_file(path, "{1}"))
  end

  # Poster pane sizing: scales with the live terminal (measured per picker,
  # so resizing between menus just works), and below a minimum size posters
  # are skipped entirely — a pane that small is clutter, not art.
  @poster_min_cols 80
  @poster_min_rows 14

  # Live-resize floor, in PANE cells (fzf's <N(hidden) threshold compares
  # the preview pane's own width, NOT the terminal's — measured empirically;
  # a terminal-sized threshold here collapses the pane on normal displays).
  @poster_min_pane 35

  defp posters_fit? do
    {rows, cols} = tty_size()
    cols >= @poster_min_cols and rows >= @poster_min_rows
  end

  # Pane share per terminal-width tier; ASCII art gets more cells than
  # pixels because it needs them to stay readable.
  defp poster_tiers do
    if Config.posters() in ["ascii", "ascii-bg"], do: {50, 44, 38}, else: {42, 36, 30}
  end

  defp poster_width do
    {_rows, cols} = tty_size()
    {wide, mid, narrow} = poster_tiers()

    cond do
      cols >= 160 -> wide
      cols >= 120 -> mid
      true -> narrow
    end
  end

  # Live resize: Erlang spawns port children into their own session with no
  # controlling terminal, so fzf never receives SIGWINCH — it can't notice a
  # resize on its own (its `resize` event never fires under laev). The
  # escript, which does stay on the tty, polls the size instead and pushes a
  # recomputed layout + preview refresh into fzf over its --listen HTTP API.
  defp start_resize_watcher(port_file, api_key, mode, marker) do
    Laev.Scope.spawn(fn ->
      case await_fzf_port(port_file, 50) do
        nil -> :ok
        port -> watch_resize(port, api_key, tty_size(), mode, marker)
      end
    end)
  end

  # What exists for the row the cursor is on, fetched only for that row.
  #
  # fzf reports its own state over the same --listen API the resize watcher
  # uses, so laev can follow the cursor and ask the indexers about one title at
  # a time — the alternative, pricing every row in the list up front, would be
  # twenty searches to answer a question about one. The answer goes in a file
  # named after the row, which the preview pane reads, and fzf is told to
  # redraw the pane once it lands.
  defp start_quality_watcher(port_file, api_key, metas, path, render, preview?) do
    if Enum.any?(metas) do
      Laev.Scope.spawn(fn ->
        case await_fzf_port(port_file, 50) do
          nil -> :ok
          port ->
            watch_quality(
              port,
              api_key,
              %{metas: metas, path: path, render: render, preview?: preview?},
              %{seen: nil, since: 0, tried: MapSet.new()}
            )
        end
      end)
    end
  end

  # A row is priced only once you have stayed on it, and each row is attempted
  # at most once per screen. Rows passed over on the way somewhere cost
  # nothing, and an indexer having a bad day can't be asked twenty times.
  @quality_dwell_ms 1_500

  defp watch_quality(port, api_key, ctx, seen) do
    Process.sleep(400)
    index = fzf_state(port, api_key)[:index]
    now = System.monotonic_time(:millisecond)

    # The clock restarts whenever the cursor moves, so dwell is measured on the
    # row itself rather than on how long the picker has been open.
    seen = if index == seen.seen, do: seen, else: %{seen | seen: index, since: now}

    stayed? =
      is_integer(index) and now - seen.since >= @quality_dwell_ms and
        not MapSet.member?(seen.tried, index)

    meta = is_integer(index) && Enum.at(ctx.metas, index)

    seen =
      if stayed? and is_map(meta) do
        price_row(port, api_key, ctx, index, meta)
        %{seen | tried: MapSet.put(seen.tried, index)}
      else
        seen
      end

    watch_quality(port, api_key, ctx, seen)
  end

  defp price_row(port, api_key, ctx, index, meta) do
    case Laev.Quality.cached(meta.type, meta.id) do
      # Already known: the row label was built with it, so only the preview
      # pane needs telling.
      nil ->
        write_quality_file(ctx.path, index, meta)
        show_quality(port, api_key, ctx)

      tally ->
        write_quality_line(ctx.path, index, tally)
        if ctx.preview?, do: post_fzf(port, api_key, "refresh-preview")
    end
  end

  # The tally has to reach two places: the preview pane reads its file, and the
  # row label is built from the cache — so the list is rewritten and reloaded.
  # Without that the badge would only appear the next time the screen was
  # opened.
  #
  # A reload resets fzf's cursor, so it has to be told where to put it back —
  # and the answer is read *now*, not from before the lookup. A search takes
  # about a second, which is long enough to have moved on: restoring the
  # position the cursor had when the lookup started would drag you back to the
  # row it was about, which is exactly what it must not do.
  defp show_quality(port, api_key, ctx) do
    File.write(ctx.path, ctx.render.())
    position = fzf_state(port, api_key)[:position] || 0

    reload = "reload(cat #{ctx.path})+pos(#{position + 1})"
    post_fzf(port, api_key, if(ctx.preview?, do: reload <> "+refresh-preview", else: reload))
  end

  defp write_quality_file(path, index, meta) do
    write_quality_line(path, index, Laev.Quality.fetch(meta.type, meta.id, meta.titles, meta.year))
  rescue
    _ -> :ok
  end

  defp write_quality_line(path, index, tally) do
    case Laev.Quality.line(tally) do
      nil -> :ok
      line -> File.write(quality_file(path, index), IO.ANSI.format([:faint, "  " <> line, :reset]))
    end
  end

  defp quality_file(path, index), do: "#{path}-quality-#{index}"

  # fzf's own view of itself: which item the cursor is on (`index`, stable
  # across filtering) and where that sits on screen (`position`, which is what
  # a reload has to be told to restore).
  defp fzf_state(port, api_key) do
    case Req.get("http://127.0.0.1:#{port}",
           headers: [{"x-api-key", api_key}],
           retry: false,
           receive_timeout: 2_000
         ) do
      {:ok, %{status: 200, body: %{"current" => %{"index" => index}} = body}} ->
        %{index: index, position: body["position"]}

      _ ->
        %{}
    end
  rescue
    _ -> %{}
  end

  defp poster_of({poster, _meta}), do: poster || "-"
  defp poster_of(poster) when is_binary(poster), do: poster
  defp poster_of(_), do: "-"

  # fzf picks a random port (--listen 0) and tells us via the start bind.
  defp await_fzf_port(_file, 0), do: nil

  defp await_fzf_port(file, tries) do
    with {:ok, contents} <- File.read(file),
         {port, _} <- Integer.parse(String.trim(contents)) do
      port
    else
      _ ->
        Process.sleep(100)
        await_fzf_port(file, tries - 1)
    end
  end

  defp watch_resize(port, api_key, last_size, mode, marker) do
    Process.sleep(300)
    size = tty_size()

    if size != last_size do
      case mode do
        # poster pickers: re-measure, recompute pane tier, re-render chafa
        :preview ->
          push_poster_layout(port, api_key)

        # plain pickers: a clear-screen makes fzf re-measure and reflow
        :reflow ->
          post_fzf(port, api_key, "clear-screen")

        # static-content screens: bail out of fzf so the caller rebuilds
        # the whole screen (banner/panel/grid) at the new size
        :abort ->
          File.touch!(marker)
          post_fzf(port, api_key, "abort")
      end
    end

    watch_resize(port, api_key, size, mode, marker)
  end

  # Two pushes: clear-screen makes fzf re-measure the terminal (it renders
  # at the stale size otherwise), then — once that redraw has landed — the
  # recomputed pane layout plus a preview re-render at the true new size.
  defp push_poster_layout(port, api_key) do
    post_fzf(port, api_key, "clear-screen")
    Process.sleep(150)

    post_fzf(
      port,
      api_key,
      "change-preview-window(right,#{poster_width()}%,border-left," <>
        "<#{@poster_min_pane}(hidden))+refresh-preview"
    )
  end

  defp post_fzf(port, api_key, command) do
    Req.post("http://127.0.0.1:#{port}",
      body: command,
      headers: [{"x-api-key", api_key}],
      retry: false,
      receive_timeout: 2_000
    )

    :ok
  rescue
    _ -> :ok
  end

  # Rows/columns of the terminal fzf will draw on. Must be asked in-process:
  # System.cmd children are spawned without a controlling terminal, so
  # `stty size </dev/tty` fails there even when laev itself is at one.
  defp tty_size do
    case {:io.rows(), :io.columns()} do
      {{:ok, rows}, {:ok, cols}} when rows > 0 and cols > 0 -> {rows, cols}
      _ -> {24, 80}
    end
  end

  defp pick_fzf(items, describe, header, preview, initial, expect, resize) do
    expect_arg = if expect == [], do: "", else: ~s(--expect=#{Enum.join(expect, ",")} )
    # fzf positions are 1-based; pos(1) is where it starts anyway. --sync
    # is required with start:pos — without it the jump races the async list
    # load and silently lands on row 1.
    pos = if initial && initial > 0, do: "+pos(#{initial + 1})", else: ""
    sync = if pos == "", do: "", else: "--sync "

    preview? =
      preview != nil and Config.posters() != "off" and
        System.find_executable("chafa") != nil and posters_fit?()
    if preview?, do: prune_posters()

    # A preview callback returns a poster URL, or {poster, meta} where meta
    # names the title — enough for the quality watcher to look it up for
    # whichever row the cursor lands on.
    # Asked of every list that has one, poster pane or not: what the quality
    # watcher needs is the title, and that has nothing to do with whether
    # chafa is installed.
    previews = if preview != nil, do: Enum.map(items, preview), else: []

    metas =
      Enum.map(previews, fn
        {_poster, meta} -> meta
        _ -> nil
      end)

    # Rebuilt rather than cached, so a reload picks up a badge that arrived
    # since — the labels read the quality cache as they are built.
    render = fn ->
      items
      |> Enum.with_index()
      |> Enum.map_join("\n", fn {item, i} ->
        if preview?,
          do: "#{i}\t#{poster_of(Enum.at(previews, i))}\t#{describe.(item)}",
          else: "#{i}\t#{describe.(item)}"
      end)
    end

    path = Path.join(System.tmp_dir!(), "laev-fzf-#{System.os_time(:millisecond)}")
    File.write!(path, render.())
    port_file = path <> "-port"

    fzf =
      if preview? do
        # No --height: fullscreen on the alternate screen. An adaptive height
        # (~N%) would cap the window — and thus the poster, which keeps its
        # 2:3 aspect and is height-bound — at the list length.
        # The port file path is baked in literally: fzf runs binds in its own
        # $SHELL, where the outer sh's positional args don't exist.
        ~s(fzf --ansi --delimiter='\t' --with-nth=3.. --no-multi --reverse ) <> sync <> expect_arg <>
          ~s(--header="$2" ) <>
          ~s[--preview-window='right,#{poster_width()}%,border-left,<#{@poster_min_pane}(hidden)' ] <>
          ~s[--listen 0 --bind 'start:execute-silent(echo "$FZF_PORT" > #{port_file})#{pos}' ] <>
          ~s(--preview '#{poster_preview_script(path)}' < "$1")
      else
        ~s(fzf --ansi --delimiter='\t' --with-nth=2.. --no-multi --reverse --height=~60% ) <>
          sync <> expect_arg <>
          ~s[--listen 0 --bind 'start:execute-silent(echo "$FZF_PORT" > #{port_file})#{pos}' ] <>
          ~s(--header="$2" < "$1")
      end

    api_key = Base.encode16(:crypto.strong_rand_bytes(12))
    marker = path <> "-resized"
    mode = if preview?, do: :preview, else: resize
    watcher = start_resize_watcher(port_file, api_key, mode, marker)
    quality_watcher = start_quality_watcher(port_file, api_key, metas, path, render, preview?)
    if metas != [], do: Laev.Scope.spawn(fn -> Laev.Quality.prune() end)

    try do
      # fzf draws its UI on /dev/tty, reads the list from the redirected file,
      # and prints the chosen line on stdout — safe to run under System.cmd.
      case System.cmd("sh", ["-c", fzf, "sh", path, header],
             env: [{"FZF_API_KEY", api_key}]
           ) do
        {out, 0} ->
          {key, line} =
            if expect == [] do
              {nil, out}
            else
              # --expect prints the pressed key on its own line (empty for
              # plain enter), then the selection.
              case String.split(out, "\n", parts: 2) do
                [k, rest] -> {if(k == "", do: nil, else: k), rest}
                [only] -> {nil, only}
              end
            end

          {i, _} = line |> String.trim() |> Integer.parse()
          item = Enum.at(items, i)
          if expect == [], do: item, else: {key, item}

        {_, _cancelled} ->
          # An abort triggered by the resize watcher (marker present) is
          # not the user pressing esc — report it so the caller re-renders.
          if File.exists?(marker) do
            File.rm(marker)
            :resized
          else
            nil
          end
      end
    after
      Process.exit(watcher, :kill)
      if quality_watcher, do: Process.exit(quality_watcher, :kill)
      Enum.each(Path.wildcard(path <> "-quality-*"), &File.rm/1)
      File.rm(path)
      File.rm(port_file)
      File.rm(marker)
    end
  end

  defp pick_number(items, describe, header, expect) do
    items
    |> Enum.with_index(1)
    |> Enum.each(fn {item, i} ->
      IO.puts(String.pad_leading("#{i}", 3) <> ". " <> describe.(item))
    end)

    case IO.gets("#{header} (number, empty to quit) ") do
      :eof ->
        nil

      line ->
        case Integer.parse(String.trim(line)) do
          {n, ""} when n >= 1 and n <= length(items) ->
            item = Enum.at(items, n - 1)
            if expect == [], do: item, else: {nil, item}

          _ ->
            nil
        end
    end
  end

  # Everything that decides trust leads in fixed-width columns, so the eye
  # never has to parse release names:
  #   ★ 4K    15.9GB  CAM  1322s  RD  Name…  [h265 · …]
  # seeders "—" = library/cached copies (no swarm involved, count unknown);
  # RD/TB = which debrid provider serves this stream (probed rows only).
  defp describe(s), do: describe(s, nil)

  defp describe(s, stream) do
    # ⚡ is a double-width glyph in most terminals; ★ is single-width — pad
    # so every prefix occupies 3 terminal cells and the columns line up.
    prefix =
      case Map.get(s, :cached) do
        :library -> "★  "
        true -> "⚡ "
        _ -> "   "
      end

    res =
      case s.resolution do
        "2160p" -> "4K"
        nil -> "?"
        other -> other
      end

    size = String.replace(s.size_human || "?", " ", "")
    lang = Map.get(s, :lang)
    cam? = s.source == "CAM"
    # Library/cached copies aren't "0 seeders" — they're already stored on
    # the debrid side, the safest thing on the list: ✓ instead of a count.
    seeders =
      cond do
        s.seeders && s.seeders > 0 -> "#{s.seeders}s"
        Map.get(s, :cached) in [:library, true] -> "✓"
        true -> "0s"
      end

    debrid =
      case stream && Map.get(stream, :provider) do
        :torbox -> "TB"
        :rd -> "RD"
        _ -> if Map.get(s, :cached) in [:library, true], do: "RD", else: ""
      end

    # BluRay/WEB/HDTV granularity stays in the details ("HD" alone doesn't
    # say remux vs webrip); CAM there would just repeat the column.
    # Probed RD streams know their real audio tracks; that replaces both the
    # name-derived "lang:xx" hint and the Torrentio flag suffix. Audio tagged
    # `und` is common, so subtitles alone don't retire the hint — they're
    # appended to it.
    tracks = stream && Map.get(stream, :tracks)
    audio_known? = match?(%{audio: [_ | _]}, tracks)

    details =
      [s.codec, s.audio, !cam? && s.source, !audio_known? && Map.get(s, :langs) in [nil, []] && lang && "lang:#{lang}", Map.get(s, :provider)]
      |> Enum.reject(&(&1 in [nil, false]))
      |> Enum.join(" · ")

    langs = Map.get(s, :langs) || []
    flags = if audio_known? or langs == [], do: "", else: "  " <> Enum.join(langs, "\u00b7")
    track_label = if Tracks.label(tracks) == "", do: "", else: "  " <> Tracks.label(tracks)
    lang_suffix = flags <> track_label

    prefix <>
      String.pad_trailing(res, 6) <>
      String.pad_trailing(size, 9) <>
      String.pad_trailing(if(cam?, do: "CAM", else: "HD"), 4) <>
      String.pad_trailing(seeders, 6) <>
      String.pad_trailing(debrid, 3) <>
      truncate(s.name, 52) <> lang_suffix <> "  [#{details}]"
  end

  defp truncate(name, max) do
    if String.length(name) > max, do: String.slice(name, 0, max - 1) <> "…", else: name
  end

  # ── resolve / play ────────────────────────────────────────────────

  defp resolve(argv) do
    {magnet, opts} = magnet_args(argv, "resolve")

    case Providers.resolve_magnet(magnet, opts) do
      {:ok, stream} -> IO.puts(Jason.encode!(stream))
      {:error, reason} -> die_resolve(reason)
    end
  end

  defp play(argv) do
    {target, opts} = magnet_args(argv, "play")

    url =
      case target do
        "magnet:" <> _ ->
          case Providers.resolve_magnet(target, opts) do
            {:ok, stream} -> stream.url
            {:error, reason} -> die_resolve(reason)
          end

        "http" <> _ ->
          target

        other ->
          die("play needs a magnet link or URL, got: #{String.slice(other, 0, 40)}")
      end

    # No ctx for a bare magnet or URL — there is no title to keep a position
    # for — but it still goes to whichever player is configured.
    Player.play(nil, url, [])
    IO.puts(Jason.encode!(%{playing: url}))
  end

  defp magnet_args(argv, cmd) do
    {opts, args, invalid} =
      OptionParser.parse(argv, strict: [season: :integer, episode: :integer])

    check_invalid(invalid)

    unless Providers.any_configured?() do
      die("no debrid provider configured (RD_TOKEN or TORBOX_API_KEY) — run: laev setup")
    end

    case args do
      [target] -> {target, Keyword.take(opts, [:season, :episode])}
      _ -> die("#{cmd} needs exactly one magnet link (quote it!)")
    end
  end

  defp die_resolve({:not_cached, status, progress}) do
    die(%{error: "not cached on Real-Debrid", status: status, progress: progress})
  end

  defp die_resolve({:rd, 401, _}), do: die(rd_auth_error())
  defp die_resolve({:rd, 401}), do: die(rd_auth_error())

  defp die_resolve(reason), do: die("resolve failed: #{inspect(reason)}")

  # ── config ────────────────────────────────────────────────────────

  # `laev colors` — prints the raw terminal palette query + what laev derived,
  # so a theme-aware-logo issue can be diagnosed on the real terminal.
  defp debug_colors do
    cfg = config_palette()
    osc = if map_size(cfg) >= 2, do: %{}, else: query_palette()
    palette = Map.merge(osc, cfg)

    source =
      cond do
        logo_override() -> "LAEV_LOGO_COLORS override"
        map_size(cfg) >= 2 -> "terminal config file"
        map_size(osc) >= 2 -> "live OSC-4 query"
        true -> "fallback (red to gold)"
      end

    IO.puts(:stderr, "palette source: #{source} (#{map_size(palette)} colors)")

    for {i, {r, g, b}} <- Enum.sort(palette) do
      IO.puts(:stderr, "  color #{i}: rgb(#{r},#{g},#{b}) sat=#{Float.round(saturation({r, g, b}), 2)}")
    end

    case ramp_anchors() do
      {{r0, g0, b0}, {r1, g1, b1}} ->
        IO.puts(:stderr, "logo gradient: rgb(#{r0},#{g0},#{b0}) -> rgb(#{r1},#{g1},#{b1})")
    end

    if map_size(palette) < 2 and logo_override() == nil do
      IO.puts(:stderr, "\n(could not read the theme palette — set " <>
        "LAEV_LOGO_COLORS to two hex colors to pick the gradient manually.)")
    end
  end

  # ── TMDB account (ratings) ────────────────────────────────────────

  defp tmdb_account(["login" | _]), do: or_die(run_tmdb_login())

  defp tmdb_account(["import" | _]), do: or_die(run_tmdb_import())

  defp tmdb_account(["import-imdb" | rest]), do: or_die(run_imdb_import(rest))

  defp tmdb_account(["logout" | _]) do
    save_setting("TMDB_SESSION_ID", "")
    IO.puts(:stderr, "unlinked from your TMDB account — metadata still works, ratings won't send.")
  end

  defp tmdb_account(_) do
    if Tmdb.account?(),
      do: IO.puts(:stderr, "TMDB: linked#{if name = Tmdb.account_name(), do: " as #{name}"} — laev tmdb logout to unlink"),
      else: IO.puts(:stderr, "TMDB: metadata only — run: laev tmdb login  (to rate episodes)")
  end

  defp run_tmdb_import do
    if not Tmdb.account?() do
      {:error, "not linked to TMDB — run: laev tmdb login"}
    else
      IO.puts(:stderr, "")
      finish_tmdb_import(Laev.Ratings.import_from_tmdb(&IO.puts(:stderr, "  #{&1}")))
    end
  end

  # An IMDb ratings export, which is the only place the dates live.
  #
  # TMDB's own rated endpoints carry no rating date at all, so a catalogue
  # copied there from IMDb — a decade of it, for the account this was found on —
  # imports as a thousand titles with nothing to say when any of it happened.
  # The export has a day per title, and that is what this is for.
  defp run_imdb_import([]) do
    IO.puts(:stderr, IO.ANSI.format([:faint, "\n  Download your ratings from imdb.com/list/ratings (Export), then:\n", :reset]))
    IO.puts(:stderr, "    laev tmdb import-imdb ~/Downloads/ratings.csv\n")
    {:error, "no file given"}
  end

  defp run_imdb_import([path | _]) do
    path = Path.expand(path)

    if File.regular?(path) do
      IO.puts(:stderr, "")

      case Laev.Ratings.import_imdb_csv(path, &IO.puts(:stderr, "  #{&1}")) do
        %{} = counts -> finish_imdb_import(counts)
        {:error, :not_an_imdb_export} -> {:error, "that file doesn't look like an IMDb ratings export"}
        other -> {:error, "couldn't read that export: #{inspect(other)}"}
      end
    else
      {:error, "no such file: #{path}"}
    end
  end

  defp finish_imdb_import(counts) do
    IO.puts(
      :stderr,
      IO.ANSI.format([
        :green,
        "\n  ✓ dated #{counts.dated} titles by when you rated them",
        :reset,
        :faint,
        describe_imdb_rest(counts),
        :reset
      ])
    )

    :ok
  end

  defp describe_imdb_rest(counts) do
    [
      counts.marked > 0 && "#{counts.marked} newly marked watched",
      counts.already > 0 && "#{counts.already} already were",
      counts.partial > 0 && "#{counts.partial} left alone (you're partway through them here)",
      counts.skipped > 0 && "#{counts.skipped} episode rows left to their shows",
      counts.unresolved > 0 && "#{counts.unresolved} not found on TMDB"
    ]
    |> Enum.filter(& &1)
    |> case do
      [] -> ""
      parts -> "\n  " <> Enum.join(parts, " · ")
    end
  end

  defp finish_tmdb_import(result) do
    case result do
      %{} = counts ->
        IO.puts(
          :stderr,
          IO.ANSI.format([
            :green,
            "\n  ✓ marked #{counts.marked} as watched",
            :reset,
            :faint,
            describe_import_rest(counts),
            :reset
          ])
        )

        if counts.marked > 0 do
          IO.puts(:stderr, IO.ANSI.format([:faint, "  working out runtimes — one-time, then stats are instant…", :reset]))
          totals = Laev.Stats.all_time()
          IO.puts(:stderr, "  stats now: #{Laev.Stats.duration(totals.seconds)} across #{length(totals.titles)} titles")
        end

        :ok

      {:error, reason} ->
        {:error, "couldn't read your ratings (#{inspect(reason)})"}
    end
  end

  defp run_tmdb_login do
    cond do
      not Tmdb.configured?() ->
        {:error, "TMDB_API_KEY is not set — run: laev setup"}

      not tty?() ->
        {:error, "tmdb login is interactive — run it at a terminal"}

      true ->
        case Tmdb.start_login() do
          {:ok, token, url} ->
            IO.puts(:stderr, "approve laev on TMDB, then come back here:")
            IO.puts(:stderr, IO.ANSI.format([:bright, "  #{url}", :reset]))
            browser_open(url)
            IO.gets("  press enter once you've approved it… ")

            case Tmdb.finish_login(token) do
              {:ok, session} ->
                save_setting("TMDB_SESSION_ID", session)
                name = Tmdb.account_name()

                IO.puts(:stderr, IO.ANSI.format([:green, "✓ linked to TMDB#{if name, do: " as #{name}"}", :reset]))
                IO.puts(:stderr, "you can now rate episodes and films from the Now Playing menu.")

              {:error, reason} ->
                {:error, "TMDB login failed: #{inspect(reason)} (was it approved?)"}
            end

          {:error, reason} ->
            {:error, "TMDB wouldn't start a login: #{inspect(reason)}"}
        end
    end
  end


  defp describe_import_rest(counts) do
    [
      counts.already > 0 && "#{counts.already} already were",
      counts.partial > 0 && "#{counts.partial} left alone (you're partway through them here)",
      counts.failed > 0 && "#{counts.failed} couldn't be written"
    ]
    |> Enum.filter(& &1)
    |> case do
      [] -> ""
      parts -> " — " <> Enum.join(parts, ", ")
    end
  end

  # Rating what you just watched, on the one service that rates episodes
  # individually and whose key laev already holds. Half steps, because that is
  # TMDB's scale: 8.5 is a real score there.
  defp rate_on_tmdb(%{type: "tv", tmdb_id: id, season: season, episode: episode} = ctx)
       when is_integer(season) and is_integer(episode) do
    prompt_rating(
      playing_desc(ctx),
      Tmdb.episode_rating(id, season, episode),
      &Tmdb.rate_episode(id, season, episode, &1),
      fn -> Tmdb.clear_episode_rating(id, season, episode) end
    )
  end

  defp rate_on_tmdb(%{type: "movie", tmdb_id: id} = ctx) do
    prompt_rating(playing_desc(ctx), Tmdb.movie_rating(id), &Tmdb.rate_movie(id, &1), fn ->
      Tmdb.clear_movie_rating(id)
    end)
  end

  defp rate_on_tmdb(_ctx), do: :ok

  # Rating the show itself, with what you made of its episodes in front of you.
  # The average is the useful number here — you already decided episode by
  # episode, so the question is only whether the whole is more than that or less.
  defp rate_series_on_tmdb(%{type: "tv", tmdb_id: id, title: title}) do
    prompt_rating(
      "#{title} — the whole series",
      Tmdb.tv_rating(id),
      &Tmdb.rate_tv(id, &1),
      fn -> Tmdb.clear_tv_rating(id) end,
      suggest: Tmdb.episode_average(id)
    )
  end

  defp rate_series_on_tmdb(_ctx), do: :ok

  defp rating_row(label) do
    if Tmdb.account?(),
      do: "☆  " <> label,
      else: IO.iodata_to_binary(IO.ANSI.format_fragment([:faint, "☆  ", label, " — needs a TMDB login", :reset]))
  end

  defp mal_rating_row(label) do
    if Laev.MAL.authenticated?(),
      do: "☆  " <> label,
      else:
        IO.iodata_to_binary(
          IO.ANSI.format_fragment([:faint, "☆  ", label, " — needs a MyAnimeList login", :reset])
        )
  end

  defp explain_tmdb_login do
    IO.puts(
      :stderr,
      IO.ANSI.format([
        "\n  Rating needs your TMDB account — one browser approval, with the key laev already has.\n",
        :bright,
        "    laev tmdb login",
        :reset,
        :faint,
        "   (or Settings → 🔌 Integrations → ⭐ TMDB account)\n",
        :reset
      ])
    )

    IO.gets("  press enter to go back… ")
  end

  # Scores with words next to them, highest first — a 7 means nothing on its own
  # and "good" does. Typing a number into a prompt is also the one moment in the
  # whole app where the arrow keys stop working, which is reason enough.
  # One list, on Laev.Ratings, because a second interface needs the same words.
  defp prompt_rating(what, current, submit, clear, opts \\ []) do
    service = opts[:service] || "TMDB"
    rated? = is_number(current)
    # TMDB has always stored half steps and laev only offered whole ones, so a
    # film better than a seven and not an eight had to be rounded. MyAnimeList
    # stores integers, so there is nothing to offer there — asking for 8.5 and
    # silently sending 9 would be worse than not asking.
    scores = Laev.Ratings.score_steps(opts[:steps] || :half)
    items = scores ++ if(rated?, do: [:clear], else: [])
    suggestion = opts[:suggest]

    # Start on what you gave it last time — the exact half step if that is what
    # it was; failing that, on what your episodes already say, so agreeing with
    # yourself is one keypress.
    start_at =
      cond do
        rated? -> current
        match?({_average, _count}, suggestion) -> elem(suggestion, 0)
        true -> 7
      end

    initial = nearest_score(scores, start_at)

    header =
      "how was #{what}?" <>
        if(rated?, do: " · you gave it #{trim_score(current)}", else: "") <>
        suggestion_note(suggestion) <> " · esc to skip"

    case pick(items, &describe_score/1, header, nil, initial) do
      {score, _label} -> submit_rating(fn -> submit.(score) end, "rated #{score}/10 on #{service}", service)
      :clear -> submit_rating(clear, "rating removed on #{service}", service)
      _ -> :ok
    end
  end

  # "your episodes average 8.3 (12 rated)" — the number the decision hangs on.
  defp suggestion_note({average, count}) when is_number(average) and count > 0 do
    " · your episodes average #{Float.round(average, 1)} (#{count} rated)"
  end

  defp suggestion_note(_suggestion), do: ""

  # The row to open on: the offered score closest to what is already there. An
  # average of 8.3 opens on 8.5 where halves are offered and on 8 where they
  # are not, rather than on whatever `round/1` made of it.
  defp nearest_score(scores, wanted) when is_number(wanted) do
    scores
    |> Enum.with_index()
    |> Enum.min_by(fn {{score, _word}, _index} -> abs(score - wanted) end)
    |> elem(1)
  end

  defp nearest_score(_scores, _wanted), do: 0

  defp describe_score(:clear), do: "✕  remove my rating"

  defp describe_score({score, label}) do
    String.pad_leading(trim_score(score), 4) <>
      "  " <> IO.iodata_to_binary(IO.ANSI.format_fragment([:faint, label, :reset]))
  end

  defp submit_rating(action, done, service) do
    case action.() do
      {:ok, _rating} -> IO.puts(:stderr, IO.ANSI.format([:green, "  ✓ #{done}", :reset]))
      :ok -> IO.puts(:stderr, IO.ANSI.format([:green, "  ✓ #{done}", :reset]))
      :skip -> IO.puts(:stderr, "  not linked to #{service} — nothing sent")
      {:error, :no_session} -> IO.puts(:stderr, "  not linked to TMDB — run: laev tmdb login")
      {:error, reason} -> IO.puts(:stderr, "  couldn't send that to #{service} (#{inspect(reason)})")
    end
  end

  defp trim_score(value) do
    if value == trunc(value), do: "#{trunc(value)}", else: "#{value}"
  end

  # ── MyAnimeList ───────────────────────────────────────────────────

  defp mal(["login" | _]), do: or_die(run_mal_login())

  defp mal(["import" | _]), do: or_die(run_mal_import())

  defp mal(["logout" | _]) do
    Laev.MAL.logout()
    IO.puts(:stderr, "unlinked from MyAnimeList.")
  end

  defp mal(_) do
    cond do
      not Laev.MAL.configured?() ->
        IO.puts(:stderr, "MyAnimeList: not configured (owner sets MAL_CLIENT_ID). ")

      Laev.MAL.authenticated?() ->
        IO.puts(
          :stderr,
          "MyAnimeList: linked as #{Laev.MAL.username() || "?"} — " <>
            "laev mal import pulls your list in, laev mal logout unlinks"
        )

      true ->
        IO.puts(:stderr, "MyAnimeList: not linked — run: laev mal login")
    end
  end

  # The command line gets an exit code; a menu gets its screen back. These cores
  # answer :ok | {:error, message} so each caller can do its own kind of failing —
  # die/1 from a menu halts the whole app over one failed request, which it did.
  defp or_die(:ok), do: :ok
  defp or_die({:error, message}), do: die(message)

  # The menu's side of the same bargain: say what went wrong and hand the
  # screen back.
  defp menu_step(run) do
    case run.() do
      {:error, message} -> IO.puts(:stderr, IO.ANSI.format([:red, "  ✗ ", :reset, message]))
      _ -> :ok
    end
  end

  defp run_mal_login do
    cond do
      not Laev.MAL.configured?() ->
        {:error, "MAL_CLIENT_ID is not set — the app owner configures it in #{Config.path()}"}

      not tty?() ->
        {:error, "mal login is interactive — run it at a terminal"}

      true ->
        IO.puts(:stderr, "opening MyAnimeList in your browser — approve access, then come back…")
        IO.puts(:stderr, IO.ANSI.format([:faint, "(redirect: #{Laev.MAL.redirect_uri()})", :reset]))

        case Laev.MAL.login(&browser_open/1) do
          {:ok, user} ->
            IO.puts(:stderr, IO.ANSI.format([:green, "✓ linked to MyAnimeList as #{user}", :reset]))
            IO.puts(:stderr, "anime you watch will now scrobble to your list automatically.")

          {:error, reason} ->
            {:error, "MAL login failed: #{inspect(reason)}"}
        end
    end
  end

  defp run_mal_import do
    if not Laev.MAL.authenticated?() do
      {:error, "not linked to MyAnimeList — run: laev mal login"}
    else
      IO.puts(:stderr, "")
      finish_mal_import(Laev.Ratings.import_from_mal(&IO.puts(:stderr, IO.ANSI.format([:faint, "  #{&1}", :reset]))))
    end
  end

  defp finish_mal_import(result) do
    case result do
      %{} = counts ->
        IO.puts(:stderr, IO.ANSI.format([:green, "\n  ✓ " <> describe_mal_import(counts), :reset, :faint, mal_import_rest(counts), :reset]))

        IO.puts(
          :stderr,
          IO.ANSI.format([
            :faint,
            "  from #{counts.anime} anime on your list · MAL counts #{counts.episodes} episodes, #{counts.hours}h\n",
            :reset
          ])
        )

        if counts.carried > 0 do
          IO.puts(
            :stderr,
            IO.ANSI.format([
              :faint,
              "  #{counts.carried} anime had progress here the list hadn't heard about — sent up.\n",
              :reset
            ])
          )
        end

        if counts.cleared > 0 do
          IO.puts(
            :stderr,
            IO.ANSI.format([
              :faint,
              "  #{counts.cleared} anime marks that were filed under TMDB ids were cleared — " <>
                "MyAnimeList is the record for anime now.\n",
              :reset
            ])
          )
        end

        if counts.marked > 0 do
          totals = Laev.Stats.all_time()

          IO.puts(
            :stderr,
            "  stats now: #{Laev.Stats.duration(totals.seconds)} in all · " <>
              "#{Laev.Stats.duration(totals.anime.seconds)} of it anime"
          )
        end

        :ok

      {:error, reason} ->
        {:error, "couldn't read your MyAnimeList list (#{inspect(reason)})"}
    end
  end

  # A second import has nothing to mark and should say so, rather than reporting
  # a day's work it didn't do.
  defp describe_mal_import(%{marked: 0, already: already}),
    do: "nothing new — all #{already} of these were already marked here"

  defp describe_mal_import(counts) do
    [
      counts.marked - counts.finished > 0 && "marked #{counts.marked - counts.finished} episodes watched",
      counts.finished > 0 && "#{counts.finished} anime finished"
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" and ")
  end

  # The "and the rest" clause, minus the part the headline just said.
  defp mal_import_rest(%{marked: 0}), do: ""
  defp mal_import_rest(counts), do: describe_import_rest(counts)

  # Everything that has to follow a launch, wherever the launch came from —
  # the search path, Continue, or re-opening what's already playing. Each of
  # these used to be wired up on the main path only, so resuming a show
  # scrobbled nothing to MAL and pushed nothing to the endpoint until the
  # session ended. One door, so a new launch site can't forget again.
  defp track_playback(ctx) do
    start_mal_scrobbler(ctx)

    # Push the fresh resume entry (title + torrent source) right away, so
    # another device can already continue this title mid-playback…
    cond do
      Laev.Sync.auto?() -> Laev.Sync.sync_quiet("saved")
      Laev.Sync.live?() -> Laev.Sync.live_push()
      true -> :ok
    end

    # …and push again when playback actually ends: the player runs detached,
    # so the sync above happens at launch and never sees this session's final
    # position or watched flag.
    start_sync_watcher(ctx)
  end

  # Fire-and-forget scrobbler: watches the position file for THIS episode and,
  # the moment it's marked watched (85%/eof), pushes progress to MAL. Exits
  # when it scrobbles, or when mpv is gone (episode abandoned early). Anime +
  # logged-in only. Never blocks the menu.
  defp start_mal_scrobbler(ctx) do
    if ctx && ctx[:anime] && is_integer(ctx.episode) && Laev.MAL.authenticated?() &&
         Config.mal_scrobble?() do
      Laev.Scope.spawn(fn -> mal_scrobble_loop(ctx, System.os_time(:second)) end)
    end

    :ok
  end

  defp mal_scrobble_loop(ctx, started) do
    Process.sleep(5_000)

    cond do
      Laev.Position.finished?(ctx) ->
        scrobble_mal(ctx)

      mal_scrobble_stale?(ctx, started) ->
        :ok

      true ->
        mal_scrobble_loop(ctx, started)
    end
  end

  defp mal_scrobble_stale?(ctx, started) do
    now = System.os_time(:second)

    case Laev.Position.last_saved_at(ctx) do
      nil -> now - started > 90
      mtime -> now - mtime > 30
    end
  end

  # Companion to the MAL scrobbler, but for sync: waits until this session's
  # playback is over — the episode finished, or the position went stale (mpv
  # closed mid-episode) — then pushes the final position + watched flag to
  # the endpoint. Dies silently with the CLI process; the exit-time sync and
  # the next launch's startup sync are the safety nets.
  defp start_sync_watcher(ctx) do
    if ctx && Laev.Sync.enabled?() and (Laev.Sync.auto?() or Laev.Sync.live?()) do
      Laev.Scope.spawn(fn -> sync_watch_loop(ctx, System.os_time(:second)) end)
    end

    :ok
  end

  defp sync_watch_loop(ctx, started) do
    Process.sleep(5_000)

    cond do
      Laev.Position.finished?(ctx) or mal_scrobble_stale?(ctx, started) ->
        if Laev.Sync.auto?(),
          do: Laev.Sync.sync_quiet("watched"),
          else: Laev.Sync.live_push()

      true ->
        sync_watch_loop(ctx, started)
    end
  end

  defp scrobble_mal(ctx) do
    with mal_id when is_integer(mal_id) <- mal_id_for(ctx) do
      total = Laev.Anime.episodes(mal_id) || anime_episode_count(ctx[:search_title] || ctx.title)

      case Laev.MAL.set_progress(mal_id, ctx.episode, total) do
        {:ok, fields} ->
          Laev.Quiet.puts(IO.ANSI.format([:faint, "  ↑ MAL: #{ctx.title} ep #{ctx.episode}", :reset]))
          adopt_list_status(mal_id, fields)

        _ ->
          :ok
      end
    end
  rescue
    _ -> :ok
  end

  # The same list of words-beside-numbers the rest of laev rates with. MAL scores
  # whole anime and nothing smaller, so this is always the series — and what you
  # made of its episodes on TMDB is exactly the number to start the cursor on.
  defp mal_rate_label(%{type: "tv"}), do: "rate the whole series on MyAnimeList"
  defp mal_rate_label(_ctx), do: "rate it on MyAnimeList"

  defp rate_on_mal(ctx) do
    case mal_id_for(ctx) do
      mal_id when is_integer(mal_id) ->
        prompt_rating(
          mal_rate_subject(ctx),
          mal_score(mal_id),
          &Laev.MAL.rate(mal_id, &1),
          # MAL has no "unrate" of its own: a score of zero is how a list says
          # this one is unscored.
          fn -> Laev.MAL.rate(mal_id, 0) end,
          service: "MyAnimeList",
          suggest: mal_suggestion(ctx),
          steps: :whole
        )

      _ ->
        IO.puts(
          :stderr,
          IO.ANSI.format([:faint, "  couldn't work out which MyAnimeList entry this is — nothing sent.", :reset])
        )

        IO.gets("  press enter to go back… ")
    end
  end

  defp mal_rate_subject(%{type: "tv", title: title}), do: "#{title} — the whole series"
  defp mal_rate_subject(%{title: title}), do: title

  defp mal_score(mal_id) do
    case Laev.MAL.list_status(mal_id) do
      %{score: score} when is_integer(score) and score > 0 -> score
      _ -> nil
    end
  end

  defp mal_suggestion(%{type: "tv", tmdb_id: id}) do
    if Tmdb.account?(), do: Tmdb.episode_average(id)
  end

  defp mal_suggestion(_ctx), do: nil

  defp explain_mal_login do
    IO.puts(
      :stderr,
      IO.ANSI.format([
        "\n  Scoring anime needs your MyAnimeList account — one browser approval.\n",
        :bright,
        "    laev mal login",
        :reset,
        :faint,
        "   (or Settings → 🔌 Integrations → 🌸 MyAnimeList)\n",
        :reset
      ])
    )

    IO.gets("  press enter to go back… ")
  end

  # Take on what the list now says, so laev agrees with it without waiting for the
  # next import. Three things, and each matters for a different screen:
  #
  #   * the anime is *described* — an anime laev has never imported (one you just
  #     started, which the list had never heard of either) has no title, episode
  #     count or episode length, and so no row on the Watchlist and no hours in
  #     the stats.
  #   * its status is whatever laev just set it to, so a new anime appears as
  #     watching rather than nothing.
  #   * the episode count is mirrored into marks, because a list keeps a count:
  #     finishing episode 7 of something you were watching elsewhere means seven
  #     episodes, and laev saying 1/13 next to a list saying 7/13 is laev being
  #     wrong.
  defp adopt_list_status(mal_id, fields) do
    Laev.Anime.learn(mal_id)
    Laev.Anime.set_status(mal_id, fields.status)
    Laev.Ratings.catch_up(mal_id, fields.num_watched_episodes, fields.status)
    :ok
  rescue
    _ -> :ok
  end

  # Resolve a MAL id for an anime ctx, cached for the session.
  #
  # AniList first, by title: the title laev searched with is the exact season
  # being watched, which is the level MAL keeps entries at. The cross-id list is
  # the fallback, and a good one — it answers from the TMDB id and season with
  # no guessing at all — but only when it's already on disk, since asking for an
  # id must never turn into a download.
  defp mal_id_for(%{mal_id: mal_id}) when is_integer(mal_id), do: mal_id

  defp mal_id_for(ctx) do
    title = ctx[:search_title] || ctx[:title]
    key = {:mal_id, title}

    case Process.get(key, :miss) do
      :miss ->
        id = anilist_mal_id(title) || mapped_mal_id(ctx)
        Process.put(key, id)
        id

      cached ->
        cached
    end
  end

  defp mapped_mal_id(ctx) do
    if Laev.AnimeMap.ready?(), do: Laev.AnimeMap.mal_id(ctx[:type], ctx[:tmdb_id], ctx[:season])
  end

  defp anilist_mal_id(nil), do: nil

  defp anilist_mal_id(title) do
    query =
      "query($s:String){Page(perPage:8){media(search:$s,type:ANIME)" <>
        "{idMal popularity synonyms title{romaji english native}}}}"

    case Req.post("https://graphql.anilist.co",
           json: %{query: query, variables: %{s: title}},
           retry: false,
           receive_timeout: 8_000
         ) do
      {:ok, %{status: 200, body: %{"data" => %{"Page" => %{"media" => list}}}}} when is_list(list) ->
        best_anilist_match(list, title)

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  # AniList's own ranking puts spinoffs first often enough to matter: searching
  # Frieren's English title answers with a 12-episode ONA short (10k
  # popularity) ahead of the series itself (480k), which would then be the show
  # episodes scrobble against. So prefer a candidate that actually calls itself
  # what was asked for, and only fall back to the most popular — popularity
  # alone would answer "Attack on Titan Season 2" with season 1.
  defp best_anilist_match(list, title) do
    wanted = normalize_title(title)
    usable = Enum.filter(list, &is_integer(&1["idMal"]))

    exact =
      Enum.filter(usable, fn m ->
        names = [m["title"]["romaji"], m["title"]["english"], m["title"]["native"] | m["synonyms"] || []]
        Enum.any?(names, &(normalize_title(&1) == wanted))
      end)

    case (exact == [] && usable) || exact do
      [] -> nil
      pool -> pool |> Enum.max_by(&(&1["popularity"] || 0)) |> Map.get("idMal")
    end
  end

  # Loose enough that curly apostrophes, colons and spacing don't decide a
  # match ("Frieren: Beyond Journey's End" vs "Frieren: Beyond Journey’s End").
  defp normalize_title(nil), do: nil

  defp normalize_title(title) do
    title
    |> String.downcase()
    |> String.replace(~r/[\x{2019}\x{02BC}'`]/u, "")
    |> String.replace(~r/[^\p{L}\p{N}]+/u, " ")
    |> String.trim()
  end

  defp config do
    IO.puts(Jason.encode!(%{config_file: Config.path(), keys: Config.status()}))
  end

  # ── setup (interactive first-run wizard) ──────────────────────────

  defp setup do
    unless tty?(), do: die("setup is interactive — run it at a terminal")

    IO.puts(:stderr, IO.ANSI.format(["\n  🍿 ", :bright, "laev setup", :reset, "\n"]))

    options = [
      {:fresh, "🔑 New setup — enter my API keys"},
      {:restore, "⇄  I already have a laev key from another device"}
    ]

    case pick(options, &elem(&1, 1), "enter selects · esc backs out") do
      {:restore, _} -> restore_from_laev_key()
      {:fresh, _} -> fresh_setup()
      _ -> cancel_setup()
    end
  end

  # Leaving the wizard. Backing out to the menu is only useful if laev can
  # actually run — with no keys the menu sends you straight back here, so a
  # first-run cancel has to end the session instead of looping.
  defp cancel_setup do
    IO.puts(:stderr, IO.ANSI.format([:faint, "\n  setup cancelled.\n", :reset]))

    if Providers.any_configured?() and Tmdb.configured?(),
      do: back(),
      else: System.halt(0)
  end

  # Esc can't interrupt IO.gets — the terminal is in line mode, so it just
  # lands in the buffer as \e and the line comes back with escape sequences in
  # it. Reading that as "cancel" is what the keypress meant, and stops the
  # wizard from trying to validate the gibberish and asking again.
  defp cancelled?(line) when is_binary(line), do: String.contains?(line, "\e")
  defp cancelled?(_), do: false

  # The one-paste path: a laev key carries the endpoint's contents, so the
  # machine ends up configured exactly like the one the key came from — keys
  # included, when that machine had key-carrying on. If it didn't, there is
  # nothing to restore beyond the library, so fall through to entering keys.
  defp restore_from_laev_key do
    IO.puts(
      :stderr,
      "\n  On your other device: Settings → 🔄 Cross-device sync → show my laev key.\n"
    )

    entered = IO.gets("  laev key: ") |> to_string()
    if cancelled?(entered), do: cancel_setup()
    key = String.trim(entered)

    if key == "" do
      IO.puts(:stderr, IO.ANSI.format([:faint, "  nothing pasted — setting up from scratch instead.\n", :reset]))
      fresh_setup()
    else
      typed = IO.gets("  endpoint [#{hosted_sync_url()}]: ") |> to_string()
      if cancelled?(typed), do: cancel_setup()

      url =
        case String.trim(typed) do
          "" -> hosted_sync_url()
          entered -> entered
        end

      write_config_keys([
        {"LAEV_SYNC_URL", url},
        {"LAEV_SYNC_TOKEN", key},
        {"LAEV_SYNC_KEYS", "on"},
        {"LAEV_SYNC_AUTO", "on"}
      ])

      Config.load()
      IO.puts(:stderr, "\n  pulling…")

      case Laev.Sync.sync() do
        {:ok, summary} ->
          Enum.each(sync_summary_lines(summary), &IO.puts(:stderr, "  " <> &1))
          finish_restore()

        {:error, reason} ->
          IO.puts(:stderr, IO.ANSI.format([:red, "  ✗ #{inspect(reason)}\n", :reset]))
          IO.puts(:stderr, "  Setting up by hand instead — the key stays saved, so sync\n  will pick it up once the server is reachable.\n")
          fresh_setup()

        :disabled ->
          fresh_setup()
      end
    end
  end

  defp finish_restore do
    if Providers.any_configured?() and Tmdb.configured?() do
      IO.puts(
        :stderr,
        IO.ANSI.format([
          :green,
          "\n  ✓ restored — your keys and your library came across. Nothing else to enter.\n",
          :reset
        ])
      )

      IO.puts(:stderr, "  all set — run: laev\n")
    else
      IO.puts(
        :stderr,
        IO.ANSI.format([
          :yellow,
          "\n  Your library came across, but no API keys were stored with that key.\n",
          :reset,
          "  (Turn on “carry my API keys” on the other device to include them.)\n"
        ])
      )

      fresh_setup()
    end
  end

  defp fresh_setup do
    rd =
      prompt_key(
        "Real-Debrid API token",
        "https://real-debrid.com/apitoken",
        Laev.Scope.get(:rd_token),
        &Laev.Doctor.check_rd/1
      )

    tmdb =
      prompt_key(
        "TMDB API key",
        "https://www.themoviedb.org/settings/api",
        Laev.Scope.get(:tmdb_key),
        &Laev.Doctor.check_tmdb/1
      )

    torbox =
      prompt_optional_key(
        "TorBox API key (optional — second debrid provider)",
        "https://torbox.app/settings",
        Laev.Scope.get(:torbox_api_key),
        &Laev.Doctor.check_torbox/1
      )

    keys = [{"RD_TOKEN", rd}, {"TMDB_API_KEY", tmdb}] ++ if(torbox, do: [{"TORBOX_API_KEY", torbox}], else: [])
    write_config_keys(keys)
    Config.load()

    IO.puts(:stderr, "")

    for {bin, why} <- [{"mpv", "required — plays the streams"}, {"fzf", "nicer pickers"}, {"chafa", "poster previews"}] do
      mark = if System.find_executable(bin), do: IO.ANSI.format([:green, "  ✓ "]), else: IO.ANSI.format([:red, "  ✗ "])
      IO.puts(:stderr, [mark, bin, IO.ANSI.format([:faint, " — #{why}", :reset])])
    end

    IO.puts(
      :stderr,
      "\n  saved to #{Config.path()}\n  optional extras (subtitles, Jackett, Jimaku) live in the same file.\n  all set — run: laev\n"
    )
  end

  # Ask for one key, validate it live against the real service, loop on
  # rejection. An existing key is shown masked (stars + its last characters)
  # with an explicit enter-to-keep, so a rerun never forces re-entry.
  defp prompt_key(name, url, existing, validate) do
    IO.puts(:stderr, IO.ANSI.format(["  ", :bright, name, :reset, :faint, "  #{url}", :reset]))

    if existing do
      IO.puts(
        :stderr,
        IO.ANSI.format([
          "  current: ",
          :yellow,
          mask(existing),
          :reset,
          :faint,
          "  — press enter to keep it, or paste a new key",
          :reset
        ])
      )
    end

    case IO.gets("  > ") do
      :eof ->
        cancel_setup()

      line when is_binary(line) and byte_size(line) > 0 ->
        if cancelled?(line), do: cancel_setup()

        case {String.trim(line), existing} do
          {"", nil} ->
            IO.puts(:stderr, IO.ANSI.format([:yellow, "  a key is required\n", :reset]))
            prompt_key(name, url, existing, validate)

          {"", key} ->
            IO.puts(:stderr, IO.ANSI.format([:faint, "  ✓ keeping #{mask(key)}\n", :reset]))
            key

          {key, _} ->
            IO.write(:stderr, "  checking… ")

            case validate.(key) do
              {:ok, detail} ->
                IO.puts(:stderr, IO.ANSI.format([:green, "✓ ", :reset, detail, "\n"]))
                key

              {:error, reason} ->
                IO.puts(:stderr, IO.ANSI.format([:red, "✗ #{reason}", :reset, " — try again\n"]))
                prompt_key(name, url, existing, validate)
            end
        end
    end
  end

  # Like prompt_key/4 but skippable: enter with nothing configured moves on
  # (returns nil), and a rejected key can still be skipped with enter.
  defp prompt_optional_key(name, url, existing, validate) do
    IO.puts(:stderr, IO.ANSI.format(["  ", :bright, name, :reset, :faint, "  #{url}", :reset]))

    if existing do
      IO.puts(
        :stderr,
        IO.ANSI.format([
          "  current: ",
          :yellow,
          mask(existing),
          :reset,
          :faint,
          "  — press enter to keep it, or paste a new key",
          :reset
        ])
      )
    else
      IO.puts(:stderr, IO.ANSI.format([:faint, "  press enter to skip", :reset]))
    end

    case IO.gets("  > ") do
      :eof ->
        existing

      line when is_binary(line) and byte_size(line) > 0 ->
        if cancelled?(line), do: cancel_setup()

        case {String.trim(line), existing} do
          {"", nil} ->
            IO.puts(:stderr, IO.ANSI.format([:faint, "  skipped\n", :reset]))
            nil

          {"", key} ->
            IO.puts(:stderr, IO.ANSI.format([:faint, "  ✓ keeping #{mask(key)}\n", :reset]))
            key

          {key, _} ->
            IO.write(:stderr, "  checking… ")

            case validate.(key) do
              {:ok, detail} ->
                IO.puts(:stderr, IO.ANSI.format([:green, "✓ ", :reset, detail, "\n"]))
                key

              {:error, reason} ->
                IO.puts(
                  :stderr,
                  IO.ANSI.format([:red, "✗ #{reason}", :reset, " — try again (enter skips)\n"])
                )

                prompt_optional_key(name, url, existing, validate)
            end
        end
    end
  end

  # Stars with the last few characters visible — enough to recognize which
  # key it is without exposing it.
  defp mask(key) when byte_size(key) > 8,
    do: String.duplicate("*", 12) <> binary_part(key, byte_size(key) - 4, 4)

  defp mask(_key), do: "************"

  # Update KEY=VALUE lines in the config file in place (comments and other
  # keys untouched); append keys that aren't there yet. Mode 600 — it holds
  # secrets.
  defp write_config_keys(pairs), do: Config.write(pairs)

  # ── doctor (health checks) ────────────────────────────────────────

  # `laev clean` — the sweep the launch runs quietly, run out loud and now.
  # Deliberately narrow about what it will delete: see `Laev.RD.Sweep`.
  defp clean do
    IO.puts(:stderr, "\nlaev clean — clearing the strays probing left in your debrid account…\n")

    case Laev.RD.Sweep.run() do
      :disabled ->
        IO.puts(:stderr, IO.ANSI.format([:faint, "  no debrid account configured — nothing to clean.\n", :reset]))

      {:error, reason} ->
        IO.puts(:stderr, IO.ANSI.format([:red, "  couldn't read the account: #{inspect(reason)}\n", :reset]))
        System.halt(1)

      %{deleted: [], kept: kept} ->
        IO.puts(:stderr, IO.ANSI.format([:green, "  ✓ nothing to clean", :reset, :faint, " — #{kept} torrent(s) left alone.\n", :reset]))

      %{deleted: deleted, kept: kept} ->
        for {_id, name, why} <- deleted do
          IO.puts(
            :stderr,
            IO.ANSI.format([
              :faint,
              "  removed ",
              :reset,
              String.slice(to_string(name), 0, 54),
              :faint,
              "  (#{clean_reason(why)})",
              :reset
            ])
          )
        end

        IO.puts(
          :stderr,
          IO.ANSI.format([
            :green,
            "\n  ✓ #{length(deleted)} stray(s) removed",
            :reset,
            :faint,
            " — #{kept} torrent(s) left alone.\n",
            :reset
          ])
        )
    end
  end

  defp clean_reason(:error), do: "the provider errored on it"
  defp clean_reason(:never_converted), do: "never converted"
  defp clean_reason(:abandoned_download), do: "downloading a file laev abandoned"
  defp clean_reason(other), do: to_string(other)

  defp doctor do
    IO.puts(:stderr, "\nlaev doctor — checking everything laev depends on…\n")
    {results, healthy?} = Laev.Doctor.run()

    for section <- [:binaries, :services] do
      IO.puts(:stderr, IO.ANSI.format([:bright, "  #{section}", :reset]))

      for {^section, name, status, detail} <- results do
        {mark, color} =
          case status do
            :ok -> {"✓", :green}
            :skip -> {"–", :faint}
            :error -> {"✗", :red}
          end

        IO.puts(
          :stderr,
          IO.ANSI.format([
            color,
            "    #{mark} ",
            :reset,
            String.pad_trailing(name, 15),
            :faint,
            detail,
            :reset
          ])
        )
      end

      IO.puts(:stderr, "")
    end

    {rows, cols} = tty_size()

    IO.puts(
      :stderr,
      IO.ANSI.format([
        :bright,
        "  terminal",
        :reset,
        "\n    #{cols}×#{rows} · posters: #{Config.posters()} · skip: #{Config.skip()} · lang: #{Config.lang()}" <>
          "\n    errors are logged to #{Laev.Log.path()} — nothing is printed over the screen\n"
      ])
    )

    if healthy? do
      IO.puts(:stderr, IO.ANSI.format([:green, "  all good — happy watching\n", :reset]))
    else
      IO.puts(:stderr, IO.ANSI.format([:red, "  something's broken — fix the ✗ lines above\n", :reset]))
      System.halt(1)
    end
  end

  # ── update (self-replace the standalone binary) ───────────────────

  defp update do
    bin = System.get_env("__BURRITO_BIN_PATH")

    unless bin do
      die("self-update only works for the standalone binary — " <>
        "from a source checkout: git pull && mix escript.build")
    end

    current = Application.spec(:laev, :vsn) |> to_string()
    IO.puts(:stderr, "current: v#{current} — checking the latest release…")

    latest =
      Laev.UpdateCheck.fetch_latest() ||
        die("couldn't reach GitHub releases — try again later")

    case update_action(current, latest, tty?()) do
      :launch ->
        IO.puts(:stderr, "already on v#{current} — starting…")
        main_menu()
        System.halt(0)

      :report ->
        IO.puts(Jason.encode!(%{updated: false, version: current}))
        System.halt(0)

      :install ->
        :ok
    end

    asset =
      Laev.UpdateCheck.asset_name() ||
        die("no prebuilt binary for this platform — update from source")

    IO.puts(:stderr, "downloading v#{latest} (#{asset})…")

    body =
      case Req.get(Laev.UpdateCheck.download_url(asset),
             receive_timeout: 120_000,
             decode_body: false
           ) do
        {:ok, %{status: 200, body: body}} when is_binary(body) and byte_size(body) > 1_000_000 ->
          body

        {:ok, %{status: status}} ->
          die("download failed (HTTP #{status})")

        {:error, reason} ->
          die("download failed: #{inspect(reason)}")
      end

    # Stage next to the target, then rename — atomic on the same filesystem,
    # so a failed download can never leave a half-written laev behind.
    staged = bin <> ".new"

    with :ok <- File.write(staged, body),
         :ok <- File.chmod(staged, 0o755),
         :ok <- File.rename(staged, bin) do
      IO.puts(:stderr, "✔ updated v#{current} → v#{latest} (#{bin})")

      if tty?(),
        do: hand_over(bin, latest),
        else: IO.puts(Jason.encode!(%{updated: true, from: current, to: latest}))
    else
      {:error, reason} ->
        File.rm(staged)
        # Usually a root-owned install directory: laev replaces its own
        # binary, so it has to live somewhere the user can write.
        die(
          "couldn't replace #{bin} (#{inspect(reason)}) — that location isn't writable. " <>
            "Reinstall to ~/.local/bin (see the README) so updates don't need sudo."
        )
    end
  end

  @doc """
  What `laev update` should do, having found out what the latest release is.

  `:install` when there is a newer one. Otherwise `:launch` in a terminal —
  somebody who types `laev update` wants to be watching something, and
  "already up to date — nothing to do" then left them at a shell prompt to type
  `laev` themselves. Piped or scripted it stays `:report`: a line of JSON and
  nothing opened, which is what a script asked for.
  """
  def update_action(current, latest, tty?) do
    cond do
      Version.compare(current, latest) == :lt -> :install
      tty? -> :launch
      true -> :report
    end
  end

  # Hand the terminal to the version just installed.
  #
  # Nobody updates in order to arrive back at a shell prompt, and running the new
  # binary is also what clears the old one out — so the two commands were always
  # one. Only after a real update, and only on a terminal: a script calling
  # `laev update` wants the JSON, not an interactive app.
  #
  # The child keeps the terminal on stdin and stderr, which is everything the UI
  # and fzf use. Its stdout is a pipe — the one thing it can't have — so it is
  # told explicitly that it is interactive, or it would correctly conclude from
  # that pipe that it was being scripted and print JSON at a waiting user.
  # Redirecting /dev/tty instead does not work: a child of the BEAM has no
  # controlling terminal at all.
  defp hand_over(bin, version) do
    IO.puts(:stderr, IO.ANSI.format([:faint, "  starting v#{version}…", :reset]))

    {_out, status} = System.cmd(bin, [], env: [{"LAEV_INTERACTIVE", "1"}])
    System.halt(status)
  rescue
    # The update landed; only the hand-off didn't.
    _ -> IO.puts(:stderr, IO.ANSI.format([:bright, "  run `laev` to start v#{version}", :reset]))
  end

  # ── plumbing ──────────────────────────────────────────────────────

  defp check_invalid([]), do: :ok
  defp check_invalid(invalid), do: die("bad options: #{inspect(invalid)}")

  defp die(error) when is_map(error) do
    IO.puts(:stderr, Jason.encode!(error))
    System.halt(1)
  end

  defp die(message), do: die(%{error: message})

  defp usage(exit_code) do
    IO.puts(:stderr, """
    laev — search sources, resolve via your debrid account, play in mpv

    usage:
      laev                   open the interactive menu (Continue / Featured / Search)
      laev watch "<title>"   [--auto] [--binge] [--raw] [--backend apibay|nyaa|anime] [--limit N]
      laev download "<title>" same flow as watch, but saves the file (LAEV_DOWNLOAD_DIR)
      laev featured          browse what's trending on TMDB and pick something
      laev calendar          when your saved titles' episodes and movies drop
      laev resume            instantly resume the last thing you watched
      laev continue          pick from your watch history
      laev search "<query>"  [--backend apibay|nyaa|anime] [--limit N] [--json|--pretty]
      laev resolve <magnet>  [--season N] [--episode N]
      laev play <magnet|url> [--season N] [--episode N]
      laev setup             interactive first-run wizard: keys in, validated live
      laev doctor            check binaries, keys, and every service laev talks to
      laev clean             delete the strays probing left in your debrid account
      laev config
      laev stats             how much you've watched, and what you watched most
      laev update            self-update the standalone binary to the latest release
      laev mal [login|logout] link MyAnimeList to scrobble anime progress
      laev tmdb [login|logout|import] link your TMDB account; import marks everything
                             you have rated there as watched here

    watch is interactive: pick the title (TMDB), for shows the season and
    episode, then a source — it resolves on your debrid account and plays
    in mpv. --raw skips TMDB and searches torrents by text directly.
    search prints a readable list at a terminal and JSON when piped.
    Config: #{Config.path()}
    """)

    System.halt(exit_code)
  end
end
