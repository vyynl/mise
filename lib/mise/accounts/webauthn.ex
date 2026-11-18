defmodule Mise.Accounts.WebAuthn do
  @moduledoc """
  Thin, testable wrapper around `wax_` for the two WebAuthn ceremonies.

  Everything cookie-bound (the challenge) is owned by the controller/session;
  this module only generates challenges and verifies responses. That keeps the
  cryptographic boundary in one place and lets context tests exercise the
  storage side with synthetic verified credentials.
  """

  alias Mise.Accounts.{Passkey, User}

  @doc "Creates a registration challenge to be stored in the session."
  def new_registration_challenge do
    Wax.new_registration_challenge(
      attestation: "none",
      user_verification: user_verification()
    )
  end

  @doc """
  Creates an authentication challenge.

  Passing `[]` requests discoverable credentials: the authenticator selects the
  account and returns a `userHandle`, which the caller resolves back to a user.
  """
  def new_authentication_challenge(allow_credentials \\ []) do
    Wax.new_authentication_challenge(
      allow_credentials: allow_credentials,
      user_verification: user_verification()
    )
  end

  @doc """
  Verifies a registration attestation.

  Returns the credential material to persist. `transports` is supplied by the
  browser (`response.getTransports()`) and is not part of the attestation.
  """
  def verify_registration(attestation_object, client_data_json, challenge) do
    with {:ok, {auth_data, _attestation}} <-
           safely(fn -> Wax.register(attestation_object, client_data_json, challenge) end) do
      %{attested_credential_data: icd} = auth_data

      {:ok,
       %{
         credential_id: icd.credential_id,
         public_key: icd.credential_public_key,
         aaguid: icd.aaguid,
         sign_count: auth_data.sign_count
       }}
    end
  end

  @doc """
  Verifies an authentication assertion.

  `credentials` must contain `{credential_id, cose_key}` for the user resolved
  from the assertion's `userHandle`.
  """
  def verify_authentication(
        credential_id,
        auth_data,
        signature,
        client_data_json,
        challenge,
        credentials
      ) do
    safely(fn ->
      Wax.authenticate(
        credential_id,
        auth_data,
        signature,
        client_data_json,
        challenge,
        credentials
      )
    end)
  end

  @doc "JSON-serializable `PublicKeyCredentialCreationOptions` for the browser."
  def registration_options(challenge, %User{} = user, existing_passkeys) do
    %{
      challenge: Base.url_encode64(challenge.bytes, padding: false),
      rp: %{id: challenge.rp_id, name: "Mise"},
      user: %{
        id: Base.url_encode64(user.webauthn_user_handle, padding: false),
        name: user.email,
        displayName: user.display_name
      },
      pubKeyCredParams: Enum.map([-7, -257, -8], &%{type: "public-key", alg: &1}),
      timeout: challenge.timeout * 1000,
      attestation: challenge.attestation,
      authenticatorSelection: %{
        residentKey: "required",
        requireResidentKey: true,
        userVerification: challenge.user_verification
      },
      excludeCredentials:
        Enum.map(existing_passkeys, fn passkey ->
          %{
            type: "public-key",
            id: Base.url_encode64(passkey.credential_id, padding: false),
            transports: Passkey.transport_list(passkey)
          }
        end)
    }
  end

  @doc "JSON-serializable `PublicKeyCredentialRequestOptions` for the browser."
  def authentication_options(challenge) do
    %{
      challenge: Base.url_encode64(challenge.bytes, padding: false),
      rpId: challenge.rp_id,
      timeout: challenge.timeout * 1000,
      userVerification: challenge.user_verification,
      allowCredentials: []
    }
  end

  defp user_verification do
    :mise
    |> Application.get_env(:auth, [])
    |> Keyword.get(:webauthn_user_verification, "required")
  end

  defp safely(fun) do
    fun.()
  rescue
    exception -> {:error, exception}
  catch
    kind, reason -> {:error, {kind, reason}}
  end
end
