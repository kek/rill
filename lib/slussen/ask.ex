defmodule Slussen.Ask do
  @moduledoc """
  Super+I: say what to do with the windows, and a language model writes a program in EYG
  that does it.

  The model never gets to do anything itself. Its program runs on a copy of the state of the
  policy, with only `Desktop` and `Plan` from `Slussen.Eyg`. What comes out is a plan, which
  `Slussen.Policy` shows and does nothing with until the user agrees. If the program does not
  work the model is told why, and tries again.

  The setting `prompt` is a command that asks the user for a line of text and prints it.
  `model` says which model, behind an API like that of OpenAI:

      %{url: "http://127.0.0.1:1234/v1", name: "some-model",
        key: {:command, "pass show some-model"}, leave_out: ["org.keepassxc.KeePassXC"]}

  The key is text, or the first line that a command prints. The command runs each time.

  Its instructions are in `priv/eyg/ask.md`. It is sent those, what the user wrote, and the
  program, title and place of every window except those from programs in `leave_out`.
  """

  alias Slussen.Eyg
  require Logger

  @tries 3
  @patience 185_000

  @doc """
  Does all of that in a process of its own. The caller gets `{:ask, id, event}`, where the
  event is `{:thinking, text}`, `{:plan, steps, code}`, `{:say, text}` and always at last `:done`.
  `prompt` is a function that returns the text, and `state` one that returns the policy and
  its state after that.
  """
  def run(id, prompt, state) do
    to = self()
    tell = &send(to, {:ask, id, &1})

    spawn(fn ->
      try do
        with {:ok, model} <- model(),
             {:ok, text} <- prompt.(),
             tell.({:thinking, text}),
             {:ok, model} <- with_key(model) do
          {policy, p} = state.()

          case program(text, policy, p, model) do
            {:ok, steps, code} -> tell.({:plan, steps, code})
            {:say, text} -> tell.({:say, text})
            {:error, reason} -> tell.({:say, "That did not work: " <> reason})
          end
        else
          {:error, reason} -> tell.({:say, reason})
          nil -> :ok
        end
      rescue
        e ->
          Logger.error("ask: " <> Exception.format(:error, e, __STACKTRACE__))
          tell.({:say, "That did not work, see the log."})
      after
        tell.(:done)
      end
    end)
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

  @doc "A program that does what `text` says: `{:ok, steps, code}`, `{:say, text}` or an error."
  def program(text, policy, p, model) do
    desktop = desktop(policy, p, model)

    messages = [
      %{role: :system, content: File.read!(Application.app_dir(:slussen, "priv/eyg/ask.md"))},
      %{role: :user, content: "#{text}\n\nThe desktop now:\n#{JSON.encode!(Eyg.desktop(desktop))}"}
    ]

    attempt(messages, policy, p, model, @tries)
  end

  defp attempt(messages, policy, p, model, tries) do
    with {:ok, answer} <- complete(messages, model) do
      code = code(answer)

      case rehearse(code, policy, p, model) do
        {:ok, steps} ->
          {:ok, steps, code}

        {:say, text} ->
          {:say, text}

        {:error, reason} when tries > 1 ->
          Logger.info("ask: trying again, since #{reason}")
          again = "That did not work: #{reason}\nAnswer with the whole program, corrected."
          more = [%{role: :assistant, content: answer}, %{role: :user, content: again}]
          attempt(messages ++ more, policy, p, model, tries - 1)

        error ->
          error
      end
    end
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

  defp code(answer) do
    case Regex.run(~r/```\w*\n(.*?)```/s, answer) do
      [_, code] -> code
      nil -> answer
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

    case :httpc.request(:post, request, options, body_format: :binary) do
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
      true -> with :ok <- File.write(file, [about, code]), do: {:ok, {:eyg, file}}
    end
  end

  def save(_, nil), do: {:error, "there is no program to save"}
end
