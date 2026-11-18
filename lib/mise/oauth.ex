defmodule Mise.OAuth do
  @moduledoc """
  GitHub and Google OAuth, via `assent`.

  Providers are optional and configured from environment variables
  (`GITHUB_CLIENT_ID` / `GITHUB_CLIENT_SECRET`, `GOOGLE_CLIENT_ID` /
  `GOOGLE_CLIENT_SECRET`). An unconfigured provider is hidden and its routes
  refuse the request.

  Unknown provider identities are never auto-provisioned: the caller must have
  an existing Mise account, or be signed in while linking a new identity.
  """

  @strategies %{
    "github" => Assent.Strategy.Github,
    "google" => Assent.Strategy.Google
  }

  def providers, do: ["github", "google"]

  def configured_providers do
    Enum.filter(providers(), &(config(&1) != nil))
  end

  def authorize_url(provider) do
    with {:ok, {strategy, config}} <- fetch(provider) do
      strategy.authorize_url(config)
    end
  end

  def callback(provider, params, session_params) do
    with {:ok, {strategy, config}} <- fetch(provider) do
      strategy.callback(Keyword.put(config, :session_params, session_params), params)
    end
  end

  @doc "Normalizes an Assent user map into the fields Mise stores."
  def identity_attrs(provider, %{} = info) do
    %{
      provider: provider,
      provider_uid: to_string(info["sub"] || info["id"]),
      email: info["email"]
    }
  end

  defp fetch(provider) when is_binary(provider) do
    with strategy when not is_nil(strategy) <- Map.get(@strategies, provider),
         config when is_list(config) <- config(provider) do
      {:ok, {strategy, config}}
    else
      _ -> {:error, :not_configured}
    end
  end

  defp fetch(_provider), do: {:error, :not_configured}

  defp config(provider) do
    with provider_atom when not is_nil(provider_atom) <- provider_atom(provider),
         config when is_list(config) <-
           :mise |> Application.get_env(:oauth, []) |> Keyword.get(provider_atom),
         true <- present?(config[:client_id]) and present?(config[:client_secret]) do
      config
    else
      _ -> nil
    end
  end

  defp provider_atom("github"), do: :github
  defp provider_atom("google"), do: :google
  defp provider_atom(_), do: nil

  defp present?(nil), do: false
  defp present?(""), do: false
  defp present?(_), do: true
end
