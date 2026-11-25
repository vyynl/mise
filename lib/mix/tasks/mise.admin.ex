defmodule Mix.Tasks.Mise.Admin do
  @shortdoc "Creates an administrator and prints a one-time setup link"

  @moduledoc """
  Creates an administrator account (or prints a fresh setup link for an
  existing one).

      mix mise.admin --email you@example.com --name "Your Name"

  Mise has no self-registration, so this task (or `MISE_ADMIN_EMAIL` during
  `mix ecto.setup`) is how the first account is provisioned. The printed link
  is single-use and expires after 24 hours. In a container release use
  `bin/create-admin` instead.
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

    case Mise.Admin.provision(email, name) do
      {:ok, %{user: user, url: url}} ->
        Mix.shell().info("""
        Administrator: #{user.email}
        One-time setup link (expires in 24 hours):
            #{url}
        """)

      {:error, :email_required} ->
        Mix.raise("--email is required")

      {:error, %Ecto.Changeset{} = changeset} ->
        Mix.raise("Could not create administrator: #{inspect(changeset.errors)}")
    end
  end
end
