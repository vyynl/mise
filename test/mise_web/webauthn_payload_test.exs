defmodule MiseWeb.WebAuthnPayloadTest do
  use ExUnit.Case, async: true

  alias MiseWeb.WebAuthnPayload

  test "decodes nested base64url values with or without padding" do
    raw = <<0, 1, 2, 255>>

    assert {:ok, ^raw} =
             WebAuthnPayload.decode(
               %{"response" => %{"value" => Base.url_encode64(raw, padding: true)}},
               ["response", "value"]
             )

    assert {:ok, ^raw} =
             WebAuthnPayload.decode(
               %{"response" => %{"value" => Base.url_encode64(raw, padding: false)}},
               ["response", "value"]
             )
  end

  test "rejects missing, non-binary and malformed values" do
    assert {:error, :invalid_payload} = WebAuthnPayload.decode(%{}, ["response", "value"])
    assert {:error, :invalid_payload} = WebAuthnPayload.decode(%{"value" => 123}, ["value"])

    assert {:error, :invalid_payload} =
             WebAuthnPayload.decode(%{"value" => "not base64!"}, ["value"])
  end

  test "transports keeps only binary entries" do
    params = %{"response" => %{"transports" => ["internal", 1, nil, "usb"]}}
    assert WebAuthnPayload.transports(params) == ["internal", "usb"]
    assert WebAuthnPayload.transports(%{"response" => %{"transports" => "internal"}}) == []
    assert WebAuthnPayload.transports(%{}) == []
  end

  test "passkey_name trims, truncates and defaults" do
    assert WebAuthnPayload.passkey_name(%{"name" => "  My key  "}) == "My key"
    assert WebAuthnPayload.passkey_name(%{"name" => "   "}) == "Passkey"
    assert WebAuthnPayload.passkey_name(%{}) == "Passkey"

    long_name = WebAuthnPayload.passkey_name(%{"name" => String.duplicate("a", 100)})
    assert String.length(long_name) == 80
  end
end
