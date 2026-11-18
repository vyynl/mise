defmodule MiseWeb.SecurityLive do
  @moduledoc """
  Self-service security settings: passkeys, TOTP, connected OAuth identities,
  and profile preferences (`display_name`, `show_nutrition`).

  Every event re-authorizes against a freshly loaded user and the affected
  record; removing the last authentication factor is refused to avoid lockout.
  """

  use MiseWeb, :live_view

  alias Mise.Accounts

  on_mount {MiseWeb.Auth, :require_authenticated}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Security")
     |> assign(:qr_svg, nil)
     |> assign(:totp_secret, nil)
     |> assign(:totp_uri, nil)
     |> assign_oauth_providers()
     |> load_security()}
  end

  @impl true
  def handle_event("start_totp", _params, socket) do
    with {:ok, user} <- authorize(socket),
         {:ok, enrollment} <- Accounts.start_totp_enrollment(user) do
      {:noreply,
       socket
       |> assign(:current_user, enrollment.user)
       |> assign(:qr_svg, enrollment.qr_svg)
       |> assign(:totp_secret, enrollment.secret)
       |> assign(:totp_uri, enrollment.uri)
       |> assign(:totp_pending, true)
       |> put_flash(:info, "Scan the code with your authenticator, then confirm.")}
    else
      _ ->
        {:noreply, put_flash(socket, :error, "Could not start authenticator setup.")}
    end
  end

  def handle_event("confirm_totp", %{"code" => code}, socket) do
    with {:ok, user} <- authorize(socket),
         {:ok, _user} <- Accounts.confirm_totp(user, code) do
      {:noreply,
       socket
       |> assign(:qr_svg, nil)
       |> assign(:totp_secret, nil)
       |> assign(:totp_uri, nil)
       |> load_security()
       |> put_flash(:info, "Authenticator enabled.")}
    else
      _ ->
        {:noreply, put_flash(socket, :error, "That code was not valid. Try the current code.")}
    end
  end

  def handle_event("disable_totp", _params, socket) do
    with {:ok, user} <- authorize(socket),
         :ok <- ensure_other_factor(socket, user, :totp),
         {:ok, _user} <- Accounts.disable_totp(user) do
      {:noreply, socket |> load_security() |> put_flash(:info, "Authenticator disabled.")}
    else
      _ ->
        {:noreply,
         put_flash(socket, :error, "Add a passkey before disabling your authenticator.")}
    end
  end

  def handle_event("remove_passkey", %{"id" => id}, socket) do
    with {:ok, user} <- authorize(socket),
         :ok <- ensure_other_factor(socket, user, :passkey),
         :ok <- Accounts.delete_passkey(user, parse_id(id)) do
      {:noreply, socket |> load_security() |> put_flash(:info, "Passkey removed.")}
    else
      {:error, :last_factor} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Add another passkey or an authenticator before removing this one."
         )}

      _ ->
        {:noreply, put_flash(socket, :error, "Could not remove that passkey.")}
    end
  end

  def handle_event("update_profile", %{"user" => params}, socket) do
    with {:ok, user} <- authorize(socket),
         {:ok, updated} <-
           Accounts.update_user_profile(user, %{
             display_name: params["display_name"],
             show_nutrition: params["show_nutrition"] == "true"
           }) do
      Mise.Planning.broadcast_nutrition_change(updated.id)

      {:noreply,
       socket
       |> assign(:current_user, updated)
       |> put_flash(:info, "Profile updated.")}
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, put_flash(socket, :error, error_message(changeset))}

      _ ->
        {:noreply, put_flash(socket, :error, "Could not update your profile.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user}>
      <h1 class="text-2xl font-semibold">Security</h1>

      <section class="card border border-base-300 bg-base-100 p-6 space-y-4">
        <div class="flex items-center justify-between gap-4">
          <div>
            <h2 class="font-semibold">Passkeys</h2>
            <p class="text-sm opacity-70">
              Hardware keys and synced passkeys both work. Add more than one.
            </p>
          </div>
          <button
            type="button"
            class="btn btn-primary"
            data-webauthn="register"
            data-options-url={~p"/settings/passkeys/options"}
            data-verify-url={~p"/settings/passkeys"}
          >
            Add passkey
          </button>
        </div>
        <p data-webauthn-error hidden class="text-sm text-error"></p>

        <ul class="divide-y divide-base-200">
          <li :for={passkey <- @passkeys} class="flex items-center justify-between gap-4 py-3">
            <div>
              <p class="font-medium">{passkey.name || "Passkey"}</p>
              <p class="text-xs opacity-60">
                Added {Calendar.strftime(passkey.inserted_at, "%Y-%m-%d")} · last used {last_used(
                  passkey
                )}
              </p>
            </div>
            <button
              type="button"
              class="btn btn-ghost btn-sm text-error"
              phx-click="remove_passkey"
              phx-value-id={passkey.id}
              data-confirm="Remove this passkey?"
            >
              Remove
            </button>
          </li>
          <li :if={@passkeys == []} class="py-3 text-sm opacity-70">
            No passkeys yet. Add one before relying on this account.
          </li>
        </ul>
      </section>

      <section class="card border border-base-300 bg-base-100 p-6 space-y-4">
        <div class="flex items-center justify-between gap-4">
          <div>
            <h2 class="font-semibold">Authenticator app</h2>
            <p class="text-sm opacity-70">
              TOTP is the alternate second factor and recovery sign-in.
            </p>
          </div>
          <span class={["badge", @totp_enabled && "badge-success", !@totp_enabled && "badge-ghost"]}>
            {if @totp_enabled, do: "Enabled", else: "Not enabled"}
          </span>
        </div>

        <%= if @qr_svg do %>
          <div class="space-y-3">
            <div class="w-56 rounded-box bg-white p-3">
              {Phoenix.HTML.raw(@qr_svg)}
            </div>
            <p class="text-xs opacity-70">
              Can't scan? Enter this secret:
              <code class="font-mono">{Base.encode32(@totp_secret, padding: false)}</code>
            </p>
            <form id="confirm-totp-form" phx-submit="confirm_totp" class="flex items-end gap-2">
              <label class="form-control">
                <span class="label-text">6-digit code</span>
                <input
                  type="text"
                  name="code"
                  inputmode="numeric"
                  pattern="[0-9]{6}"
                  maxlength="6"
                  required
                  class="input input-bordered"
                />
              </label>
              <button type="submit" class="btn btn-primary">Confirm</button>
            </form>
          </div>
        <% else %>
          <button :if={!@totp_enabled} type="button" phx-click="start_totp" class="btn btn-outline">
            Enable authenticator
          </button>
          <button
            :if={@totp_enabled}
            type="button"
            phx-click="disable_totp"
            class="btn btn-ghost text-error"
          >
            Disable authenticator
          </button>
        <% end %>
      </section>

      <section
        :if={@oauth_providers != []}
        class="card border border-base-300 bg-base-100 p-6 space-y-3"
      >
        <h2 class="font-semibold">Connected accounts</h2>
        <div class="flex flex-wrap gap-2">
          <.link
            :for={provider <- @oauth_providers}
            href={~p"/auth/#{provider}"}
            class="btn btn-outline capitalize"
          >
            Connect {provider}
          </.link>
        </div>
        <ul class="text-sm opacity-70">
          <li :for={identity <- @identities}>{identity.provider} · {identity.email}</li>
        </ul>
      </section>

      <section class="card border border-base-300 bg-base-100 p-6 space-y-3">
        <h2 class="font-semibold">Profile</h2>
        <form id="profile-form" phx-submit="update_profile" class="space-y-3">
          <label class="form-control">
            <span class="label-text">Display name</span>
            <input
              type="text"
              name="user[display_name]"
              value={@current_user.display_name}
              required
              class="input input-bordered"
            />
          </label>
          <label class="label cursor-pointer justify-start gap-3">
            <input
              type="checkbox"
              name="user[show_nutrition]"
              value="true"
              checked={@current_user.show_nutrition}
              class="checkbox"
            />
            <span class="label-text">
              Show nutrition to me (calories, macros, targets)
            </span>
          </label>
          <p class="text-xs opacity-60">
            Off by default. When off, no Mise surface — including chat — will show
            calories, macros, targets, or judgmental food language.
          </p>
          <button type="submit" class="btn btn-primary">Save profile</button>
        </form>
      </section>
    </Layouts.app>
    """
  end

  defp load_security(socket) do
    user = Accounts.get_user!(socket.assigns.current_user.id)
    passkeys = Accounts.list_passkeys(user)

    socket
    |> assign(:current_user, user)
    |> assign(:passkeys, passkeys)
    |> assign(:identities, Accounts.list_identities(user))
    |> assign(:totp_enabled, Accounts.totp_enabled?(user))
    |> assign(:totp_pending, not is_nil(user.totp_secret) and is_nil(user.totp_confirmed_at))
  end

  defp assign_oauth_providers(socket) do
    assign(socket, :oauth_providers, Mise.OAuth.configured_providers())
  end

  defp authorize(socket) do
    case Accounts.get_user(socket.assigns.current_user.id) do
      nil -> {:error, :unauthenticated}
      user -> {:ok, user}
    end
  end

  # A removal is only allowed when another factor remains.
  defp ensure_other_factor(_socket, %Accounts.User{} = user, :passkey) do
    if length(Accounts.list_passkeys(user)) > 1 or Accounts.totp_enabled?(user) do
      :ok
    else
      {:error, :last_factor}
    end
  end

  defp ensure_other_factor(_socket, %Accounts.User{} = user, :totp) do
    if Accounts.list_passkeys(user) != [] do
      :ok
    else
      {:error, :last_factor}
    end
  end

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {value, ""} -> value
      _ -> -1
    end
  end

  defp parse_id(id) when is_integer(id), do: id
  defp parse_id(_), do: -1

  defp last_used(%{last_used_at: nil}), do: "never"
  defp last_used(%{last_used_at: at}), do: Calendar.strftime(at, "%Y-%m-%d %H:%M")

  defp error_message(%Ecto.Changeset{} = changeset) do
    Enum.map_join(changeset.errors, ", ", fn {field, {message, _opts}} ->
      "#{field} #{message}"
    end)
  end
end
