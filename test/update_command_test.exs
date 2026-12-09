defmodule Laev.UpdateCommandTest do
  use ExUnit.Case, async: true

  alias Laev.CLI

  # `laev update` used to print "already up to date — nothing to do" and leave
  # you at a shell prompt to type `laev` yourself. Nobody types `laev update`
  # in order to arrive back at a prompt — the hand-off after a real update has
  # always understood that, and this is the other half of it.

  describe "what laev update does once it knows the latest release" do
    test "installs when there is something newer" do
      assert CLI.update_action("0.1.58", "0.1.59", true) == :install
      assert CLI.update_action("0.1.58", "0.1.59", false) == :install
      assert CLI.update_action("0.1.9", "0.1.10", true) == :install, "0.1.10 is newer than 0.1.9"
    end

    test "launches laev in a terminal when there is nothing to install" do
      assert CLI.update_action("0.1.59", "0.1.59", true) == :launch
    end

    test "reports and opens nothing when it is being scripted" do
      assert CLI.update_action("0.1.59", "0.1.59", false) == :report
    end

    test "a local build ahead of the latest release still launches" do
      # Running a version GitHub has never heard of is not a reason to refuse.
      assert CLI.update_action("0.2.0", "0.1.59", true) == :launch
      assert CLI.update_action("0.2.0", "0.1.59", false) == :report
    end
  end
end
