defmodule Mise.AccountsTest do
  use Mise.DataCase, async: false

  import Mise.AccountsFixtures

  alias Mise.Accounts
  alias Mise.Accounts.{User, UserToken}

  describe "users" do
    test "provisions a member by default and normalizes the email" do
      assert {:ok, user} =
               Accounts.create_user(%{email: "  Ada@Example.COM ", display_name: "Ada"})

      assert user.email == "ada@example.com"
      assert user.role == :member
      refute user.show_nutrition
      assert byte_size(user.webauthn_user_handle) == 32
    end

    test "rejects duplicate emails case-insensitively" do
      _existing = user_fixture(%{email: "dup@example.com"})

      assert {:error, changeset} =
               Accounts.create_user(%{email: "DUP@example.com", display_name: "Dup"})

      assert errors_on(changeset).email
    end

    test "rejects invalid roles and emails" do
      assert {:error, changeset} =
               Accounts.create_user(%{email: "not-an-email", display_name: "X", role: "member"})

      assert errors_on(changeset).email

      assert {:error, changeset} =
               Accounts.create_user(%{
                 email: "ok@example.com",
                 display_name: "X",
                 role: "superuser"
               })

      assert errors_on(changeset).role
    end

    test "admin? only accepts the admin role" do
      assert Accounts.admin?(admin_fixture())
      refute Accounts.admin?(user_fixture())
      refute Accounts.admin?(nil)
    end

    test "profile updates cannot change role or email" do
      user = user_fixture()

      assert {:ok, updated} =
               Accounts.update_user_profile(user, %{
                 display_name: "New Name",
                 show_nutrition: true,
                 role: "admin",
                 email: "hijack@example.com"
               })

      assert updated.display_name == "New Name"
      assert updated.show_nutrition
      assert updated.role == :member
      assert updated.email == user.email
    end
  end

  describe "session tokens" do
    test "round-trips a session token to its user" do
      user = user_fixture()
      {:ok, token} = Accounts.create_session_token(user)

      assert %User{id: id} = Accounts.get_user_by_session_token(token)
      assert id == user.id
    end

    test "rejects unknown and expired tokens" do
      user = user_fixture()
      {:ok, token} = Accounts.create_session_token(user)

      refute Accounts.get_user_by_session_token("nonsense")

      past = DateTime.add(DateTime.utc_now(), -1, :day) |> DateTime.truncate(:second)

      Repo.update_all(
        from(t in UserToken, where: t.user_id == ^user.id),
        set: [expires_at: past]
      )

      refute Accounts.get_user_by_session_token(token)
    end

    test "deleting a session token revokes it" do
      user = user_fixture()
      {:ok, token} = Accounts.create_session_token(user)

      assert Accounts.get_user_by_session_token(token)
      assert {1, _} = Accounts.delete_session_token(token)
      refute Accounts.get_user_by_session_token(token)
    end
  end

  describe "setup tokens" do
    test "are single use" do
      user = user_fixture()
      token = setup_token_fixture(user)

      assert {:ok, %User{id: id}} = Accounts.consume_setup_token(token)
      assert id == user.id
      assert {:error, :invalid_setup_token} = Accounts.consume_setup_token(token)
    end

    test "reject expired links" do
      user = user_fixture()
      token = setup_token_fixture(user)

      Repo.update_all(from(t in UserToken, where: t.user_id == ^user.id),
        set: [expires_at: DateTime.add(DateTime.utc_now(), -1, :hour)]
      )

      assert {:error, :invalid_setup_token} = Accounts.consume_setup_token(token)
    end
  end

  describe "passkeys" do
    test "stores credentials and exposes the COSE key to wax" do
      user = user_fixture()
      passkey = passkey_fixture(user, name: "YubiKey")

      assert [stored] = Accounts.list_passkeys(user)
      assert stored.id == passkey.id
      assert stored.name == "YubiKey"

      assert [{credential_id, cose_key}] = Accounts.credential_pairs(user)
      assert credential_id == passkey.credential_id
      assert is_map(cose_key)
    end

    test "rejects a credential id already registered" do
      user = user_fixture()
      passkey = passkey_fixture(user)

      assert {:error, changeset} =
               Accounts.add_passkey(user, %{
                 credential_id: passkey.credential_id,
                 public_key: %{-1 => 1, 1 => 2, 3 => -7},
                 sign_count: 0
               })

      assert errors_on(changeset).credential_id
    end

    test "tracks the sign counter and rejects regressions" do
      user = user_fixture()
      passkey = passkey_fixture(user)

      assert {:ok, updated} = Accounts.record_passkey_use(passkey, 3)
      assert updated.sign_count == 3
      assert updated.last_used_at

      assert {:error, :counter_regression} = Accounts.record_passkey_use(updated, 2)
    end

    test "resolves users by WebAuthn handle and deletes only owned passkeys" do
      user = user_fixture()
      other = user_fixture()
      passkey = passkey_fixture(user)

      assert %User{id: id} = Accounts.get_user_by_webauthn_handle(user.webauthn_user_handle)
      assert id == user.id

      assert {:error, :not_found} = Accounts.delete_passkey(other, passkey.id)
      assert Accounts.delete_passkey(user, passkey.id) == :ok
      assert Accounts.list_passkeys(user) == []
    end
  end

  describe "TOTP" do
    test "enrolment confirms and allows a single use per step" do
      user = user_fixture()
      {:ok, enrollment} = Accounts.start_totp_enrollment(user)
      refute Accounts.totp_enabled?(enrollment.user)

      code = totp_code(enrollment.secret)
      assert {:ok, confirmed} = Accounts.confirm_totp(enrollment.user, code)
      assert Accounts.totp_enabled?(confirmed)

      assert {:ok, verified} = Accounts.verify_totp(confirmed, code)
      assert {:error, :replayed_code} = Accounts.verify_totp(verified, code)
    end

    test "rejects invalid codes and unenrolled users" do
      user = user_fixture()
      assert {:error, :not_enrolled} = Accounts.verify_totp(user, "123456")

      {:ok, enrollment} = Accounts.start_totp_enrollment(user)
      assert {:error, :invalid_code} = Accounts.confirm_totp(enrollment.user, "000000")
    end

    test "can be disabled" do
      user = user_fixture()
      {user, _secret} = totp_fixture(user)

      assert {:ok, user} = Accounts.disable_totp(user)
      refute Accounts.totp_enabled?(user)
    end
  end

  describe "identities" do
    test "links an identity and resolves it back to the user" do
      user = user_fixture()

      assert {:ok, identity} =
               Accounts.link_identity(user, %{
                 provider: :github,
                 provider_uid: "42",
                 email: "ada@github.example"
               })

      assert %User{id: id} = Accounts.get_user_by_identity(:github, "42")
      assert id == user.id
      assert [%{id: identity_id}] = Accounts.list_identities(user)
      assert identity_id == identity.id

      refute Accounts.get_user_by_identity(:google, "42")
    end

    test "refuses duplicate provider identities" do
      user = user_fixture()
      other = user_fixture()

      assert {:ok, _} =
               Accounts.link_identity(user, %{provider: :google, provider_uid: "abc"})

      assert {:error, changeset} =
               Accounts.link_identity(other, %{provider: :google, provider_uid: "abc"})

      assert errors_on(changeset).provider
    end

    test "an unknown identity never creates a user" do
      assert Accounts.get_user_by_identity(:github, "never-provisioned") == nil
    end
  end
end
