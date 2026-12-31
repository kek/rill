defmodule Slussen.Interaction do
  @moduledoc """
  What takes more than one step, such as sweeping out a new window, written as the
  sequence it is:

      def swap do
        a = perform({:pick_window, []})
        b = perform({:pick_window, [a]})
        ...

  A program asks for one thing at a time with `perform`, and `Slussen.Policy` does it or
  waits for the user. The program sees no clicks or keys, and does not find out if the
  user gives up: then it just never goes on.

  | Request | Answer |
  |---|---|
  | `{:pick_window, marked}` | the window that is clicked on; those in `marked` stand out |
  | `:sweep` | the rectangle that is swept out, or `nil` for one too small |
  | `{:rect, id}` | where a window is, or `nil` if it is gone |
  | `:desktop` | see `Slussen.Policy.desktop/1` |
  | `{:plan, steps}` | `:ok` or `{:error, reason}`, see `Slussen.Policy.plan/2` |
  | `{:act, action, id}` | `:ok`; does what a key or the menu can do to a window |
  | `{:terminal, rect}` | `:ok`; opens a terminal, there if `rect` is not `nil` |

  A program waits as its name and the answers it has got so far. To go on it is run from
  the start with those, until it asks for something new. So what waits is plain data, and
  a program must do the same thing each time it gets the same answers.
  """

  @answers {__MODULE__, :answers}

  # What each program may ask for. Anything else ends in an error, before it is done.
  @may %{
    new: [:sweep, :terminal],
    swap: [:pick_window, :rect, :plan],
    on_window: [:pick_window, :act]
  }

  ## The programs

  def new do
    rect = perform(:sweep)
    perform({:terminal, rect})
  end

  def swap do
    a = perform({:pick_window, []})
    b = perform({:pick_window, [a]})
    {at_a, at_b} = {perform({:rect, a}), perform({:rect, b})}
    # Refused as a whole if one of them has been closed meanwhile.
    perform({:plan, [{:place, a, at_b}, {:place, b, at_a}]})
  end

  def on_window(action) do
    id = perform({:pick_window, []})
    perform({:act, action, id})
  end

  ## Running them

  @doc "What `{name, arguments}` asks for after these answers: `{:ask, request}` or `:done`."
  def next({name, args}, answers) do
    may = Map.fetch!(@may, name)
    Process.put(@answers, answers)

    try do
      apply(__MODULE__, name, args)
      :done
    catch
      {@answers, request} ->
        kind = if is_tuple(request), do: elem(request, 0), else: request
        kind in may || raise "#{name} may not ask for #{inspect(request)}"
        {:ask, request}
    after
      Process.delete(@answers)
    end
  end

  @doc "Changes when the programs do. Answers to an old one may not suit the new."
  def version, do: __MODULE__.module_info(:md5)

  defp perform(request) do
    case Process.get(@answers) do
      [answer | rest] ->
        Process.put(@answers, rest)
        answer

      [] ->
        throw({@answers, request})
    end
  end
end
