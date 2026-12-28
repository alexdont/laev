defmodule Laev.WSLPathsTest do
  use ExUnit.Case, async: true

  alias Laev.WSL

  # Under WSL the Windows mpv plays smoothly where WSLg struggles — and cannot
  # read a single path laev hands it. The failure is quiet in the worst way:
  # the film plays perfectly and laev learns nothing from it, because nothing
  # asks the player whether it loaded the script.
  #
  # The translation itself is `wslpath`, which only exists inside WSL, so these
  # tests inject one. What they are about is which arguments get translated —
  # that is where a mistake would be silent.

  # What `wslpath -w` does, near enough for a test.
  defp windows(path), do: "\\\\wsl.localhost\\Ubuntu" <> String.replace(path, "/", "\\")

  defp rewrite(args), do: WSL.host_args(args, "/mnt/c/Program Files/mpv/mpv.exe", &windows/1)

  describe "the arguments a play carries" do
    test "a script path is translated" do
      assert rewrite(["--script=/home/you/.laev/mpv/position.lua"]) ==
               ["--script=\\\\wsl.localhost\\Ubuntu\\home\\you\\.laev\\mpv\\position.lua"]
    end

    test "so is a path nested inside a script option" do
      assert rewrite(["--script-opts-append=laev-file=/home/you/.laev/positions/movie-863"]) ==
               ["--script-opts-append=laev-file=\\\\wsl.localhost\\Ubuntu\\home\\you\\.laev\\positions\\movie-863"]
    end

    test "and a subtitle file" do
      assert rewrite(["--sub-file=/home/you/.laev/subs/x.srt"]) ==
               ["--sub-file=\\\\wsl.localhost\\Ubuntu\\home\\you\\.laev\\subs\\x.srt"]
    end

    test "while everything that is not a path is left exactly alone" do
      # The leading slash is the whole test, which is why these need no
      # knowledge of what each option means — and why an option added later
      # that carries a path needs nothing doing here.
      untouched = [
        "--script-opts-append=laev-key=movie-863",
        "--script-opts-append=laev-skip-mode=ask",
        "--start=1847",
        "--hwdec=auto-safe",
        "--demuxer-max-bytes=64MiB",
        "--no-config",
        "--audio-lang=jpn,eng"
      ]

      assert rewrite(untouched) == untouched
    end

    test "a value that merely contains a slash is not a path" do
      assert rewrite(["--script-opts-append=laev-skip=90/120"]) ==
               ["--script-opts-append=laev-skip=90/120"]
    end

    test "the order is kept, because it is about to be handed to a player" do
      args = [
        "--hwdec=auto-safe",
        "--script=/a/b.lua",
        "--start=10",
        "--sub-file=/c/d.srt"
      ]

      assert [first, second, third, fourth] = rewrite(args)
      assert first == "--hwdec=auto-safe"
      assert second =~ "b.lua"
      assert third == "--start=10"
      assert fourth =~ "d.srt"
    end
  end

  describe "when not to translate at all" do
    test "laev outside WSL leaves every argument alone" do
      # Which is this machine, so the real decision runs here rather than a
      # stand-in for it: `host_args/2` is what a play actually calls.
      args = ["--script=/home/you/.laev/mpv/position.lua"]

      refute WSL.inside?(), "this suite does not run in WSL, which is the point"
      assert WSL.host_args(args, "/mnt/c/Program Files/mpv/mpv.exe") == args
    end

    test "a Linux player under WSL wants the paths it was given" do
      args = ["--script=/home/you/.laev/mpv/position.lua"]

      assert WSL.host_args(args, "/usr/bin/mpv", &windows/1) == args
    end

    test "and a player that is not there at all is not a reason to guess" do
      args = ["--script=/home/you/.laev/mpv/position.lua"]

      assert WSL.host_args(args, nil, &windows/1) == args
    end
  end

  describe "telling a Windows player from a Linux one" do
    test "by its name, or by living on a Windows drive" do
      assert WSL.windows_binary?("/mnt/c/Program Files/mpv/mpv.exe")
      assert WSL.windows_binary?("mpv.EXE"), "however it is spelled"
      assert WSL.windows_binary?("/mnt/c/mpv/mpv"), "reached through a wrapper on the C: drive"
    end

    test "and a Linux one is neither" do
      refute WSL.windows_binary?("/usr/bin/mpv")
      refute WSL.windows_binary?("/home/you/.local/bin/mpv")
      refute WSL.windows_binary?(nil)
    end
  end

  describe "a translation that cannot be made" do
    test "gives the path back rather than an empty argument" do
      # `wslpath` does not exist outside WSL, which is where this test runs: so
      # this is the real failure path, not a simulated one. An empty value here
      # would be `--script=` — an option mpv would reject, from a feature that
      # was only ever a convenience.
      assert WSL.host_path("/home/you/.laev/mpv/position.lua") ==
               "/home/you/.laev/mpv/position.lua"
    end
  end
end
