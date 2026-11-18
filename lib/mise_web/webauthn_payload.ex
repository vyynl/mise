defmodule MiseWeb.WebAuthnPayload do
  @moduledoc "Decodes the base64url fields sent by the browser's WebAuthn API."

  @doc "Reads a nested param and base64url-decodes it. Returns `{:ok, binary}`."
  def decode(params, path) do
    with value when is_binary(value) <- get_in(params, path),
         {:ok, decoded} <- decode64(value) do
      {:ok, decoded}
    else
      _ -> {:error, :invalid_payload}
    end
  end

  def transports(params) do
    case get_in(params, ["response", "transports"]) do
      list when is_list(list) -> Enum.filter(list, &is_binary/1)
      _ -> []
    end
  end

  def passkey_name(params) do
    case params["name"] do
      name when is_binary(name) ->
        name |> String.trim() |> String.slice(0, 80) |> blank_to_default()

      _ ->
        "Passkey"
    end
  end

  defp decode64(value) do
    case Base.url_decode64(value, padding: false) do
      {:ok, decoded} -> {:ok, decoded}
      :error -> Base.url_decode64(value, padding: true)
    end
  end

  defp blank_to_default(""), do: "Passkey"
  defp blank_to_default(name), do: name
end
