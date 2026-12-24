defmodule Mise.Accounts do
  @moduledoc """
  Household accounts and authentication.

  This is the only context allowed to write `users`, `passkeys`, `identities`
  and `user_tokens`. Other contexts read the authenticated user through their
  assigns/plugs; they never query these tables directly.

  ## Authentication model

    * **Passkey (WebAuthn, discoverable)**: primary factor. The authenticator
      returns a `userHandle`, resolved back to a user without an email prompt.
    * **TOTP**: alternate second factor for OAuth logins and recovery-grade
      login (`email + code`). Replay is blocked by storing the last used step.
    * **OAuth (GitHub/Google)**: linked identities only. An unknown identity is
      rejected: there is no self-registration.

  TOTP secrets are stored as raw bytes in the database. They are never rendered
  outside the enrolment screen, and the raw secret only leaves the server once,
  inside the `otpauth://` URI.
  """

  import Ecto.Query

  alias Mise.Accounts.{Identity, Passkey, User, UserToken}
  alias Mise.Repo

  @default_session_ttl_days 60
  @default_setup_ttl_hours 24

  # ---------------------------------------------------------------------------
  # Users
  # ---------------------------------------------------------------------------

  def list_users do
    Repo.all(from u in User, order_by: [asc: u.display_name])
  end

  def get_user(id) when is_integer(id), do: Repo.get(User, id)
  def get_user(_), do: nil

  def get_user!(id), do: Repo.get!(User, id)

  def get_user_by_email(email) when is_binary(email) do
    Repo.get_by(User, email: normalize_email(email))
  end

  def get_user_by_email(_), do: nil

  @doc """
  Provisions a user. Admin-only at the call site (`MiseWeb.AdminLive.Users`).
  """
  def create_user(attrs) do
    %User{webauthn_user_handle: :crypto.strong_rand_bytes(32)}
    |> User.admin_changeset(attrs)
    |> Repo.insert()
  end

  def update_user_profile(%User{} = user, attrs) do
    user |> User.profile_changeset(attrs) |> Repo.update()
  end

  def update_user_admin(%User{} = user, attrs) do
    user |> User.admin_changeset(attrs) |> Repo.update()
  end

  def admin?(%User{role: :admin}), do: true
  def admin?(_), do: false

  def totp_enabled?(%User{totp_confirmed_at: %DateTime{}}), do: true
  def totp_enabled?(_), do: false

  def mark_setup_completed(%User{} = user) do
    user |> User.mark_setup_completed_changeset() |> Repo.update()
  end

  # ---------------------------------------------------------------------------
  # Session tokens
  # ---------------------------------------------------------------------------

  @doc "Issues a session token. The raw value goes in the signed session cookie."
  def create_session_token(%User{} = user) do
    insert_token(user, :session, ttl_seconds(:session_ttl_days, @default_session_ttl_days))
  end

  @doc """
  Resolves a session token to a user, or `nil` when expired/revoked/unknown.
  """
  def get_user_by_session_token(raw) when is_binary(raw) do
    case fetch_token_user_id(raw, :session) do
      {:ok, user_id} -> get_user(user_id)
      :error -> nil
    end
  end

  def get_user_by_session_token(_), do: nil

  def delete_session_token(raw) when is_binary(raw) do
    Repo.delete_all(
      from t in UserToken,
        where: t.token_hash == ^hash_token(raw) and t.context == :session
    )
  end

  def delete_session_token(_), do: :ok

  # ---------------------------------------------------------------------------
  # Account setup (one-time, admin-issued)
  # ---------------------------------------------------------------------------

  @doc """
  Creates a single-use setup token. The raw token is returned exactly once and
  must be handed to the user out of band.
  """
  def create_setup_token(%User{} = user) do
    insert_token(user, :setup, ttl_seconds(:setup_ttl_hours, @default_setup_ttl_hours))
  end

  @doc """
  Consumes a setup token and returns its user. The token is deleted atomically,
  so a replayed setup link fails.
  """
  def consume_setup_token(raw) when is_binary(raw) do
    token_hash = hash_token(raw)
    now = utc_now()

    Repo.transaction(fn ->
      query =
        from t in UserToken,
          where:
            t.token_hash == ^token_hash and t.context == :setup and
              t.expires_at > ^now,
          preload: [:user]

      case Repo.one(query) do
        nil ->
          Repo.rollback(:invalid_setup_token)

        token ->
          Repo.delete!(token)
          token.user
      end
    end)
  end

  def consume_setup_token(_), do: {:error, :invalid_setup_token}

  # ---------------------------------------------------------------------------
  # OAuth identities
  # ---------------------------------------------------------------------------

  def get_user_by_identity(provider, provider_uid) do
    query =
      from i in Identity,
        where: i.provider == ^provider and i.provider_uid == ^provider_uid,
        join: u in assoc(i, :user),
        select: u

    Repo.one(query)
  end

  def list_identities(%User{id: id}) do
    Repo.all(from i in Identity, where: i.user_id == ^id, order_by: [asc: i.provider])
  end

  def link_identity(%User{} = user, attrs) do
    %Identity{user_id: user.id}
    |> Identity.changeset(attrs)
    |> Repo.insert()
  end

  def delete_identity(%User{id: user_id}, id) do
    Repo.delete_all(from i in Identity, where: i.id == ^id and i.user_id == ^user_id)
  end

  # ---------------------------------------------------------------------------
  # Passkeys
  # ---------------------------------------------------------------------------

  def list_passkeys(%User{id: user_id}) do
    Repo.all(
      from p in Passkey,
        where: p.user_id == ^user_id,
        order_by: [desc: p.last_used_at, desc: p.inserted_at]
    )
  end

  def get_passkey(id) when is_integer(id), do: Repo.get(Passkey, id)

  def get_passkey_by_credential_id(credential_id) when is_binary(credential_id) do
    Repo.get_by(Passkey, credential_id: credential_id)
  end

  @doc "Resolves the opaque WebAuthn user handle to a user (discoverable login)."
  def get_user_by_webauthn_handle(handle) when is_binary(handle) do
    Repo.get_by(User, webauthn_user_handle: handle)
  end

  @doc """
  Persists a verified credential. `public_key` may be the COSE key map returned
  by `wax_`; it is serialized before insert.
  """
  def add_passkey(%User{} = user, attrs) do
    attrs =
      attrs
      |> Map.take([:credential_id, :public_key, :aaguid, :sign_count, :transports, :name])
      |> serialize_public_key()
      |> serialize_transports()

    %Passkey{user_id: user.id}
    |> Passkey.changeset(attrs)
    |> Repo.insert()
  end

  @doc "Returns `{credential_id, cose_key}` pairs for `wax_` authentication."
  def credential_pairs(%User{} = user) do
    user
    |> list_passkeys()
    |> Enum.map(fn passkey ->
      {passkey.credential_id, :erlang.binary_to_term(passkey.public_key, [:safe])}
    end)
  end

  @doc """
  Records a successful assertion. A sign counter that goes backwards is treated
  as a possible cloned authenticator and refuses the login.
  """
  def record_passkey_use(%Passkey{} = passkey, sign_count)
      when is_integer(sign_count) and sign_count >= passkey.sign_count do
    passkey
    |> Ecto.Changeset.change(sign_count: sign_count, last_used_at: utc_now())
    |> Repo.update()
  end

  def record_passkey_use(%Passkey{}, _sign_count), do: {:error, :counter_regression}

  def delete_passkey(%User{id: user_id}, id) do
    {count, _} = Repo.delete_all(from p in Passkey, where: p.id == ^id and p.user_id == ^user_id)
    if count == 1, do: :ok, else: {:error, :not_found}
  end

  # ---------------------------------------------------------------------------
  # TOTP
  # ---------------------------------------------------------------------------

  @doc """
  Starts (or restarts) TOTP enrolment. The pending secret is stored but not
  confirmed until the user proves possession with a valid code.
  """
  def start_totp_enrollment(%User{} = user) do
    secret = NimbleTOTP.secret()

    result =
      user
      |> User.totp_changeset(%{totp_secret: secret, totp_confirmed_at: nil, totp_last_step: 0})
      |> Repo.update()

    case result do
      {:ok, updated} ->
        uri = NimbleTOTP.otpauth_uri("Mise:#{updated.email}", secret, issuer: "Mise")
        {:ok, %{user: updated, secret: secret, uri: uri, qr_svg: qr_svg(uri)}}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  def confirm_totp(%User{} = user, code) when is_binary(code) do
    cond do
      is_nil(user.totp_secret) ->
        {:error, :no_pending_secret}

      not valid_totp?(user.totp_secret, code) ->
        {:error, :invalid_code}

      true ->
        user
        |> User.totp_changeset(%{
          totp_confirmed_at: utc_now(),
          # Allow the enrolment code to be used for one immediate sign-in.
          totp_last_step: current_totp_step() - 1
        })
        |> Repo.update()
    end
  end

  def confirm_totp(%User{}, _code), do: {:error, :invalid_code}

  @doc "Verifies a TOTP login code, rejecting replay of an already-used step."
  def verify_totp(%User{} = user, code) when is_binary(code) do
    step = current_totp_step()

    cond do
      not totp_enabled?(user) ->
        {:error, :not_enrolled}

      step <= user.totp_last_step ->
        {:error, :replayed_code}

      not valid_totp?(user.totp_secret, code) ->
        {:error, :invalid_code}

      true ->
        claim_totp_step(user, step)
    end
  end

  def verify_totp(%User{}, _code), do: {:error, :invalid_code}

  def disable_totp(%User{} = user) do
    user
    |> User.totp_changeset(%{totp_secret: nil, totp_confirmed_at: nil, totp_last_step: 0})
    |> Repo.update()
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp insert_token(%User{} = user, context, ttl_seconds) do
    raw = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    changeset =
      UserToken.changeset(%UserToken{}, %{
        user_id: user.id,
        token_hash: hash_token(raw),
        context: context,
        expires_at: DateTime.add(utc_now(), ttl_seconds, :second)
      })

    case Repo.insert(changeset) do
      {:ok, _token} -> {:ok, raw}
      {:error, changeset} -> {:error, changeset}
    end
  end

  defp fetch_token_user_id(raw, context) do
    now = utc_now()

    query =
      from t in UserToken,
        where:
          t.token_hash == ^hash_token(raw) and t.context == ^context and
            t.expires_at > ^now,
        select: t.user_id

    case Repo.one(query) do
      nil -> :error
      user_id -> {:ok, user_id}
    end
  end

  defp hash_token(raw), do: :crypto.hash(:sha256, raw)

  defp normalize_email(email), do: email |> String.trim() |> String.downcase()

  defp ttl_seconds(:session_ttl_days, default) do
    auth_config(:session_ttl_days, default) * 24 * 60 * 60
  end

  defp ttl_seconds(:setup_ttl_hours, default) do
    auth_config(:setup_ttl_hours, default) * 60 * 60
  end

  defp auth_config(key, default) do
    :mise |> Application.get_env(:auth, []) |> Keyword.get(key, default)
  end

  defp valid_totp?(secret, code) do
    NimbleTOTP.valid?(secret, code) or
      NimbleTOTP.valid?(secret, code, time: System.os_time(:second) - 30)
  end

  defp current_totp_step, do: div(System.os_time(:second), 30)

  # Claiming the step is a single conditional UPDATE so two concurrent logins
  # with the same code cannot both succeed.
  defp claim_totp_step(%User{} = user, step) do
    {count, _} =
      Repo.update_all(
        from(u in User, where: u.id == ^user.id and u.totp_last_step < ^step),
        set: [totp_last_step: step]
      )

    if count == 1, do: {:ok, %{user | totp_last_step: step}}, else: {:error, :replayed_code}
  end

  defp qr_svg(uri) do
    uri |> EQRCode.encode() |> EQRCode.SVG.svg(width: 200, class: "qr-code")
  end

  defp serialize_public_key(%{public_key: public_key} = attrs) when is_map(public_key) do
    Map.put(attrs, :public_key, :erlang.term_to_binary(public_key))
  end

  defp serialize_public_key(attrs), do: attrs

  defp serialize_transports(%{transports: transports} = attrs) when is_list(transports) do
    allowed = ["usb", "nfc", "ble", "internal", "hybrid", "smart-card"]

    Map.put(
      attrs,
      :transports,
      transports |> Enum.filter(&(&1 in allowed)) |> Enum.uniq() |> Enum.join(",")
    )
  end

  defp serialize_transports(attrs), do: attrs

  defp utc_now, do: DateTime.utc_now() |> DateTime.truncate(:second)
end
