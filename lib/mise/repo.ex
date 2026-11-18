defmodule Mise.Repo do
  use Ecto.Repo,
    otp_app: :mise,
    adapter: Ecto.Adapters.SQLite3
end
