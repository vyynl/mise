defmodule MiseWeb.PasskeyController do
  @moduledoc """
  WebAuthn registration for the signed-in user.

  The challenge is stored in the signed session between the options and
  verification steps, and deleted afterwards whether verification succeeds or
  fails.
  """

  use MiseWeb, :controller

  require Logger

  alias Mise.Accounts
  alias Mise.Accounts.WebAuthn
  alias MiseWeb.WebAuthnPayload

  def options(conn, _params) do
    user = conn.assigns.current_user
    challenge = WebAuthn.new_registration_challenge()

    conn
    |> put_session(:webauthn_registration_challenge, challenge)
    |> json(%{
      publicKey: WebAuthn.registration_options(challenge, user, Accounts.list_passkeys(user))
    })
  end

  def register(conn, params) do
    user = conn.assigns.current_user
    challenge = get_session(conn, :webauthn_registration_challenge)
    conn = delete_session(conn, :webauthn_registration_challenge)

    with %Wax.Challenge{} = challenge <- challenge,
         {:ok, attestation_object} <-
           WebAuthnPayload.decode(params, ["response", "attestationObject"]),
         {:ok, client_data_json} <-
           WebAuthnPayload.decode(params, ["response", "clientDataJSON"]),
         {:ok, credential} <-
           WebAuthn.verify_registration(attestation_object, client_data_json, challenge),
         {:ok, _passkey} <-
           Accounts.add_passkey(
             user,
             Map.merge(credential, %{
               transports: WebAuthnPayload.transports(params),
               name: WebAuthnPayload.passkey_name(params)
             })
           ) do
      {:ok, _user} = Accounts.mark_setup_completed(user)
      json(conn, %{ok: true, redirect: ~p"/settings/security"})
    else
      error ->
        Logger.warning("Passkey registration rejected: #{inspect(error)}")

        conn
        |> put_status(422)
        |> json(%{error: "Passkey registration failed. Please try again."})
    end
  end
end
