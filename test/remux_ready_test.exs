defmodule Laev.RemuxReadyTest do
  use ExUnit.Case, async: false

  alias Laev.Remux

  # When a browser may start playing a remux that is still being written.
  #
  # The numbers in these playlists are the real ones. Measured on a 1080p
  # re-encode of a 90-second source (ffmpeg 9.0.2, libx264 veryfast, -b:v 6M):
  #
  #   no forced keyframes:  segments 10.4 s, 10.4 s, 9.6 s — three of them at
  #                         9.85 s wall, thirty seconds of film
  #   keyframes at 4 s:     segments 4.0 s each — three at 4.07 s wall, two at
  #                         2.85 s
  #
  # So a segment count said nothing about how much film was in hand, because
  # nothing made a segment a known length.

  defp with_playlist(contents, fun) do
    id = Enum.map_join(1..16, fn _ -> Enum.random(~w(0 1 2 3 4 5 6 7 8 9 a b c d e f)) end)
    dir = Remux.dir(id)
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "index.m3u8"), contents)
    on_exit(fn -> File.rm_rf(dir) end)
    fun.(id)
  end

  defp playlist(segment_seconds) do
    head = """
    #EXTM3U
    #EXT-X-VERSION:3
    #EXT-X-TARGETDURATION:4
    #EXT-X-MEDIA-SEQUENCE:0
    """

    body =
      segment_seconds
      |> Enum.with_index()
      |> Enum.map_join(fn {seconds, i} -> "#EXTINF:#{seconds},\nseg#{i}.ts\n" end)

    head <> body
  end

  describe "enough film to start on" do
    test "two four-second segments are" do
      with_playlist(playlist([4.0, 4.0]), fn id ->
        assert Remux.await_ready(id, :fast, 100) == :ok
      end)
    end

    test "one is not" do
      with_playlist(playlist([4.0]), fn id ->
        assert Remux.await_ready(id, :fast, 100) == {:error, :timeout}
      end)
    end

    test "one long segment from a stream copy is" do
      # A copy cannot have its keyframes forced, so its segments are whatever
      # the source's are — and it runs tens of times faster than playback, so
      # it is never the thing that runs out.
      with_playlist(playlist([10.4]), fn id ->
        assert Remux.await_ready(id, :fast, 100) == :ok
      end)
    end

    test "a finished remux is, however short" do
      with_playlist(playlist([1.2]) <> "#EXT-X-ENDLIST\n", fn id ->
        assert Remux.await_ready(id, :fast, 100) == :ok
        assert Remux.await_ready(id, :complete, 100) == :ok
      end)
    end

    test "an unfinished one is not complete, whatever it holds" do
      with_playlist(playlist([4.0, 4.0, 4.0, 4.0]), fn id ->
        assert Remux.await_ready(id, :fast, 100) == :ok
        assert Remux.await_ready(id, :complete, 100) == {:error, :timeout}
      end)
    end

    test "an empty playlist is not" do
      with_playlist("#EXTM3U\n", fn id ->
        assert Remux.await_ready(id, :fast, 100) == {:error, :timeout}
      end)
    end

    test "nothing written yet is not" do
      id = String.duplicate("a", 16)
      File.rm_rf(Remux.dir(id))

      assert Remux.await_ready(id, :fast, 100) == {:error, :timeout}
    end
  end

  describe "the segment length the encoder is held to" do
    # The shape `probe_streams/1` hands over: a re-encode, because the source
    # is HEVC and a browser cannot read it.
    @hevc [
      %{index: 0, kind: "video", codec: "hevc", lang: ""},
      %{index: 1, kind: "audio", codec: "aac", lang: "jpn"}
    ]

    test "is the same number the playlist is cut at" do
      # The fix is only a fix while these two agree, so they come from one
      # constant and this reads them back out of the command.
      args = Laev.Remux.Worker.args_for("http://example/f.mkv", "/tmp/laev-test", [], @hevc)

      segment_seconds = value_after(args, "-hls_time")
      keyframes = value_after(args, "-force_key_frames")

      assert keyframes == "expr:gte(t,n_forced*#{segment_seconds})",
             "a segment begins at a keyframe or not at all: #{keyframes} vs #{segment_seconds}"
    end

    test "a stream copy is not asked for keyframes it cannot make" do
      h264 = [
        %{index: 0, kind: "video", codec: "h264", lang: ""},
        %{index: 1, kind: "audio", codec: "aac", lang: "jpn"}
      ]

      args = Laev.Remux.Worker.args_for("http://example/f.mkv", "/tmp/laev-test", [], h264)

      assert "copy" == value_after(args, "-c:v")
      refute "-force_key_frames" in args
    end

    defp value_after(args, flag) do
      case Enum.find_index(args, &(&1 == flag)) do
        nil -> nil
        i -> Enum.at(args, i + 1)
      end
    end
  end
end
