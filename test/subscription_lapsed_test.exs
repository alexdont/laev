defmodule Laev.SubscriptionLapsedTest do
  use ExUnit.Case, async: true

  alias Laev.{Account, Doctor}

  # Real-Debrid answers 200 for a lapsed account as readily as a paid one: same
  # endpoint, same shape, `type` reading "free" and an expiry in the past. laev
  # read the status and called the subscription fine, then collected a 403 from
  # every unrestrict — which reads to the user as fifty broken releases rather
  # than one expired plan, and said nothing at all at launch.

  defp rd(type, expires_in_days) do
    %{
      "username" => "someone",
      "type" => type,
      "expiration" =>
        DateTime.utc_now() |> DateTime.add(expires_in_days * 86_400, :second) |> DateTime.to_iso8601()
    }
  end

  describe "what counts as a plan that can serve a file" do
    test "premium with days left" do
      assert Doctor.premium?(rd("premium", 30))
      assert Doctor.premium?(rd("premium", 1))
    end

    test "premium whose last day has passed cannot" do
      # The reported case: nothing in the answer says no except the date.
      refute Doctor.premium?(rd("premium", -1))
      refute Doctor.premium?(rd("premium", -400))
    end

    test "nor premium that ran out moments ago" do
      body = %{
        "username" => "someone",
        "type" => "premium",
        "expiration" => DateTime.utc_now() |> DateTime.add(-5, :second) |> DateTime.to_iso8601()
      }

      refute Doctor.premium?(body)
    end

    test "a free account cannot, whatever its dates say" do
      refute Doctor.premium?(rd("free", 30))
      refute Doctor.premium?(rd("", 30))
      refute Doctor.premium?(%{"username" => "someone"})
    end

    test "and an answer with no expiry in it is not called expired" do
      # Being unsure is never a reason to refuse to play something: that rule
      # is older than this fix and this must not break it.
      assert Doctor.premium?(%{"username" => "someone", "type" => "premium"})
      assert Doctor.premium?(%{"username" => "someone", "type" => "premium", "expiration" => "not a date"})
    end
  end

  describe "what the check reports" do
    test "a paid account passes, with its details" do
      assert {:ok, detail} = Doctor.rd_verdict(rd("premium", 30))
      assert detail =~ "someone"
      assert detail =~ "premium"
      assert detail =~ "days left"
    end

    test "a lapsed one is an error, and says why in words Account reads" do
      assert {:error, detail} = Doctor.rd_verdict(rd("premium", -3))
      assert detail =~ "not premium"
      assert Account.rejection?(detail), "or laev would call it an unreachable network"
    end

    test "and so is a free one" do
      assert {:error, detail} = Doctor.rd_verdict(rd("free", 30))
      assert Account.rejection?(detail)
    end
  end

  describe "an expired plan is told apart from an unreachable one" do
    test "the words a lapsed check comes back with are read as a rejection" do
      # The coupling worth a test: `Laev.Doctor` writes these and
      # `Laev.Account` reads them, and a reworded check would otherwise
      # quietly turn "your plan ran out" into "could not be checked" — which
      # laev deliberately does *not* block on.
      assert Account.rejection?("not premium — someone · free · -3 days left")
      assert Account.rejection?("token rejected (401)")
      assert Account.rejection?("account locked or not premium (403)")
    end

    test "while a network that could not be reached is not" do
      refute Account.rejection?("unreachable: %Req.TransportError{reason: :timeout}")
      refute Account.rejection?("Real-Debrid answered 502")
      refute Account.rejection?(nil)
    end
  end
end
