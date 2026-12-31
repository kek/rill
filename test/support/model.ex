defmodule Slussen.Test.Model do
  @moduledoc "Stands in for the server of a language model: gives the answers it was started with."

  @doc "The url. Each request is sent to the caller as `{:asked, headers, body}`."
  def start(answers) do
    to = self()
    {:ok, l} = :gen_tcp.listen(0, [:binary, packet: :raw, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(l)
    pid = spawn_link(fn -> receive(do: (:go -> Enum.each(answers, &serve(l, &1, to)))) end)
    :ok = :gen_tcp.controlling_process(l, pid)
    send(pid, :go)
    "http://127.0.0.1:#{port}/v1"
  end

  defp serve(l, answer, to) do
    {:ok, c} = :gen_tcp.accept(l)
    {headers, body} = read(c, "")
    send(to, {:asked, headers, JSON.decode!(body)})

    {status, reply} =
      case answer do
        :cut_off ->
          message = %{role: "assistant", content: "let"}
          {200, %{choices: [%{message: message, finish_reason: "length"}]}}

        {status, message} ->
          {status, %{error: %{message: message}}}

        text ->
          {200, %{choices: [%{message: %{role: "assistant", content: text}}]}}
      end

    reply = JSON.encode!(reply)

    head =
      "HTTP/1.1 #{status} X\r\ncontent-length: #{byte_size(reply)}\r\nconnection: close\r\n\r\n"

    :gen_tcp.send(c, head <> reply)
    :gen_tcp.close(c)
  end

  defp read(c, got) do
    with [headers, body] <- String.split(got, "\r\n\r\n", parts: 2),
         [_, n] <- Regex.run(~r/content-length: (\d+)/i, headers),
         true <- byte_size(body) >= String.to_integer(n) do
      {headers, body}
    else
      _ ->
        {:ok, more} = :gen_tcp.recv(c, 0, 5_000)
        read(c, got <> more)
    end
  end
end
