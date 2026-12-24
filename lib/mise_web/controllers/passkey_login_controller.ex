defmodule MiseWeb.PasskeyLoginController do
  @moduledoc """
  Discoverable-credential WebAuthn sign-in.

  The authenticator returns an opaque `userHandle`, which resolves to a user
  without an email prompt. Credentials are then verified with `wax_` and the
  sign counter is checked before a session is issued.
  """

  use MiseWeb, :controller

  require Logger

  alias Mise.Accounts
  alias Mise.Accounts.{Passkey, User, WebAuthn}
  alias MiseWeb.UserAuth
  alias MiseWeb.WebAuthnPayload

  def options(conn, _params) do
    challenge = WebAuthn.new_authentication_challenge()

    conn
    |> put_session(:webauthn_login_challenge, challenge)
    |> json(%{publicKey: WebAuthn.authentication_options(challenge)})
  end

  def login(conn, params) do
    challenge = get_session(conn, :webauthn_login_challenge)
    conn = delete_session(conn, :webauthn_login_challenge)

    with %Wax.Challenge{} = challenge <- challenge,
         {:ok, user_handle} <- WebAuthnPayload.decode(params, ["userHandle"]),
         %User{} = user <- Accounts.get_user_by_webauthn_handle(user_handle),
         {:ok, credential_id} <- WebAuthnPayload.decode(params, ["rawId"]),
         %Passkey{} = passkey <- Accounts.get_passkey_by_credential_id(credential_id),
         true <- passkey.user_id == user.id,
         {:ok, auth_data} <- WebAuthnPayload.decode(params, ["response", "authenticatorData"]),
         {:ok, signature} <- WebAuthnPayload.decode(params, ["response", "signature"]),
         {:ok, client_data_json} <-
           WebAuthnPayload.decode(params, ["response", "clientDataJSON"]),
         {:ok, verified} <-
           WebAuthn.verify_authentication(
             credential_id,
             auth_data,
             signature,
             client_data_json,
             challenge,
             Accounts.credential_pairs(user)
           ),
         {:ok, _passkey} <- Accounts.record_passkey_use(passkey, verified.sign_count) do
      conn
      |> UserAuth.log_in(user)
      |> json(%{redirect: "/"})
    else
      error ->
        Logger.warning("Passkey sign-in rejected: #{inspect(error)}")

        conn
        |> put_status(401)
        |> json(%{error: "Passkey sign-in failed. Try again or use an authenticator code."})
    end
  end
end
