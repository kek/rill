defmodule Slussen.SaveTest do
  # Not async: where the config is, is the same for all.
  use ExUnit.Case
  alias Slussen.Ask

  @moduletag :tmp_dir

  test "saving the last program, and the list of them", %{tmp_dir: dir} do
    before = System.get_env("SLUSSEN_CONFIG")
    System.put_env("SLUSSEN_CONFIG", "#{dir}/config.exs")

    on_exit(fn ->
      if before,
        do: System.put_env("SLUSSEN_CONFIG", before),
        else: System.delete_env("SLUSSEN_CONFIG")
    end)

    assert Ask.saved() == []

    save = &Ask.save_last(%{text: &1, code: &2})

    assert save.("Hälften åt ../var!\nbredare", "// by the model\na") ==
             "Saved: Hälften åt ../var!, bredare"

    file = "#{dir}/halften-at-var-bredare.eyg"
    assert File.read!(file) == "// Hälften åt ../var!\n// bredare\n\n// by the model\na"

    # The same again, and another with the same words.
    assert "Already saved: Hälften" <> _ = save.("other", "// by the model\na")
    assert "Saved: " <> _ = save.("Hälften åt ../var!\nbredare", "b")
    assert File.exists?("#{dir}/halften-at-var-bredare-2.eyg")
    assert "Saved: " <> _ = save.("窓", "c")
    assert File.exists?("#{dir}/saved.eyg")

    # Newest first; without a comment it has the name of the file.
    File.write!("#{dir}/mine.eyg", "d")

    for {name, t} <- [
          {"halften-at-var-bredare", 1},
          {"halften-at-var-bredare-2", 2},
          {"saved", 3},
          {"mine", 4}
        ],
        do: File.touch!("#{dir}/#{name}.eyg", t)

    assert ["mine", "窓", "Hälften" <> _, "Hälften" <> _] = Enum.map(Ask.saved(), & &1.text)
    assert %{text: "mine", name: "#{dir}/mine.eyg"} == hd(Ask.saved())

    System.put_env("SLUSSEN_CONFIG", "#{dir}/gone/config.exs")
    assert "Could not save: " <> _ = save.("e", "e")
  end

  test "the trash", %{tmp_dir: dir} do
    before = System.get_env("XDG_DATA_HOME")
    System.put_env("XDG_DATA_HOME", "#{dir}/data")

    on_exit(fn ->
      if before,
        do: System.put_env("XDG_DATA_HOME", before),
        else: System.delete_env("XDG_DATA_HOME")
    end)

    for text <- ["one", "two"] do
      File.write!("#{dir}/å b.eyg", text)
      assert Slussen.Trash.put("#{dir}/å b.eyg") == :ok
      refute File.exists?("#{dir}/å b.eyg")
    end

    assert File.read!("#{dir}/data/Trash/files/å b.eyg") == "one"
    assert File.read!("#{dir}/data/Trash/files/å b.2.eyg") == "two"
    info = File.read!("#{dir}/data/Trash/info/å b.2.eyg.trashinfo")

    assert info =~
             ~r"\A\[Trash Info\]\nPath=/.*/%C3%A5%20b\.eyg\nDeletionDate=\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\n\z"

    assert Slussen.Trash.put("#{dir}/none.eyg") == {:error, :enoent}
    assert length(File.ls!("#{dir}/data/Trash/info")) == 2
  end
end
