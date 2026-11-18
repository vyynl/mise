defmodule Mise.Recipes.UrlGuard do
  @moduledoc """
  Refuses obviously unsafe import URLs (SSRF guard).

  Only http(s), no credentials, and no literal private/loopback hosts. DNS
  names that resolve to private addresses are not re-checked after resolution;
  this is a speed bump for a self-hosted tool, not a substitute for network
  egress policy.
  """

  @private_host_patterns [
    ~r/^localhost$/i,
    ~r/\.localhost$/i,
    ~r/^127\./,
    ~r/^10\./,
    ~r/^192\.168\./,
    ~r/^169\.254\./,
    ~r/^172\.(1[6-9]|2\d|3[01])\./,
    ~r/^0\./,
    ~r/^\[?::1\]?$/,
    ~r/^\[?fc/i,
    ~r/^\[?fe80:/i
  ]

  def validate(url) when is_binary(url) do
    uri = URI.parse(String.trim(url))

    cond do
      is_nil(uri.scheme) -> {:error, :invalid_url}
      uri.scheme not in ["http", "https"] -> {:error, :invalid_scheme}
      is_nil(uri.host) or uri.host == "" -> {:error, :invalid_url}
      uri.userinfo -> {:error, :invalid_url}
      private_host?(uri.host) -> {:error, :private_host}
      true -> {:ok, uri}
    end
  end

  def validate(_), do: {:error, :invalid_url}

  defp private_host?(host) do
    Enum.any?(@private_host_patterns, &Regex.match?(&1, host))
  end
end
