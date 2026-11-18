alias Mise.Accounts

# Purchase-unit defaults (onion → each, cabbage → head, herbs → bunch) make the
# planner's waste math usable before every ingredient is reviewed.
seeded = Mise.Ingredients.seed_defaults()

if seeded > 0 do
  IO.puts("Seeded or enriched #{seeded} ingredient purchase units.")
end

# Bootstrap the first administrator from the environment. There is no
# self-registration, so this is the only way in on a fresh volume:
#
#     MISE_ADMIN_EMAIL=you@example.com MISE_ADMIN_NAME="Your Name" mix ecto.setup
#
# The printed setup link is single-use and expires in 24 hours.
case System.get_env("MISE_ADMIN_EMAIL") do
  nil ->
    IO.puts("""
    No MISE_ADMIN_EMAIL set; skipped admin bootstrap.
    Set it and rerun `mix run priv/repo/seeds.exs`, or create an admin with:
        mix mise.admin --email you@example.com --name "Your Name"
    """)

  email ->
    name = System.get_env("MISE_ADMIN_NAME") || "Administrator"

    case Accounts.get_user_by_email(email) do
      nil ->
        case Accounts.create_user(%{
               email: email,
               display_name: name,
               role: "admin",
               show_nutrition: false
             }) do
          {:ok, user} ->
            {:ok, token} = Accounts.create_setup_token(user)

            IO.puts("""
            Created administrator #{user.email}.
            One-time setup link (expires in 24 hours):
                #{MiseWeb.Endpoint.url()}/setup/#{token}
            """)

          {:error, changeset} ->
            IO.puts("Could not create administrator: #{inspect(changeset.errors)}")
        end

      user ->
        IO.puts("Administrator #{user.email} already exists; nothing to do.")
    end
end
