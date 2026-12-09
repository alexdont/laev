defmodule Laev.PickerContractTest do
  use ExUnit.Case, async: true

  # `pick/7` returns the chosen item — until it is given `expect` keys, when it
  # returns `{key, item}` instead, with a nil key for plain enter. That change
  # of shape is invisible at the call site, and it took the app down for six
  # weeks: `pick_anime_entry/3` kept the `anime ->` clause it had from before
  # there were keys to expect, so selecting a season handed `{nil, entry}` to
  # code that asked it for `[:mal_id]`, and `Access.get/3` has no clause for a
  # tuple. Every anime with more than one entry, which is most of them.
  #
  # So: no clause in a picker's `case` may be a bare variable. An explicit
  # `{nil, item}` or a guard over the key is fine — anything that says out loud
  # that a tuple is what arrives. This reads the source because that is where
  # the mistake lives; the alternative is an interactive fzf session, which no
  # test can have.

  @source Path.join(__DIR__, "../lib/laev/cli.ex") |> Path.expand()

  # `case pick(…, ["ctrl-x", …]) do` — the picker calls that return a tuple.
  @with_keys ~r/case pick\([^\n]*\[\"(?:ctrl|alt)-[^\n]*\) do\n/

  test "every picker that expects keys says so in its clauses" do
    source = File.read!(@source)
    calls = Regex.scan(@with_keys, source, return: :index)

    assert length(calls) >= 5,
           "expected to find the picker calls that pass expect keys, found #{length(calls)}"

    for [{start, length}] <- calls do
      {line_number, clauses} = clauses(source, start + length)
      offenders = Enum.filter(clauses, &takes_the_tuple_for_an_item?/1)

      assert offenders == [],
             """
             cli.ex:#{line_number}: a picker given expect keys returns {key, item},
             so a bare variable clause takes the tuple and passes it on as an item:

             #{Enum.map_join(offenders, "\n", fn {head, _body} -> "    " <> String.trim(head) end)}

             Write the shape out — {nil, item} for plain enter.
             """
    end
  end

  test "the anime entry picker handles plain enter" do
    # The one that broke, by name, so a rewrite that drops the clause is caught
    # even if it stops looking like a bare variable.
    source = File.read!(@source)

    body =
      case Regex.run(~r/defp pick_anime_entry\(name, results, initial.*?\n  end\n/s, source) do
        [found] -> found
        _ -> flunk("pick_anime_entry/3 is gone — if it was renamed, point this test at it")
      end

    assert body =~ "{nil, anime}",
           "pick_anime_entry must say what plain enter gives it"
  end

  # The clauses of the `case` that starts at `from`, as `{head, body}`: heads
  # are the lines at the clauses' own indentation, down to the `end` that
  # closes the case, and a body is everything under one. Nested cases inside a
  # body sit deeper and are not this case's business, which is why the depth
  # has to match exactly rather than merely be enough.
  defp clauses(source, from) do
    line_number = source |> binary_part(0, from) |> String.split("\n") |> length()

    # Byte offsets, from `Regex.scan(return: :index)`, so the slice has to be
    # taken in bytes: this file is full of em-dashes and ✓, and
    # `String.split_at/2` counts graphemes — which landed in the wrong part of
    # the file and quietly made this test pass whatever cli.ex said.
    rest = binary_part(source, from, byte_size(source) - from)
    lines = String.split(rest, "\n")
    indent = lines |> Enum.find(&(String.trim(&1) != "")) |> leading_spaces()

    inside =
      Enum.take_while(lines, fn line ->
        String.trim(line) == "" or leading_spaces(line) >= indent
      end)

    clauses =
      inside
      |> Enum.chunk_by(&(String.trim(&1) != "" and leading_spaces(&1) == indent))
      |> Enum.chunk_every(2)
      |> Enum.flat_map(fn
        [heads, body] -> for head <- heads, do: {head, Enum.join(body, "\n")}
        [heads] -> for head <- heads, do: {head, ""}
      end)

    {line_number, clauses}
  end

  defp leading_spaces(line) do
    String.length(line) - String.length(String.trim_leading(line))
  end

  # `      anime ->` and nothing else on the line, *and* a body that goes on to
  # use what it bound: that is the mistake — the tuple handed on as if it were
  # the item.
  #
  # Two things that look the same and are not. `nil`, `true` and `false` are
  # literals, and `nil ->` is how every one of these pickers takes esc. And a
  # clause that ignores what it matched (`_ -> :ok`, which is how the stats
  # list says enter does nothing on a row) cannot mistake a tuple for anything,
  # because it never looks at it.
  @literals ~w(nil true false)

  defp takes_the_tuple_for_an_item?({head, body}) do
    case Regex.run(~r/^\s+([a-z_][a-zA-Z0-9_]*)\s*->\s*$/, head) do
      [_head, name] -> name not in @literals and Regex.match?(~r/\b#{name}\b/, body)
      nil -> false
    end
  end
end
