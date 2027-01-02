defmodule Slussen.Trash do
  @moduledoc "Puts a file in the trash of the desktop, where file managers can bring it back."

  @doc "`:ok` or `{:error, reason}`, and then the file is where it was."
  def put(file) do
    trash = Path.join(data(), "Trash")
    [files, infos] = for name <- ["files", "info"], do: Path.join(trash, name)
    time = NaiveDateTime.local_now() |> NaiveDateTime.to_iso8601()
    path = URI.encode(file, &(&1 == ?/ or URI.char_unreserved?(&1)))
    info = "[Trash Info]\nPath=#{path}\nDeletionDate=#{time}\n"

    with :ok <- File.mkdir_p(files),
         :ok <- File.mkdir_p(infos),
         {:ok, name} <- claim(infos, files, Path.basename(file), info, 1) do
      with {:error, reason} <- File.rename(file, Path.join(files, name)) do
        File.rm(Path.join(infos, name <> ".trashinfo"))
        {:error, reason}
      end
    end
  end

  # Nobody else gets the same name.
  defp claim(infos, files, base, info, n) do
    root = Path.rootname(base)
    name = if n == 1, do: base, else: "#{root}.#{n}#{Path.extname(base)}"
    note = Path.join(infos, name <> ".trashinfo")

    case File.write(note, info, [:exclusive]) do
      {:error, :eexist} ->
        claim(infos, files, base, info, n + 1)

      {:error, reason} ->
        {:error, reason}

      :ok ->
        if File.exists?(Path.join(files, name)) do
          File.rm(note)
          claim(infos, files, base, info, n + 1)
        else
          {:ok, name}
        end
    end
  end

  defp data do
    case System.get_env("XDG_DATA_HOME") do
      "/" <> _ = dir -> dir
      _ -> Path.expand("~/.local/share")
    end
  end
end
