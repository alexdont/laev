defmodule Laev.ProbeTimingsTest do
  use ExUnit.Case, async: false

  alias Laev.{Blocklist, Providers, Scope}

  # Where a probe's time went. A check that takes six seconds used to say
  # nothing about which of its five provider calls took them — the add, the
  # wait for the file list, the select, the links, the unrestrict — and that is
  # the difference between knowing what to fix and guessing.
  #
  # These run through the blocklist, which answers without touching the
  # network: the point under test is the envelope and who is told about it, not
  # Real-Debrid's latency.

  setup do
    dir = Path.join(System.tmp_dir!(), "laev-timings-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    {:ok, scope: Scope.new(dir, %{})}
  end

  defp source(name) do
    hash = Base.encode16(:crypto.strong_rand_bytes(20), case: :lower)
    %{name: name, hash: hash, magnet: "magnet:?xt=urn:btih:#{hash}", size: 1}
  end

  defp blocked(name) do
    src = source(name)
    Blocklist.block(src.hash)
    src
  end

  describe "a probe says where its time went" do
    test "the total, the steps it made, and whether it asked the provider at all", %{scope: scope} do
      Scope.run(scope, fn ->
        src = blocked("Blocked.Release.1080p")

        assert {{:error, :known_blocked}, report} = Providers.timed_probe(src, patience: 1)

        assert is_integer(report.total_ms)
        assert report.total_ms >= 0
        assert report.steps == %{}, "a release laev already knows about costs no calls"
        refute report.reused
      end)
    end
  end

  describe "who is told" do
    test "a caller that asked gets a timings message before each result", %{scope: scope} do
      Scope.run(scope, fn ->
        test = self()
        sources = Enum.with_index([blocked("A.1080p"), blocked("B.1080p")])
        notify = fn message -> send(test, message) end

        Providers.probe_sources(sources, notify: notify, timings: true, patience: 1)

        for _ <- 1..2 do
          assert_received {:timings, index, source, report} when is_integer(index)
          assert source.name in ["A.1080p", "B.1080p"]
          assert is_integer(report.total_ms)
        end

        assert_received {:result, _index, _source, {:error, :known_blocked}}
        assert_received {:result, _index, _source, {:error, :known_blocked}}
      end)
    end

    test "a caller that did not ask is sent nothing new", %{scope: scope} do
      Scope.run(scope, fn ->
        test = self()
        sources = Enum.with_index([blocked("C.1080p")])

        # The shape every existing caller handles, and only that shape: a
        # notify is somebody else's function, and a message it has never seen
        # would be a crash in their code rather than a feature.
        notify = fn {:result, index, source, result} ->
          send(test, {:only_results, index, source.name, result})
        end

        Providers.probe_sources(sources, notify: notify, patience: 1)

        assert_received {:only_results, 0, "C.1080p", {:error, :known_blocked}}
        refute_received {:timings, _index, _source, _report}
      end)
    end
  end
end
