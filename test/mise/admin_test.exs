defmodule Mise.AdminTest do
  use Mise.DataCase, async: false

  alias Mise.Accounts
  alias Mise.Admin

  test "creates an administrator and issues a public-URL setup link" do
    assert {:ok, %{user: user, token: token, url: url}} =
             Admin.provision("admin@example.com", "Ada")

    assert user.role == :admin
    assert Accounts.get_user_by_email("admin@example.com").id == user.id
    assert url == Mise.PublicUrl.url() <> "/setup/" <> token
    assert String.length(token) > 0
  end

  test "reuses an existing account and issues a fresh token" do
    {:ok, %{user: user, token: first}} = Admin.provision("admin@example.com", "Ada")
    {:ok, %{user: same, token: second}} = Admin.provision("admin@example.com", "Ada")

    assert same.id == user.id
    refute second == first
  end

  test "requires an email" do
    assert {:error, :email_required} = Admin.provision(nil)
    assert {:error, :email_required} = Admin.provision("   ")
  end
end
