defmodule Laev.Atomic do
  @moduledoc """
  Write a file so that nobody ever reads it half-written.

  `File.write/2` truncates and then fills, so between those two there is a
  moment when the file is empty — and laev's state is a directory of tiny files
  that other code reads whenever it likes. Sync reads all of `positions/` to
  work out what changed; one file caught in that moment reads as `""`, which is
  not "unwatched" but is indistinguishable from it.

  That is not a theory. On one account, 48 position marks went empty between
  October and November — single episodes inside finished series, films that had
  been rated and dated — each one a file read while a pull was rewriting it.
  The empty value was then pushed as the newest truth and every device agreed.

  So a write goes to a temporary file beside the real one and is renamed over
  it. `rename/2` within a directory is atomic on every filesystem laev runs on:
  a reader sees the old contents or the new ones, never nothing.

  Falls back to a plain write if the rename cannot be done — a read-only
  directory, a filesystem that refuses it — because a file written the risky
  way is better than a file not written.
  """

  @doc """
  Write `contents` to `path` atomically. Same return as `File.write/2`.

  The temporary name carries the writing process's own unique integer, so two
  processes writing the same path do not collide in the temporary file either.
  """
  @spec write(Path.t(), iodata()) :: :ok | {:error, File.posix()}
  def write(path, contents) do
    temp = path <> ".tmp-#{System.unique_integer([:positive])}"

    with :ok <- File.write(temp, contents),
         :ok <- File.rename(temp, path) do
      :ok
    else
      error ->
        File.rm(temp)
        # Whatever went wrong with the temporary file, the caller asked for the
        # contents to be on disk. Try the plain way rather than silently not.
        with {:error, _reason} <- error, do: File.write(path, contents)
    end
  end

  @doc """
  Like `write/2` but raising, for the callers that already assumed success.
  """
  @spec write!(Path.t(), iodata()) :: :ok
  def write!(path, contents) do
    case write(path, contents) do
      :ok -> :ok
      {:error, reason} -> raise File.Error, reason: reason, action: "write to", path: path
    end
  end
end
