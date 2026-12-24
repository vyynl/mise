defmodule MiseWeb.SessionHTML do
  @moduledoc "Dead-view templates for the sign-in and two-factor screens."
  use MiseWeb, :html

  def new(assigns) do
    ~H"""
    <Layouts.auth flash={@flash}>
      <%= if @pending_2fa do %>
        <div class="index-card p-6">
          <h2 class="text-lg font-semibold">Two-factor verification</h2>
          <p class="mt-1 text-sm opacity-70">
            Enter the code from your authenticator for {@pending_2fa.email}.
          </p>

          <form
            id="two-factor-form"
            action={~p"/login/two-factor"}
            method="post"
            class="mt-4 space-y-4"
          >
            <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
            <label class="form-control w-full">
              <span class="label-text">Authenticator code</span>
              <span class="text-xs muted">Open your authenticator app and enter the current 6-digit code.</span>
              <input
                type="text"
                name="code"
                inputmode="numeric"
                autocomplete="one-time-code"
                pattern="[0-9]{6}"
                maxlength="6"
                required
                class="input input-bordered w-full tracking-[0.4em]"
                autofocus
              />
            </label>
            <button type="submit" class="btn btn-primary w-full">Verify</button>
          </form>
        </div>
      <% else %>
        <div class="index-card p-6 space-y-4">
          <%= if assigns[:demo_mode] do %>
            <div class="space-y-2 rounded-field border border-warning/40 bg-warning/10 p-3 text-sm">
              <p class="font-medium">Mise demo</p>
              <p class="text-xs muted">
                This is a shared, seeded demo household. Changes reset when the workspace restarts.
              </p>
              <form action={~p"/demo"} method="post">
                <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
                <button type="submit" class="btn btn-primary w-full">Explore demo</button>
              </form>
            </div>
            <div class="divider text-xs opacity-60">or sign in normally</div>
          <% end %>

          <button
            type="button"
            class="btn btn-primary w-full"
            data-webauthn="login"
            data-options-url={~p"/auth/passkey/options"}
            data-verify-url={~p"/auth/passkey/login"}
          >
            Sign in with a passkey
          </button>
          <p data-webauthn-error hidden class="text-sm text-error"></p>

          <div class="divider text-xs opacity-60">or use an authenticator code</div>

          <form id="totp-login-form" action={~p"/login"} method="post" class="space-y-3">
            <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
            <label class="form-control w-full">
              <span class="label-text">Email</span>
              <input
                type="email"
                name="email"
                autocomplete="username"
                required
                class="input input-bordered w-full"
              />
            </label>
            <label class="form-control w-full">
              <span class="label-text">Authenticator code</span>
              <span class="text-xs muted">Open your authenticator app and enter the current 6-digit code.</span>
              <input
                type="text"
                name="code"
                inputmode="numeric"
                autocomplete="one-time-code"
                pattern="[0-9]{6}"
                maxlength="6"
                required
                class="input input-bordered w-full tracking-[0.4em]"
              />
            </label>
            <button type="submit" class="btn btn-outline w-full">Sign in</button>
          </form>

          <%= if @oauth_providers != [] do %>
            <div class="divider text-xs opacity-60">or continue with</div>
            <div class="flex gap-2">
              <a
                :for={provider <- @oauth_providers}
                href={~p"/auth/#{provider}"}
                class="btn btn-ghost flex-1 capitalize"
              >
                {provider}
              </a>
            </div>
          <% end %>
        </div>
      <% end %>
    </Layouts.auth>
    """
  end
end
