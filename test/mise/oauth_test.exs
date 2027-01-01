defmodule Mise.OAuthTest do
  use ExUnit.Case, async: false

  alias Mise.OAuth

  test "identity_attrs normalizes provider info" do
    assert OAuth.identity_attrs(:github, %{"id" => 42, "email" => "a@example.com"}) ==
             %{provider: :github, provider_uid: "42", email: "a@example.com"}

    assert OAuth.identity_attrs(:google, %{"sub" => "abc"}) ==
             %{provider: :google, provider_uid: "abc", email: nil}
  end

  test "unconfigured providers are refused" do
    assert OAuth.providers() == ["github", "google"]
    assert OAuth.configured_providers() == []
    assert {:error, :not_configured} = OAuth.authorize_url("github")
    assert {:error, :not_configured} = OAuth.authorize_url("gitlab")
    assert {:error, :not_configured} = OAuth.callback("github", %{}, nil)
  end
end
