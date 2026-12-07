defmodule Laev.Episodes do
  @moduledoc """
  Which episode a release is numbered with, and whether what came back is it.

  Releases do not agree with TMDB about numbering, and anime is where it shows.
  MyAnimeList lists every cour as its own entry; TMDB sometimes merges them into
  one season — *You and I Are Polar Opposites* is two cours of twelve and
  thirteen, and one 25-episode season. Releases are then named either way, and a
  pack named "(13-25)" numbers its files 13..25 across the whole season rather
  than 1..13 within its own cour.

  So a release is asked for the number *it* uses: the TMDB number when it is
  named with a range that starts above one, and otherwise the number the caller
  asked for. And what the provider hands back is checked against what was
  wanted, because a file that plays is not the same thing as the right file.

  A context here is a map with `:episode`, and optionally `:tmdb_episode` (the
  same episode as TMDB numbers it), `:season`, and `:anime`.
  """

  @doc """
  The episode number to ask a release for.

  A pack named with a range that does not start at one numbers its files across
  the whole TMDB season, so it is asked for the TMDB number — episode 3 of the
  second cour is file 15. Everything else is asked for what the caller wanted.
  """
  def numbered_as(release_name, ctx) when is_binary(release_name) do
    tmdb = ctx[:tmdb_episode]

    with true <- is_integer(tmdb),
         [_, from, to] <- Regex.run(~r/(\d{1,4})\s*[-~–]\s*(\d{1,4})/, release_name),
         {from, to} = {String.to_integer(from), String.to_integer(to)},
         true <- from > 1 and from <= to and tmdb in from..to do
      tmdb
    else
      _ -> ctx[:episode]
    end
  end

  def numbered_as(_release_name, ctx), do: ctx[:episode]

  @doc """
  Group sources by the number they should be asked for, so each is probed with
  its own numbering: `[{episode, sources}]`.

  Takes whatever shape the prober already uses — a source map, or a
  `{source, index}` pair.
  """
  def group_by_numbering(sources, ctx) do
    sources
    |> Enum.group_by(fn item -> numbered_as(name_of(item), ctx) end)
    |> Enum.to_list()
  end

  defp name_of(%{name: name}), do: name
  defp name_of({%{name: name}, _index}), do: name
  defp name_of(_item), do: ""

  @doc """
  Confirm that a resolved stream really is the episode that was asked for.

  Passes `{:ok, stream}` through when it is, and turns it into an error when it
  isn't. Two ways it isn't: the file names a different episode outright, or it
  came out of a pack and names nothing like the episode wanted — which is what
  the largest-file fallback used to hand over.
  """
  def confirm({:ok, stream} = ok, source, ctx) do
    name = stream[:filename]

    cond do
      not is_binary(name) ->
        ok

      wrong_numbering?(name, ctx) ->
        {:error, :another_episode}

      pack?(source_name(source)) and not names_episode?(name, source_name(source), ctx) ->
        {:error, :no_file_for_episode}

      true ->
        ok
    end
  end

  def confirm(other, _source, _ctx), do: other

  defp source_name(%{name: name}) when is_binary(name), do: name
  defp source_name(name) when is_binary(name), do: name
  defp source_name(_source), do: ""

  @doc """
  Does this file name an episode other than the one wanted?

  A file saying "S02E01" is that episode whatever was asked for: a single-file
  release of another episode plays perfectly well and is not what anyone
  clicked.

  For anime the season is read together with the number the file used, because
  which of the two numberings it used is what says anything about its season.
  See `season_ok?/3`.
  """
  def wrong_numbering?(file, ctx) when is_binary(file) do
    wanted = Enum.filter([ctx[:episode], ctx[:tmdb_episode]], &is_integer/1)

    case Regex.run(~r/S(\d{1,2})\s*E(\d{1,4})/i, Path.basename(file)) do
      [_, season, episode] ->
        season = String.to_integer(season)
        episode = String.to_integer(episode)

        episode not in wanted or not season_ok?(season, episode, ctx)

      _ ->
        # Fansub style: "Show - 13v2 (1080p)".
        case ctx[:anime] && Regex.run(~r/ - (\d{1,4})(?:v\d)?(?=[\s.\[(]|$)/, Path.basename(file)) do
          [_, episode] -> String.to_integer(episode) not in wanted
          _ -> false
        end
    end
  end

  def wrong_numbering?(_file, _ctx), do: false

  @doc """
  May a file naming this season hold the episode wanted?

  The season alone means nothing until you know which numbering the file used,
  and for anime there are two of them — the entry's own (what MyAnimeList
  counts, and what the caller asked for) and TMDB's.

  * It used TMDB's number, so it carries TMDB's season: they go together, and a
    file putting that number in another season is another episode. This is the
    ordinary case where both split the show the same way — *Cyberpunk:
    Edgerunners 2* is TMDB season 2 and MAL 61990, both numbering 1..10 — and
    the rule that stood here before said season 1 for exactly that case, so
    every "S02E03" was refused and the season-1 file inside an [S01-02] pack
    was accepted instead. Ten episodes of the wrong season played.
  * It used the entry's own number, and TMDB numbers it differently — TMDB
    merged the cours into one season. Then a file saying season 1 is naming
    that merged season, whose episode 3 is the first cour's, not this one's;
    any other season is the release numbering its own cour.
  * Nothing to compare with (no TMDB number): the entry's own numbering, held
    to the entry's own season if the caller knows it, and otherwise taken as
    given. Before, this fell into "season != 1" and refused every "S01E03"
    there is — laev's own anime path sets no TMDB number, so the normal
    streaming-rip naming of a first season was being thrown away.
  """
  def season_ok?(season, episode, ctx) do
    cond do
      not ctx[:anime] -> season == ctx[:season]
      episode == ctx[:tmdb_episode] -> season_is?(season, ctx[:season])
      is_integer(ctx[:tmdb_episode]) -> season != 1
      true -> season_is?(season, ctx[:season])
    end
  end

  defp season_is?(_season, nil), do: true
  defp season_is?(season, wanted), do: season == wanted

  @doc """
  Is the release that played last worth asking again for this episode?

  Worth a provider round-trip when it could hold the episode: a pack may, and a
  single release holds the one it names — which is worth reusing when that is
  this one. Replaying an episode used to search and probe from scratch, because
  only packs were considered, and the release that had just played *that very
  episode* was passed over.

  Asked of the release *name*, so passing over a single release of some other
  episode costs nothing. What comes back is still checked against the episode
  wanted — `names_episode?/3` on the resolved file — so a name that merely
  looks like it mentions the number cannot turn into a wrong play.
  """
  def reusable?(name, ctx) when is_binary(name) do
    Laev.Sources.pack?(name) or
      Laev.FilePick.names_episode?(name, ctx[:season], ctx[:episode])
  end

  def reusable?(_name, _ctx), do: false

  @doc "Is this release a pack of several episodes rather than one?"
  def pack?(name) when is_binary(name),
    do: Regex.match?(~r/\bbatch|complete|\d+\s*[-~–]\s*\d+|\bS\d+\b(?!E)/i, name)

  def pack?(_name), do: false

  @doc """
  Does this file, out of this release, name the episode wanted — asked with the
  number that release uses.
  """
  def names_episode?(file, release_name, ctx) do
    episode = numbered_as(release_name, ctx)

    is_integer(episode) and Laev.FilePick.names_episode?(file, season_asked(episode, ctx), episode)
  end

  # The season that goes with the number a release is being asked for. Anime
  # used to be asked with no season at all, which is right only when the number
  # is the entry's own while TMDB counts differently: then the release numbers
  # its own cour and its season is its own business. When the two numberings
  # agree, TMDB's season belongs with the number — that is how a pack holding
  # two seasons gives up this season's episode 3 rather than the first one it
  # finds numbered 3.
  defp season_asked(episode, ctx) do
    tmdb = ctx[:tmdb_episode]

    if ctx[:anime] and is_integer(tmdb) and episode != tmdb, do: nil, else: ctx[:season]
  end
end
