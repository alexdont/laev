defmodule Laev.HostLoggerTest do
  # Not async: the setting lives in the application environment.
  use ExUnit.Case

  alias Laev.Application, as: App

  # What the VM is actually told when laev runs as its escript. Measured from
  # the built binary (`:init.get_argument(:escript)`), not invented — the whole
  # point of the rule is to recognise this and nothing else.
  @own_escript {:ok, [[~c"main", ~c"laev_escript"]]}
  @other_escript {:ok, [[~c"main", ~c"someone_elses_escript"]]}
  @not_an_escript :error

  setup do
    prior = Application.fetch_env(:laev, :quiet_logger)

    on_exit(fn ->
      case prior do
        {:ok, value} -> Application.put_env(:laev, :quiet_logger, value)
        :error -> Application.delete_env(:laev, :quiet_logger)
      end
    end)

    Application.delete_env(:laev, :quiet_logger)
    :ok
  end

  describe "laev inside somebody else's application" do
    test "leaves the logger alone" do
      # The bug: `Laev.Log.install/0` removes every handler and every primary
      # filter at boot. A Phoenix host lost its :default handler, got back the
      # one OTP installs with filter_default: :stop, and logged nothing of its
      # own for weeks — no request log, no Logger.info, and no translation of
      # OTP crash reports either.
      refute App.quiet_logger?(nil, @not_an_escript)
    end

    test "is not fooled by the host being an escript of its own" do
      # Another program's terminal is no more ours than a web server's.
      refute App.quiet_logger?(nil, @other_escript)
    end
  end

  describe "laev as the program" do
    test "its own escript takes the logger" do
      assert App.quiet_logger?(nil, @own_escript)
    end
  end

  describe "the setting settles it either way" do
    test "a host can ask for the quiet file handler" do
      assert App.quiet_logger?(true, @not_an_escript)
    end

    test "and can refuse it where laev would have taken it" do
      refute App.quiet_logger?(false, @own_escript)
    end

    test "the live function reads the setting" do
      Application.put_env(:laev, :quiet_logger, true)
      assert App.quiet_logger?()

      Application.put_env(:laev, :quiet_logger, false)
      refute App.quiet_logger?()
    end

    test "unset, a test run is not a program laev owns" do
      # This suite is the library case, so this is the same answer a host gets.
      assert Application.fetch_env(:laev, :quiet_logger) == :error
      refute App.quiet_logger?()
    end
  end
end
