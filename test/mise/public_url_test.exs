defmodule Mise.PublicUrlTest do
  use ExUnit.Case, async: true

  alias Mise.PublicUrl

  test "normalizes https origins and omits the default port" do
    assert %PublicUrl{
             scheme: "https",
             host: "mise.example.com",
             port: 443,
             url: "https://mise.example.com"
           } =
             PublicUrl.parse!("  https://MISE.example.com/  ")

    assert PublicUrl.endpoint_options(PublicUrl.parse!("https://mise.example.com")) ==
             [scheme: "https", host: "mise.example.com", port: 443]
  end

  test "keeps explicit non-default ports and http origins" do
    assert %PublicUrl{
             scheme: "http",
             host: "192.168.1.20",
             port: 4000,
             url: "http://192.168.1.20:4000"
           } =
             PublicUrl.parse!("http://192.168.1.20:4000")

    assert %PublicUrl{url: "https://mise.example.com:8443"} =
             PublicUrl.parse!("https://mise.example.com:8443")
  end

  test "renders IPv6 hosts with brackets" do
    assert %PublicUrl{host: "::1", port: 4000, url: "http://[::1]:4000"} =
             PublicUrl.parse!("http://[::1]:4000")
  end

  test "derives secure-cookie behavior from the scheme" do
    assert PublicUrl.secure_cookies?(PublicUrl.parse!("https://mise.example.com"))
    refute PublicUrl.secure_cookies?(PublicUrl.parse!("http://localhost:4000"))
  end

  test "derives provider callback URLs" do
    public = PublicUrl.parse!("https://mise.example.com")

    assert PublicUrl.oauth_redirect(public, "github") ==
             "https://mise.example.com/auth/github/callback"

    assert PublicUrl.oauth_redirect(public, "google") ==
             "https://mise.example.com/auth/google/callback"
  end

  test "rejects values that are not a bare http(s) origin" do
    for value <- [
          "",
          "mise.example.com",
          "ftp://mise.example.com",
          "https://",
          "https://mise.example.com/path",
          "https://mise.example.com?query=1",
          "https://mise.example.com#fragment",
          "https://user:pass@mise.example.com"
        ] do
      assert_raise ArgumentError, fn -> PublicUrl.parse!(value) end
    end

    assert_raise ArgumentError, fn -> PublicUrl.parse!(nil) end
  end
end
