defmodule Laev.NavContractTest do
  use ExUnit.Case, async: true

  alias Laev.Nav

  # `back/0` runs the screen it pops. So a page that registers *itself* as the
  # way back and then calls `back/0` on esc pops itself and draws itself again:
  # esc on trending movies redrew trending movies, however many times it was
  # pressed, and the only way out of the app was to play something. It was that
  # way in three places — the featured pages, a search-results page, and an
  # IMDb id that resolves to a curated list — while three other pages did it
  # correctly, which is what made it worth a test rather than three fixes.
  #
  # The rule: a page registers a way back only once it knows something was
  # picked — from inside the branch that has a title, never from its own body
  # where esc will find it too.

  @source Path.join(__DIR__, "../lib/laev/cli.ex") |> Path.expand()

  describe "a row that says home" do
    test "goes home, rather than one step towards it" do
      # `back/0` pops one screen and runs it, so a home row wired to it does
      # precisely what esc does — from a play reached through search → results,
      # "home" landed back on the results. The row is in a list of tuples
      # dispatched by a `case`, so this is read from the source: there is no
      # way to ask the picker what it would do without a terminal.
      clauses = Regex.scan(~r/\{:home, _\} ->\s*\n?\s*([a-z_]+\(\))/, File.read!(@source))

      assert clauses != [], "no home row found at all — did the key change?"

      for [_match, call] <- clauses do
        assert call == "main_menu()",
               "a home row calls #{call}, which is not the way home"
      end
    end

    test "and the menu it goes to forgets the way back" do
      # Which is what makes one call enough: arriving home with a stack still
      # under it would make the next esc walk back into the play it came from.
      source = File.read!(@source)
      [_all, body] = Regex.run(~r/defp main_menu do\n(.{0,400})/s, source)

      assert body =~ "Laev.Nav.reset()"
    end
  end

  describe "the stack itself" do
    test "popping runs the screen that was pushed, which is the whole hazard" do
      Nav.reset()
      Nav.push(fn -> :the_page end)

      assert Nav.depth() == 1
      assert Nav.pop().() == :the_page, "whatever was pushed is what esc runs"
      assert Nav.depth() == 0
    end

    test "nothing pushed means nothing to go back to" do
      Nav.reset()

      assert Nav.pop() == nil
      assert Nav.depth() == 0
    end
  end

  describe "no page registers its way back before it knows what was picked" do
    test "every screen registers from a branch, not from its own body" do
      source = File.read!(@source)

      offenders =
        for {name, body} <- functions(source),
            unconditional_registration?(body),
            do: name

      assert offenders == [],
             """
             These pages register a screen to come back to before they know
             anything was picked, so it is also there on the path esc takes:
             `back/0` pops it and runs it, and the page draws again. The app
             cannot be left:

             #{Enum.map_join(offenders, "\n", &("    " <> &1 <> "/?"))}

             Move the `screen(…)` into the branch that has a title.
             """
    end
  end

  # Each `defp name(...)` in the file, with everything up to the next one.
  defp functions(source) do
    source
    |> String.split(~r/\n  defp? /)
    |> Enum.flat_map(fn chunk ->
      case Regex.run(~r/^([a-z_][a-zA-Z0-9_?!]*)\(/, chunk) do
        [_match, name] -> [{name, chunk}]
        _ -> []
      end
    end)
  end

  # A page registering a way back from the top level of its own body — before
  # any branch, so on every path including the one esc takes. It does not have
  # to be *itself*: `watch_by_name/1` registered `watch_title/1`, which calls
  # it straight back, and the loop is the same.
  #
  # Registering from inside a branch is the correct shape and the common one:
  # `post_play_menu/2` does it where a row was chosen, so that esc *inside that
  # row's list* comes back to the menu.
  #
  # Depth tells the two apart: mix formats a function's own body at four
  # spaces, and anything inside a `case` clause at eight or more.
  defp unconditional_registration?(body) do
    Enum.any?(String.split(body, "\n"), fn line ->
      Regex.match?(~r/^    screen\(fn ->/, line)
    end)
  end
end
