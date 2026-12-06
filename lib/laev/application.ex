defmodule Laev.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    # First, before anything has the chance to log: nothing may write to the
    # terminal laev is about to draw on. Only when that terminal is ours —
    # see `quiet_logger?/0`.
    if quiet_logger?(), do: Laev.Log.install()

    migrate_from_old_names()
    migrate_hosted_sync_url()
    Laev.Config.load()
    Laev.Blocklist.init()
    Laev.Dictionary.init()
    Laev.SubtitleCache.init()
    Laev.Resume.init()
    Laev.Watchlist.init()
    # In the background: the answer is wanted by the time the menu draws, and
    # nothing should wait on it to get there.
    Laev.Account.warm()
    # And the strays a killed run left in the debrid account — at most once
    # every six hours, in the background, silently. See `Laev.RD.Sweep`.
    # Both kinds of conversion live under the same id in the same directory,
    # so `direct` is pointed at laev's layout before anything asks it where a
    # file is — a host serving the files calls `Direct.playlist/3` itself.
    Laev.Remux.share_directory()
    Laev.RD.Sweep.warm()

    children = [
      {Registry, keys: :unique, name: Laev.Remux.Registry},
      {DynamicSupervisor, strategy: :one_for_one, name: Laev.Remux.Supervisor},
      Laev.Remux.Reaper,
      Laev.RD.Ledger
    ]

    result = Supervisor.start_link(children, strategy: :one_for_one, name: Laev.Supervisor)

    # As a Burrito-wrapped release (the standalone binary), booting the app IS
    # the CLI invocation — run it and halt before `elixir start_cli` gets a
    # chance to misread our arguments as a script path. As an escript,
    # escript's main/1 drives instead.
    if standalone?() do
      Laev.CLI.main(apply(Burrito.Util.Args, :argv, []))
      System.halt(0)
    end

    result
  end

  # Whether this is the standalone binary rather than a library inside
  # somebody else's app. Asked carefully: burrito is optional for anyone
  # depending on laev, so on a web server the module is simply not there —
  # and called through `apply/3` for the same reason, or compiling laev as a
  # dependency warns twice about a module that is meant to be absent.
  defp standalone? do
    Code.ensure_loaded?(Burrito.Util) and
      function_exported?(Burrito.Util, :running_standalone?, 0) and
      apply(Burrito.Util, :running_standalone?, [])
  end

  @doc """
  Should laev take the logger over?

  `Laev.Log.install/0` removes every log handler there is and every primary
  filter, which is right for a terminal that laev is about to draw a picker on
  and wrong for anybody else's application. As a dependency it was doing it
  anyway: a Phoenix host lost its `:default` handler at boot, got back the one
  OTP installs with `filter_default: :stop`, and from then on logged only
  supervisor reports — no request log, no `Logger.info` of its own. It took
  weeks to notice, because the symptom is silence. The primary filters went
  with it, so Elixir's translation of OTP crash reports went too.

  So laev only does it when laev *is* the program. Two ways it can be: the
  standalone binary, and the escript — which the VM records as
  `-escript main laev_escript`, measured rather than assumed. A host running
  its own escript is still somebody else's terminal, so the name has to be
  ours.

  `config :laev, quiet_logger: true | false` settles it either way: a host that
  wants laev's quiet file handler can ask for it, and one that laev has somehow
  decided wrongly about can refuse.
  """
  def quiet_logger?,
    do: quiet_logger?(Application.get_env(:laev, :quiet_logger), :init.get_argument(:escript))

  @doc """
  The rule itself, given the setting and whatever the VM was told about an
  escript — taken apart from the asking so it can be checked against the
  argument a real escript actually carries, which is
  `{:ok, [[~c"main", ~c"laev_escript"]]}`.
  """
  def quiet_logger?(setting, escript_arg) do
    case setting do
      nil -> standalone?() or own_escript?(escript_arg)
      setting -> !!setting
    end
  end

  defp own_escript?({:ok, args}) when is_list(args),
    do: Enum.any?(args, &(escript_name() in &1))

  defp own_escript?(_other), do: false

  # What mix calls the escript's generated main module: the app name and
  # `_escript`. Derived rather than written out, so it follows a rename — and
  # if mix ever stops naming it this way the escript loses its quiet logger
  # rather than doing something dangerous, with `quiet_logger:` to put it back.
  defp escript_name, do: ~c"#{Application.get_application(__MODULE__)}_escript"

  # The hosted sync store moved from sasha.don.ee/laev to roki.ee/api/laev.
  #
  # The old address still forwards, so an install that saved it keeps working
  # and nothing here is urgent — but a saved copy of it means depending on that
  # forward forever, so exactly that one value is rewritten. Exactly: anything
  # else is somebody's own server, and rewriting that would point them at a
  # stranger's. Only touched when it is in the config file, never when it comes
  # from the environment, which is not ours to edit.
  @doc false
  def migrate_hosted_sync_url do
    if Laev.Config.file_value("LAEV_SYNC_URL") == Laev.Sync.legacy_url() do
      Laev.Config.write([{"LAEV_SYNC_URL", Laev.Sync.default_url()}])
      Laev.Scope.set(:sync_url, Laev.Sync.default_url())
    end

    :ok
  rescue
    _ -> :ok
  end

  # One-time rename migration: adopt the old ~/.config/{kala,kino}/config and
  # ~/.{kala,kino} data dirs (positions, tracks, resume, watchlist, blocklist)
  # when the new laev locations don't exist yet — the most recent old name
  # wins. Best-effort — never blocks boot.
  defp migrate_from_old_names do
    home = System.user_home!()
    config_home = System.get_env("XDG_CONFIG_HOME") || Path.join(home, ".config")

    for old <- ["kala", "kino"] do
      migrate_dir(Path.join(config_home, old), Path.join(config_home, "laev"))
      migrate_dir(Path.join(home, "." <> old), Path.join(home, ".laev"))
    end

    :ok
  rescue
    _ -> :ok
  end

  defp migrate_dir(old, new) do
    if File.dir?(old) and not File.exists?(new) do
      File.cp_r(old, new)

      # Old-name banner art would keep overriding the new built-in wordmark —
      # don't carry it across the rename.
      Path.join(new, "banner*.txt") |> Path.wildcard() |> Enum.each(&File.rm/1)
    end
  end
end
