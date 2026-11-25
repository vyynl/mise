defmodule Mise.PublicUrl do
  @moduledoc """
  The canonical public origin (`mise-spec.md` §2, "Deployment").

  Mise does not manage TLS, DNS, tunnels or reverse proxies. `PUBLIC_URL` is the
  one address the operator declares — the URL a browser types:

      PUBLIC_URL=https://mise.example.com
      PUBLIC_URL=http://192.168.1.20:4000
      PUBLIC_URL=http://localhost:4000

  It feeds every generated link and security decision that depends on the
  origin:

    * Phoenix's endpoint URL (recipe JSON-LD `url`, setup links);
    * the WebAuthn origin (passkeys are bound to it);
    * OAuth redirect URIs for linked providers;
    * the session cookie's `Secure` flag (`https` → true).

  The value must be a bare origin — scheme, host and optional port. A path,
  query, fragment or userinfo is rejected at boot rather than producing subtly
  wrong links. `http` is supported for local/LAN deployments; note that WebAuthn
  requires a secure context (`https` or `http://localhost`), so a LAN IP over
  plain HTTP can sign in with TOTP but not a passkey.
  """

  @enforce_keys [:scheme, :host, :port, :url]
  defstruct [:scheme, :host, :port, :url]

  @type t :: %__MODULE__{
          scheme: String.t(),
          host: String.t(),
          port: :inet.port_number(),
          url: String.t()
        }

  @default "http://localhost:4000"
  @schemes ~w(http https)

  @doc "The configured public origin, or the local default before runtime config."
  @spec current() :: t()
  def current do
    Application.get_env(:mise, :public_url) || parse!(@default)
  end

  @doc "The normalized public origin, without a trailing slash."
  @spec url() :: String.t()
  def url, do: current().url

  @doc "True when `PUBLIC_URL` uses HTTPS."
  @spec https?() :: boolean()
  def https?, do: current().scheme == "https"

  @doc "Session cookies are `Secure` exactly when the public origin is HTTPS."
  @spec secure_cookies?(t()) :: boolean()
  def secure_cookies?(%__MODULE__{scheme: scheme}), do: scheme == "https"

  def secure_cookies?, do: https?()

  @doc "The `url:` keyword Phoenix expects for `MiseWeb.Endpoint`."
  @spec endpoint_options(t()) :: keyword()
  def endpoint_options(%__MODULE__{} = public) do
    [scheme: public.scheme, host: public.host, port: public.port]
  end

  def endpoint_options, do: endpoint_options(current())

  @doc "The provider callback registered with GitHub/Google."
  @spec oauth_redirect(t(), String.t()) :: String.t()
  def oauth_redirect(%__MODULE__{} = public, provider) do
    public.url <> "/auth/" <> provider <> "/callback"
  end

  @doc """
  Parses and validates `PUBLIC_URL`, raising with an actionable message.

  Only an origin is accepted: `scheme://host[:port]`. Default ports (80/443)
  are omitted from `url/1` so generated links stay canonical.
  """
  @spec parse!(String.t()) :: t()
  def parse!(value) when is_binary(value) do
    value = value |> String.trim() |> String.trim_trailing("/")

    if value == "" do
      raise ArgumentError, "PUBLIC_URL must not be blank"
    end

    case URI.new(value) do
      {:ok, %URI{} = uri} -> build!(uri)
      {:error, part} -> raise ArgumentError, "PUBLIC_URL is invalid (#{part})"
    end
  end

  def parse!(_value) do
    raise ArgumentError,
          "PUBLIC_URL must be a string origin, for example https://mise.example.com"
  end

  defp build!(%URI{} = uri) do
    scheme = uri.scheme && String.downcase(uri.scheme)
    host = uri.host && String.downcase(uri.host)

    validate_scheme!(scheme)
    validate_host!(host)
    validate_origin!(uri)

    port = uri.port || default_port(scheme)

    %__MODULE__{
      scheme: scheme,
      host: host,
      port: port,
      url: render_origin(scheme, host, port)
    }
  end

  defp validate_scheme!(scheme) when scheme in @schemes, do: :ok

  defp validate_scheme!(scheme) do
    raise ArgumentError,
          "PUBLIC_URL must start with http:// or https:// (got #{inspect(scheme)})"
  end

  defp validate_host!(host) when is_binary(host) and host != "", do: :ok

  defp validate_host!(_host) do
    raise ArgumentError, "PUBLIC_URL must include a host"
  end

  defp validate_origin!(%URI{} = uri) do
    cond do
      uri.userinfo not in [nil, ""] ->
        raise ArgumentError, "PUBLIC_URL must not include userinfo"

      uri.query not in [nil, ""] ->
        raise ArgumentError, "PUBLIC_URL must not include a query string"

      uri.fragment not in [nil, ""] ->
        raise ArgumentError, "PUBLIC_URL must not include a fragment"

      uri.path not in [nil, "", "/"] ->
        raise ArgumentError, "PUBLIC_URL must be an origin without a path"

      true ->
        :ok
    end
  end

  defp default_port("https"), do: 443
  defp default_port("http"), do: 80

  defp render_origin(scheme, host, port) do
    host = if String.contains?(host, ":"), do: "[#{host}]", else: host

    if port == default_port(scheme) do
      "#{scheme}://#{host}"
    else
      "#{scheme}://#{host}:#{port}"
    end
  end
end
