defmodule Laev.WSL do
  @moduledoc """
  Paths a Windows player can read, when laev is running inside WSL.

  WSL2 is a real Linux, so laev runs there as the Linux build and everything
  works — as long as the *player* is also Linux. Playing through WSLg costs the
  laptop's decoder, though: 1080p is comfortable and 4K is not, so the player
  worth reaching for on a Windows machine is often the Windows mpv.

  Which cannot read a single path laev hands it. A play carries eight or so:

      --script=/home/you/.laev/mpv/position.lua
      --script-opts-append=laev-file=/home/you/.laev/positions/movie-863
      --sub-file=/home/you/.laev/subs/…

  To mpv.exe those are nonsense, and the failure is quiet in the worst way: the
  film plays perfectly and laev learns nothing from it — no resume, no
  intro-skipping, no remembered audio track, no watch time. Nothing errors,
  because nothing asked the player whether it had loaded the script.

  So the paths are translated on the way out, by `wslpath`, which WSL provides
  for exactly this. `\#{"/home/you/.laev"}` becomes
  `\\\\wsl.localhost\\Ubuntu\\home\\you\\.laev`, which Windows can open, and the
  files the script writes there are the same files laev reads back.

  Only when both halves are true: laev is inside WSL *and* the player is a
  Windows binary. A Linux mpv under WSL wants the paths it was given.
  """

  @doc """
  Is this laev running inside WSL?

  `WSL_DISTRO_NAME` is set in every WSL shell; the kernel's own release string
  is the fallback for a process that inherited no environment.
  """
  @spec inside?() :: boolean()
  def inside? do
    System.get_env("WSL_DISTRO_NAME") not in [nil, ""] or kernel_says_wsl?()
  end

  defp kernel_says_wsl? do
    case File.read("/proc/sys/kernel/osrelease") do
      {:ok, release} -> String.contains?(String.downcase(release), ["microsoft", "wsl"])
      _ -> false
    end
  end

  @doc """
  Is this player a Windows one?

  By its name, or by living under `/mnt/` — which is where WSL mounts the
  Windows drives, and so where a `.exe` reached through a wrapper lives.
  """
  @spec windows_binary?(String.t() | nil) :: boolean()
  def windows_binary?(bin) when is_binary(bin) do
    String.ends_with?(String.downcase(bin), ".exe") or String.starts_with?(bin, "/mnt/")
  end

  def windows_binary?(_bin), do: false

  @doc """
  Rewrite the arguments going to `bin` so their paths are ones it can read.

  Unchanged unless laev is inside WSL and `bin` is a Windows binary. The whole
  list is returned either way, in order, because it is about to be handed to a
  player.
  """
  @spec host_args([String.t()], String.t() | nil) :: [String.t()]
  def host_args(args, bin) do
    if inside?(), do: host_args(args, bin, &host_path/1), else: args
  end

  @doc """
  The rewriting itself, given the translator to do it with — which is how it
  can be tested anywhere, `wslpath` being a thing that exists only inside WSL.

  Whether laev is in WSL at all is `host_args/2`'s question; this one still
  asks whether the *player* is a Windows binary, because a Linux mpv under WSL
  wants the paths it was given.
  """
  def host_args(args, bin, translate) when is_list(args) and is_function(translate, 1) do
    if windows_binary?(bin),
      do: Enum.map(args, &host_arg(&1, translate)),
      else: args
  end

  # The value of a flag, however deeply it is nested in `=` signs:
  # `--sub-file=<path>` and `--script-opts-append=laev-file=<path>` alike.
  #
  # A leading `/` is what marks a path, and it is the whole test — which is why
  # `laev-key=movie-863`, `--start=1847` and `--hwdec=auto-safe` come through
  # untouched, and why an option added later that carries a path needs nothing
  # doing to it here.
  defp host_arg("-" <> _ = arg, translate) do
    case String.split(arg, "=", parts: 2) do
      [flag, value] -> flag <> "=" <> host_value(value, translate)
      [flag] -> flag
    end
  end

  defp host_arg(other, _translate), do: other

  defp host_value("/" <> _ = path, translate), do: translate.(path)

  defp host_value(value, translate) do
    case String.split(value, "=", parts: 2) do
      [name, rest] -> name <> "=" <> host_value(rest, translate)
      [only] -> only
    end
  end

  @doc """
  One path, as Windows writes it. The path itself when `wslpath` cannot say —
  a translation that failed must not turn into an empty argument.
  """
  @spec host_path(String.t()) :: String.t()
  def host_path(path) do
    case System.cmd("wslpath", ["-w", path], stderr_to_stdout: true) do
      {out, 0} -> String.trim(out)
      _ -> path
    end
  rescue
    _ -> path
  catch
    _kind, _value -> path
  end
end
