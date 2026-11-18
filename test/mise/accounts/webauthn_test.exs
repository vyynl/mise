defmodule Mise.Accounts.WebAuthnTest do
  use Mise.DataCase, async: false

  import Mise.AccountsFixtures

  alias Mise.Accounts.WebAuthn

  test "registration options describe a discoverable credential" do
    user = user_fixture()
    existing = passkey_fixture(user)
    challenge = WebAuthn.new_registration_challenge()

    options = WebAuthn.registration_options(challenge, user, [existing])

    assert {:ok, challenge_bytes} = Base.url_decode64(options.challenge, padding: false)
    assert challenge_bytes == challenge.bytes
    assert options.rp.id == challenge.rp_id
    assert {:ok, handle} = Base.url_decode64(options.user.id, padding: false)
    assert handle == user.webauthn_user_handle
    assert options.authenticatorSelection.residentKey == "required"
    assert options.authenticatorSelection.userVerification in ["preferred", "required"]
    assert Enum.any?(options.pubKeyCredParams, &(&1.alg == -7))
    assert [excluded] = options.excludeCredentials
    assert excluded.transports == ["internal"]
  end

  test "authentication options ask for discoverable credentials" do
    challenge = WebAuthn.new_authentication_challenge()

    options = WebAuthn.authentication_options(challenge)

    assert options.allowCredentials == []
    assert options.rpId == challenge.rp_id
    assert options.userVerification in ["preferred", "required"]
    assert {:ok, challenge_bytes} = Base.url_decode64(options.challenge, padding: false)
    assert challenge_bytes == challenge.bytes
  end

  test "malformed attestations are rejected without raising" do
    challenge = WebAuthn.new_registration_challenge()

    assert {:error, _reason} =
             WebAuthn.verify_registration("not-cbor", "not-json", challenge)
  end

  test "malformed assertions are rejected without raising" do
    challenge = WebAuthn.new_authentication_challenge()

    assert {:error, _reason} =
             WebAuthn.verify_authentication(
               <<1, 2, 3>>,
               <<4, 5, 6>>,
               <<7, 8, 9>>,
               "not-json",
               challenge,
               []
             )
  end
end
