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
