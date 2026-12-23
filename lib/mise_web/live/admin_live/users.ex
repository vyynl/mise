defmodule MiseWeb.AdminLive.Users do
  @moduledoc """
  Administrator-only household management.

  Users are provisioned here; Mise never self-registers. Each new user gets a
  single-use setup link, shown exactly once, which signs them in long enough to
  register a passkey.
  """

  use MiseWeb, :live_view

  alias Mise.Accounts

  on_mount {MiseWeb.Auth, :require_admin}

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Household")
      |> assign(:setup_url, nil)
      |> assign(:setup_for, nil)
      |> assign(:form_errors, [])
      |> assign(:users, [])

    {:ok, if(connected?(socket), do: load_users(socket), else: socket)}
  end

  @impl true
  def handle_event("create", %{"user" => params}, socket) do
    case authorize(socket) do
      {:ok, _admin} ->
        case Accounts.create_user(user_attrs(params)) do
          {:ok, user} ->
            {:ok, raw_token} = Accounts.create_setup_token(user)

            {:noreply,
             socket
             |> load_users()
             |> assign(:setup_url, setup_url(raw_token))
             |> assign(:setup_for, user.email)
             |> assign(:form_errors, [])
             |> put_flash(:info, "User created. Send them the one-time setup link.")}

          {:error, %Ecto.Changeset{} = changeset} ->
            {:noreply, assign(socket, :form_errors, error_messages(changeset))}
        end

      _ ->
        unauthorized(socket)
    end
  end

  def handle_event("update", %{"user_id" => id, "user" => params}, socket) do
    with {:ok, admin} <- authorize(socket),
         {:ok, target} <- fetch_user(id),
         :ok <- prevent_self_demotion(admin, target, params["role"]) do
      case Accounts.update_user_admin(target, update_attrs(params)) do
        {:ok, updated} ->
          Mise.Planning.broadcast_nutrition_change(updated.id)

          {:noreply,
           socket
           |> load_users()
           |> put_flash(:info, "Updated #{target.email}.")}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:noreply, put_flash(socket, :error, error_messages(changeset) |> Enum.join(", "))}
      end
    else
      {:error, :self_demotion} ->
        {:noreply, put_flash(socket, :error, "You cannot remove your own administrator role.")}

      _ ->
        unauthorized(socket)
    end
  end

  def handle_event("issue_setup", %{"id" => id}, socket) do
    with {:ok, _admin} <- authorize(socket),
         {:ok, target} <- fetch_user(id),
         {:ok, raw_token} <- Accounts.create_setup_token(target) do
      {:noreply,
       socket
       |> assign(:setup_url, setup_url(raw_token))
       |> assign(:setup_for, target.email)
       |> put_flash(:info, "Setup link for #{target.email} (valid for 24 hours).")}
    else
      _ -> {:noreply, put_flash(socket, :error, "Could not issue a setup link.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user}>
      <.page_header>
        Household
        <:subtitle>Accounts are admin-managed. There is no self-registration.</:subtitle>
      </.page_header>

      <%= if @setup_url do %>
        <section class="mt-6 rounded-box border border-success/50 bg-success/10 p-5 space-y-2">
          <h2 class="font-semibold">One-time setup link for {@setup_for}</h2>
          <input
            type="text"
            readonly
            aria-label="One-time setup link"
            value={@setup_url}
            class="input input-bordered w-full font-mono text-xs"
          />
          <p class="text-xs opacity-70">
            Shown once. It signs the user in and expires after 24 hours or first use.
          </p>
        </section>
      <% end %>

      <section class="index-card mt-6 p-5 sm:p-6 space-y-4">
        <h2 class="font-semibold">Add a user</h2>

        <p :for={message <- @form_errors} class="text-sm text-error">{message}</p>

        <form id="create-user-form" phx-submit="create" class="grid gap-3 sm:grid-cols-2">
          <label class="form-control">
            <span class="label-text">Email</span>
            <input type="email" name="user[email]" required class="input input-bordered" />
          </label>
          <label class="form-control">
            <span class="label-text">Display name</span>
            <input type="text" name="user[display_name]" required class="input input-bordered" />
          </label>
          <label class="form-control">
            <span class="label-text">Role</span>
            <select name="user[role]" class="select select-bordered">
              <option value="member">Member</option>
              <option value="admin">Administrator</option>
            </select>
          </label>
          <label class="label cursor-pointer justify-start gap-3 self-end pb-3">
            <input type="checkbox" name="user[show_nutrition]" value="true" class="checkbox" />
            <span class="label-text">Show nutrition to this user</span>
          </label>
          <div class="sm:col-span-2">
            <button type="submit" class="btn btn-primary" phx-disable-with="Creating…">
              Create user
            </button>
          </div>
        </form>
      </section>

      <section class="index-card mt-6 p-5 sm:p-6 space-y-4">
        <h2 class="font-semibold">Users</h2>

        <article :for={user <- @users} class="border-t border-base-200 pt-4 first:border-0 first:pt-0">
          <form
            phx-submit="update"
            id={"user-form-#{user.id}"}
            class="grid gap-3 sm:grid-cols-4 sm:items-end"
          >
            <input type="hidden" name="user_id" value={user.id} />
            <label class="form-control">
              <span class="label-text">Display name</span>
              <input
                type="text"
                name="user[display_name]"
                value={user.display_name}
                required
                class="input input-bordered"
              />
            </label>
            <label class="form-control">
              <span class="label-text">Role</span>
              <select name="user[role]" class="select select-bordered">
                <option value="member" selected={user.role == :member}>Member</option>
                <option value="admin" selected={user.role == :admin}>Administrator</option>
              </select>
            </label>
            <label class="label cursor-pointer justify-start gap-2 self-end pb-3">
              <input
                type="checkbox"
                name="user[show_nutrition]"
                value="true"
                checked={user.show_nutrition}
                class="checkbox"
              />
              <span class="label-text">Nutrition</span>
            </label>
            <div class="flex gap-2">
              <button type="submit" class="btn btn-sm" phx-disable-with="Saving…">Save</button>
            </div>
          </form>

          <div class="mt-2 flex items-center justify-between gap-2 text-xs opacity-60">
            <span>{user.email}</span>
            <button
              type="button"
              class="btn btn-ghost btn-xs"
              phx-click="issue_setup"
              phx-value-id={user.id}
            >
              Issue setup link
            </button>
          </div>
        </article>
      </section>
    </Layouts.app>
    """
  end

  defp load_users(socket), do: assign(socket, :users, Accounts.list_users())

  defp authorize(socket) do
    case Accounts.get_user(socket.assigns.current_user.id) do
      %{} = user -> if Accounts.admin?(user), do: {:ok, user}, else: {:error, :unauthorized}
      _ -> {:error, :unauthorized}
    end
  end

  defp fetch_user(id) do
    case Integer.parse(to_string(id)) do
      {value, ""} ->
        case Accounts.get_user(value) do
          nil -> {:error, :not_found}
          user -> {:ok, user}
        end

      _ ->
        {:error, :not_found}
    end
  end

  defp prevent_self_demotion(%{id: id}, %{id: id}, role) when role != "admin" do
    {:error, :self_demotion}
  end

  defp prevent_self_demotion(_admin, _target, _role), do: :ok

  defp user_attrs(params) do
    %{
      email: params["email"],
      display_name: params["display_name"],
      role: params["role"] || "member",
      show_nutrition: params["show_nutrition"] == "true"
    }
  end

  defp update_attrs(params) do
    %{
      display_name: params["display_name"],
      role: params["role"],
      show_nutrition: params["show_nutrition"] == "true"
    }
  end

  defp error_messages(%Ecto.Changeset{} = changeset) do
    Enum.map(changeset.errors, fn {field, {message, _opts}} -> "#{field} #{message}" end)
  end

  defp setup_url(raw_token) do
    MiseWeb.Endpoint.url() <> "/setup/" <> raw_token
  end

  defp unauthorized(socket) do
    {:noreply,
     socket
     |> put_flash(:error, "Administrators only.")
     |> redirect(to: "/")}
  end
end
