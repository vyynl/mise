defmodule Mise.Admin do
  @moduledoc """
  First-administrator provisioning (`mise-spec.md` §3, "Users & planning
  profiles"; §8 ownership).

  There is no self-registration. An operator creates the first account and
  receives a single-use setup link that expires after 24 hours. The link is
  built from `PUBLIC_URL`, so it is correct behind a proxy or on a LAN without
  trusting a request host. Callers must have the repo running.
  """

  alias Mise.Accounts

  @type provisioned :: %{user: struct(), token: String.t(), url: String.t()}

  @doc """
  Creates the administrator if the email is new, then issues a fresh setup link.

  Existing accounts are not silently promoted; the link lets them finish
  passkey/2FA setup. Issuing a new link does not revoke older unexpired links.
  Invalid input returns `{:error, :email_required}` or an `Ecto.Changeset`.
  """
  @spec provision(String.t() | nil, String.t() | nil) ::
          {:ok, provisioned()} | {:error, :email_required | Ecto.Changeset.t()}
  def provision(email, name \\ "Administrator") do
    with {:ok, email} <- normalize_email(email),
         {:ok, user} <- find_or_create(email, display_name(name)),
         {:ok, token} <- Accounts.create_setup_token(user) do
      {:ok, %{user: user, token: token, url: Mise.PublicUrl.url() <> "/setup/" <> token}}
    end
  end

  defp normalize_email(email) when is_binary(email) do
    case String.trim(email) do
      "" -> {:error, :email_required}
      trimmed -> {:ok, trimmed}
    end
  end

  defp normalize_email(_email), do: {:error, :email_required}

  defp display_name(name) when is_binary(name) do
    case String.trim(name) do
      "" -> "Administrator"
      trimmed -> trimmed
    end
  end

  defp display_name(_name), do: "Administrator"

  defp find_or_create(email, name) do
    case Accounts.get_user_by_email(email) do
      %Accounts.User{} = user ->
        {:ok, user}

      nil ->
        Accounts.create_user(%{
          email: email,
          display_name: name,
          role: "admin",
          show_nutrition: false
        })
    end
  end
end
