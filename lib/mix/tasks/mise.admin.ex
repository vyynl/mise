defmodule Mix.Tasks.Mise.Admin do
  @shortdoc "Creates an administrator and prints a one-time setup link"

  @moduledoc """
  Creates an administrator account (or prints a fresh setup link for an
  existing one).

      mix mise.admin --email you@example.com --name "Your Name"

  Mise has no self-registration, so this task (or `MISE_ADMIN_EMAIL` during
  `mix ecto.setup`) is how the first account is provisioned. The printed link
  is single-use and expires after 24 hours.
  """

  use Mix.Task

  @impl true
  def run(args) do
    Mix.Task.run("app.start")

    {opts, _argv, invalid} =
      OptionParser.parse(args, strict: [email: :string, name: :string])

    if invalid != [] do
      Mix.raise("Unknown options: #{inspect(invalid)}")
    end

    email = opts[:email] || Mix.raise("--email is required")
    name = opts[:name] || "Administrator"

    alias Mise.Accounts

    user =
      case Accounts.get_user_by_email(email) do
        nil ->
          case Accounts.create_user(%{
                 email: email,
                 display_name: name,
                 role: "admin",
                 show_nutrition: false
               }) do
            {:ok, user} ->
              user

            {:error, changeset} ->
              Mix.raise("Could not create administrator: #{inspect(changeset.errors)}")
          end

        user ->
          user
      end

    {:ok, token} = Accounts.create_setup_token(user)

    Mix.shell().info("""
    Administrator: #{user.email}
    One-time setup link (expires in 24 hours):
        #{MiseWeb.Endpoint.url()}/setup/#{token}
    """)
  end
end
