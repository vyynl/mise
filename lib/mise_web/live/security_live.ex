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
    socket =
      socket
      |> assign(:page_title, "Configure")
      |> assign(:qr_svg, nil)
      |> assign(:totp_secret, nil)
      |> assign(:totp_uri, nil)
      |> assign(:passkeys, [])
      |> assign(:identities, [])
      |> assign(:totp_enabled, false)
      |> assign(:totp_pending, false)
      |> assign_oauth_providers()

    {:ok, if(connected?(socket), do: load_security(socket), else: socket)}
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
    <Layouts.app flash={@flash} current_user={@current_user} active={:configure}>
      <.page_header>
        Configure
        <:subtitle>
          Planning defaults, security, and account preferences. Manage passkeys,
          authenticator codes, connected accounts and your profile here.
        </:subtitle>
      </.page_header>

      <.configure_tabs section={:security} />

      <div class="mt-6 space-y-6">
        <section class="index-card p-5 sm:p-6 space-y-4">
          <div class="flex items-center justify-between gap-4">
            <div>
              <h2 class="font-semibold">Passkeys</h2>
              <p class="text-sm opacity-70">
                Hardware keys and synced passkeys both work. Add more than one.
              </p>
            </div>
            <button
              type="button"
              class="btn btn-primary btn-sm"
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

        <section class="index-card p-5 sm:p-6 space-y-4">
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
            <div class="flex flex-col gap-4 sm:flex-row sm:items-start">
              <div class="qr-frame w-56 max-w-full shrink-0">
                {Phoenix.HTML.raw(@qr_svg)}
              </div>
              <div class="min-w-0 flex-1 space-y-3">
                <div class="space-y-1">
                  <p class="text-xs muted">Can't scan? Enter this secret:</p>
                  <code class="block break-all rounded-field bg-base-200 px-2 py-1.5 font-mono text-xs">
                    {Base.encode32(@totp_secret, padding: false)}
                  </code>
                </div>
                <form
                  id="confirm-totp-form"
                  phx-submit="confirm_totp"
                  class="flex flex-wrap items-end gap-2"
                >
                  <label class="form-control">
                    <span class="label-text">6-digit code</span>
                    <input
                      type="text"
                      name="code"
                      aria-label="6-digit authenticator code"
                      inputmode="numeric"
                      pattern="[0-9]{6}"
                      maxlength="6"
                      required
                      class="input input-bordered input-sm"
                    />
                  </label>
                  <button
                    type="submit"
                    class="btn btn-primary btn-sm"
                    phx-disable-with="Confirming…"
                  >
                    Confirm
                  </button>
                </form>
              </div>
            </div>
          <% else %>
            <button
              :if={!@totp_enabled}
              type="button"
              phx-click="start_totp"
              class="btn btn-outline btn-sm"
            >
              Enable authenticator
            </button>
            <button
              :if={@totp_enabled}
              type="button"
              phx-click="disable_totp"
              data-confirm="Disable authenticator codes for this account?"
              class="btn btn-ghost btn-sm text-error"
            >
              Disable authenticator
            </button>
          <% end %>
        </section>

        <section
          :if={@oauth_providers != []}
          class="index-card p-5 sm:p-6 space-y-3"
        >
          <h2 class="font-semibold">Connected accounts</h2>
          <div class="flex flex-wrap gap-2">
            <.link
              :for={provider <- @oauth_providers}
              href={~p"/auth/#{provider}"}
              class="btn btn-outline btn-sm capitalize"
            >
              Connect {provider}
            </.link>
          </div>
          <ul class="text-sm opacity-70">
            <li :for={identity <- @identities}>{identity.provider} · {identity.email}</li>
          </ul>
        </section>

        <section class="index-card p-5 sm:p-6 space-y-3">
          <h2 class="font-semibold">Profile</h2>
          <form id="profile-form" phx-submit="update_profile" class="space-y-3">
            <label class="form-control">
              <span class="label-text">Display name</span>
              <input
                type="text"
                name="user[display_name]"
                aria-label="Display name"
                value={@current_user.display_name}
                required
                class="input input-bordered"
              />
            </label>
            <.checkbox_field
              id="security-show-nutrition"
              name="user[show_nutrition]"
              label="Show nutrition to me (calories, macros, targets)"
              checked={@current_user.show_nutrition}
              hint="Off by default. When off, no Mise surface, including chat, shows numbers or judgmental food language."
            />
            <div class="form-actions">
              <button type="submit" class="btn btn-primary" phx-disable-with="Saving…">
                Save profile
              </button>
            </div>
          </form>
        </section>
      </div>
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
