defmodule Laev.SourcesDocTest do
  use ExUnit.Case, async: true

  # The examples in `Laev.Sources`' docs, run rather than believed. Roki reads
  # these to decide what it can stop copying.
  doctest Laev.Sources, only: [maybe_audio_in?: 2]
end
