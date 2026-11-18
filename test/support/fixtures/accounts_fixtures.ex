defmodule Mise.AccountsFixtures do
  @moduledoc "Test fixtures for accounts, passkeys and factors."

  alias Mise.Accounts

  def user_fixture(attrs \\ %{}) do
    unique = System.unique_integer([:positive])

    attrs =
      Map.merge(
        %{
          email: "user#{unique}@example.com",
          display_name: "User #{unique}",
          role: "member",
          show_nutrition: false
        },
        attrs
      )

    {:ok, user} = Accounts.create_user(attrs)
    user
  end

  def admin_fixture(attrs \\ %{}) do
    user_fixture(Map.merge(%{role: "admin"}, attrs))
  end

  def session_token_fixture(user) do
    {:ok, token} = Accounts.create_session_token(user)
    token
  end

  def setup_token_fixture(user) do
    {:ok, token} = Accounts.create_setup_token(user)
    token
  end

  @doc "Enrols TOTP and returns `{user, secret}`."
  def totp_fixture(user) do
    {:ok, enrollment} = Accounts.start_totp_enrollment(user)
    {:ok, user} = Accounts.confirm_totp(enrollment.user, totp_code(enrollment.secret))
    {user, enrollment.secret}
  end

  def totp_code(secret), do: NimbleTOTP.verification_code(secret)

  def passkey_fixture(user, attrs \\ %{}) do
    attrs = Map.new(attrs)

    cose_key = %{
      -1 => 1,
      1 => 2,
      3 => -7,
      -2 => :crypto.strong_rand_bytes(32),
      -3 => :crypto.strong_rand_bytes(32)
    }

    attrs =
      Map.merge(
        %{
          credential_id: :crypto.strong_rand_bytes(16),
          public_key: cose_key,
          aaguid: <<0::128>>,
          sign_count: 0,
          transports: ["internal"],
          name: "Test passkey"
        },
        attrs
      )

    {:ok, passkey} = Accounts.add_passkey(user, attrs)
    passkey
  end
end
