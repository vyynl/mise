defmodule Mise.RateLimiter do
  @moduledoc """
  Fixed-window, in-memory rate limiter.

  Deliberately small: a single household does not need Redis, and refusing a
  request when the ETS table is unavailable would be worse than allowing it.
  The public recipe surface, the authentication endpoints and the chat turn
  budget all use this.
  """

  use GenServer

  @table __MODULE__
  @sweep_interval :timer.minutes(1)

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  Counts a hit for `key`. Returns `:ok` while under `limit` in the current
  window, otherwise `{:error, :rate_limited}`.
  """
  def hit(key, limit, window_ms) when is_integer(limit) and limit > 0 do
    bucket = div(System.monotonic_time(:millisecond), window_ms)
    counter_key = {key, bucket}

    try do
      count = :ets.update_counter(@table, counter_key, {2, 1}, {counter_key, 0})
      if count <= limit, do: :ok, else: {:error, :rate_limited}
    catch
      :error, :badarg -> :ok
    end
  end

  @impl true
  def init(_opts) do
    :ets.new(@table, [:set, :public, :named_table, read_concurrency: true])
    schedule_sweep()
    {:ok, %{}}
  end

  @impl true
  def handle_info(:sweep, state) do
    current_bucket = div(System.monotonic_time(:millisecond), 60_000)

    :ets.select_delete(@table, [
      {{{:"$1", :"$2"}, :_}, [{:<, :"$2", current_bucket - 2}], [true]}
    ])

    schedule_sweep()
    {:noreply, state}
  end

  defp schedule_sweep, do: Process.send_after(self(), :sweep, @sweep_interval)
end
