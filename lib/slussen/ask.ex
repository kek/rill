defmodule Slussen.Ask do
  @moduledoc """
  The effects `Model` and `Rehearse` of `Slussen.Eyg`. Super+A uses them, in
  `priv/eyg/ask.eyg`: a language model writes a program that does what you say.

  The model never gets to do anything itself. Its program runs on a copy of the state of the
  policy, with only `Desktop` and `Plan`. What comes out is a plan, which is only shown.

  `model` in the config says which model, behind an API like that of OpenAI:

      %{url: "http://127.0.0.1:1234/v1", name: "some-model",
        key: {:command, "pass show some-model"}, leave_out: ["org.keepassxc.KeePassXC"]}

  The key is text, or the first line that a command prints. The command runs each time.

  Its instructions are in `priv/eyg/ask.md`. It is sent those, the conversation, and the
  program, title and place of every window except those from programs in `leave_out`.
  """

  alias Slussen.Eyg
  require Logger

  @patience 185_000
  @turns 11

  @doc """
  Does `{:model, turns}` or `{:rehearse, code}` in a process of its own, and sends the caller
  `{:program, id, {:answer, n, answer}}`. Send the process `:stop` to give up.
  """
  def run(id, n, request, policy, p) do
    to = self()

    spawn(fn ->
      answer =
        try do
          answer(request, policy, p)
        rescue
          e ->
            Logger.error("ask: " <> Exception.format(:error, e, __STACKTRACE__))
            {:error, "that did not work, see the log"}
        end

      send(to, {:program, id, {:answer, n, answer}})
    end)
  end

  defp answer({:model, turns}, policy, p) do
    with {:ok, model} <- model(),
         {:ok, model} <- with_key(model),
         {:ok, answer} <- chat(turns, policy, p, model),
         do: answer
  end

  defp answer({:rehearse, code}, policy, p) do
    leave_out = with {:ok, model} <- model(), do: Map.take(model, [:leave_out]), else: (_ -> %{})

    case rehearse(code, policy, p, leave_out) do
      {:ok, steps} -> %{steps: steps, text: ""}
      {:say, text} -> %{steps: [], text: text}
      {:error, reason} -> {:error, reason}
    end
  end

  defp answer({:saved, _}, _, _), do: saved()

  defp answer({:trash, file}, _, _) do
    with {:error, reason} <- Slussen.Trash.put(file),
         do: {:error, "#{:file.format_error(reason)}"}
  end

  # Read when it is needed, so that the key is not in the state of anything, which ends up in
  # the log if it crashes.
  defp model do
    case Slussen.Config.load() do
      {:ok, %{model: %{} = model}} -> {:ok, model}
      {:ok, _} -> {:error, "Which model to use is missing: `model` in the config."}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc false
  def with_key(%{key: {:command, command}} = model) do
    path = System.get_env("SLUSSEN_PATH") || System.get_env("PATH")
    # What it says about an error goes to the log.
    {out, _} = System.cmd("sh", ["-c", command], env: [{"PATH", path}])

    case out |> String.split("\n") |> hd() |> String.trim() do
      "" -> {:error, "No key for the model from: " <> command}
      key -> {:ok, %{model | key: key}}
    end
  end

  def with_key(model), do: {:ok, model}

  @doc """
  What the model says next, after turns such as `[{"User", "a grid"}]`: what it says about
  its program, the program, and all of it.
  """
  def chat(turns, policy, p, model) do
    desktop = JSON.encode!(Eyg.desktop(desktop(policy, p, model)))
    instructions = File.read!(Application.app_dir(:slussen, "priv/eyg/ask.md"))

    # Enough to know what "the same as before" is. The first is from the user.
    turns = turns |> Enum.take(-@turns) |> Enum.drop_while(&(elem(&1, 0) != "User"))

    turns =
      for {who, text} <- turns,
          do: %{role: if(who == "User", do: :user, else: :assistant), content: text}

    # As it is now, which is not what the model was told before.
    now = &%{&1 | content: "#{&1.content}\n\nThe desktop now:\n#{desktop}"}
    messages = [%{role: :system, content: instructions} | List.update_at(turns, -1, now)]
    with {:ok, answer} <- complete(messages, model), do: {:ok, parts(answer)}
  end

  @doc "What a program would do, without doing it."
  def rehearse(code, policy, p, model \\ %{}) do
    rehearse(%{code: code, policy: policy, p: p, model: model, answers: [], steps: [], no: nil})
  end

  defp rehearse(r) do
    case Eyg.next(r.code, r.answers, effects: ["Desktop", "Plan"]) do
      {:ask, :desktop} ->
        rehearse(answer(r, desktop(r.policy, r.p, r.model)))

      {:ask, {:plan, steps}} ->
        case r.policy.plan(r.p, steps) do
          {:ok, p} -> rehearse(answer(%{r | p: p, steps: r.steps ++ steps, no: nil}, :ok))
          {:error, reason} -> rehearse(answer(%{r | no: reason}, {:error, reason}))
        end

      {:done, _} when r.no != nil ->
        {:error, "the plan was refused, #{r.no}"}

      {:done, text} when r.steps == [] ->
        if text == "", do: {:error, "it did not perform Plan with any steps"}, else: {:say, text}

      {:done, _} ->
        {:ok, r.steps}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp answer(r, answer), do: %{r | answers: r.answers ++ [answer]}

  defp desktop(policy, p, model) do
    left_out = model[:leave_out] || []
    Map.update!(policy.desktop(p), :windows, &Enum.reject(&1, fn w -> w.app_id in left_out end))
  end

  defp parts(answer) do
    case Regex.run(~r/^(.*?)```\w*\n(.*?)```/s, answer) do
      [_, said, code] ->
        %{said: said |> String.trim() |> String.slice(0, 500), code: code, answer: answer}

      nil ->
        %{said: "", code: answer, answer: answer}
    end
  end

  ## The model

  defp complete(messages, model) do
    # Not started with slussen, which may have been running since before they were needed.
    for app <- [:inets, :ssl], do: {:ok, _} = Application.ensure_all_started(app)
    url = String.trim_trailing(model.url, "/") <> "/chat/completions"
    key = if model[:key], do: [{~c"authorization", ~c"Bearer #{model.key}"}], else: []
    body = JSON.encode!(%{model: model.name, messages: messages})
    request = {to_charlist(url), key, ~c"application/json", body}
    options = [timeout: @patience, connect_timeout: 5_000, autoredirect: false] ++ ssl(url)

    case request(request, options) do
      {:ok, {{_, 200, _}, _, body}} ->
        case JSON.decode(body) do
          {:ok, %{"choices" => [%{"finish_reason" => "length"} | _]}} ->
            {:error, "the model's answer was too long, and cut off"}

          {:ok, %{"choices" => [%{"message" => %{"content" => text}} | _]}} when is_binary(text) ->
            {:ok, text}

          _ ->
            {:error, "the model answered with something else than text"}
        end

      {:ok, {{_, status, _}, _, body}} ->
        {:error, "the model's server answered #{status}#{why(body)}"}

      {:error, reason} ->
        Logger.error("ask: no answer from #{url}: #{inspect(reason)}")
        {:error, "no answer from the model at #{url}"}
    end
  end

  # So that it can be stopped: some servers do one thing at a time, and would be busy.
  defp request(request, options) do
    {:ok, ref} = :httpc.request(:post, request, options, sync: false, body_format: :binary)

    receive do
      {:http, {^ref, {:error, reason}}} ->
        {:error, reason}

      {:http, {^ref, answer}} ->
        {:ok, answer}

      :stop ->
        :httpc.cancel_request(ref)
        exit(:normal)
    end
  end

  defp why(body) do
    case JSON.decode(body) do
      {:ok, %{"error" => %{"message" => text}}} when is_binary(text) ->
        ": " <> String.slice(text, 0, 200)

      _ ->
        ""
    end
  end

  defp ssl("https:" <> _), do: [ssl: :httpc.ssl_verify_host_options(true)]
  defp ssl(_), do: []

  ## Saving

  @doc "Writes a program to a file next to the config, for `{:eyg, file}`."
  def save(name, %{text: text, code: code}) do
    file = Path.join(Path.dirname(Slussen.Config.path()), "#{name}.eyg")
    about = for line <- String.split(text, ~r/\R/), do: "// #{line}\n"

    cond do
      not (name =~ ~r/\A[\w-]+\z/) -> {:error, "a name has only letters, digits, _ and -"}
      File.exists?(file) -> {:error, "there is one already: #{file}"}
      true -> with :ok <- File.write(file, [about, "\n", code]), do: {:ok, {:eyg, file}}
    end
  end

  def save(_, nil), do: {:error, "there is no program to save"}

  @doc "Saves a program under a name made from what was asked for. Says how it went."
  def save_last(%{text: text, code: code} = program) do
    same = Enum.find(files(), fn {_, content} -> String.ends_with?(content, code) end)

    if same do
      "Already saved: #{label(same)}"
    else
      base = file_name(text)
      names = [base | for(n <- 2..999, do: "#{base}-#{n}")]
      taken = for {file, _} <- files(), do: Path.basename(file, ".eyg")

      case save(Enum.find(names, &(&1 not in taken)), program) do
        {:ok, {:eyg, file}} ->
          "Saved: #{label({file, File.read!(file)})}"

        {:error, reason} ->
          "Could not save: #{if is_atom(reason), do: :file.format_error(reason), else: reason}"
      end
    end
  end

  @doc "The programs next to the config, newest first. The name is the file, and the text what it does."
  def saved, do: for({file, _} = program <- files(), do: %{name: file, text: label(program)})

  defp files do
    found =
      for file <- Path.wildcard(Path.join(Path.dirname(Slussen.Config.path()), "*.eyg")),
          {:ok, %{mtime: time}} <- [File.stat(file, time: :posix)],
          {:ok, content} <- [File.read(file)],
          String.valid?(content),
          do: {-time, file, content}

    for {_, file, content} <- Enum.sort(found), do: {file, content}
  end

  # The comment that it begins with, or else the name of the file.
  defp label({file, content}) do
    about =
      content
      |> String.split(~r/\R/)
      |> Enum.take_while(&String.starts_with?(&1, "//"))
      |> Enum.map(
        &(&1
          |> String.trim_leading("/")
          |> String.replace(~r/[\s\p{C}]+/u, " ")
          |> String.trim())
      )
      |> Enum.reject(&(&1 == ""))
      |> Enum.join(", ")

    cond do
      about == "" -> Path.basename(file, ".eyg")
      String.length(about) > 70 -> String.slice(about, 0, 69) <> "…"
      true -> about
    end
  end

  defp file_name(text) do
    name =
      text
      |> String.normalize(:nfd)
      |> String.replace(~r/\p{M}/u, "")
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/, "-")
      |> String.slice(0, 40)
      |> String.trim("-")

    if name == "", do: "saved", else: name
  end
end
