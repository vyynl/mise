defmodule MiseWeb.SecurityLiveTest do
  use MiseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Mise.AccountsFixtures

  alias Mise.Accounts

  test "anonymous visitors are redirected to sign-in", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/login"}}} = live(conn, ~p"/settings/security")
  end

  test "shows passkeys and the TOTP state", %{conn: conn} do
    user = user_fixture()
    passkey_fixture(user, name: "Laptop passkey")
    conn = log_in(conn, user)

    {:ok, view, html} = live(conn, ~p"/settings/security")

    assert html =~ "Laptop passkey"
    assert html =~ "Not enabled"
    assert html =~ "Add passkey"
    assert html =~ "Configure"

    assert has_element?(
             view,
             "nav[aria-label='Main'] a[href='/settings/planning'][aria-current='page']"
           )

    assert has_element?(
             view,
             "nav[aria-label='Configure sections'] a[href='/settings/security'][aria-current='page']"
           )
  end

  test "enrols TOTP through the UI", %{conn: conn} do
    user = user_fixture()
    conn = log_in(conn, user)

    {:ok, view, _html} = live(conn, ~p"/settings/security")

    html = render_click(view, "start_totp", %{})
    assert html =~ "Can&#39;t scan?" or html =~ "Can't scan?"
    assert html =~ "Confirm"
    assert html =~ "qr-code"

    secret = Accounts.get_user!(user.id).totp_secret
    assert is_binary(secret)

    html =
      view
      |> form("form[phx-submit=confirm_totp]", %{"code" => totp_code(secret)})
      |> render_submit()

    assert html =~ "Enabled"
    assert Accounts.totp_enabled?(Accounts.get_user!(user.id))
  end

  test "refuses to remove the last factor", %{conn: conn} do
    user = user_fixture()
    passkey = passkey_fixture(user)
    conn = log_in(conn, user)

    {:ok, view, _html} = live(conn, ~p"/settings/security")

    html = render_click(view, "remove_passkey", %{"id" => passkey.id})
    assert html =~ "Add another passkey or an authenticator"
    assert length(Accounts.list_passkeys(user)) == 1
  end

  test "allows removing a passkey when TOTP remains", %{conn: conn} do
    {user, _secret} = totp_fixture(user_fixture())
    passkey = passkey_fixture(user)
    conn = log_in(conn, user)

    {:ok, view, _html} = live(conn, ~p"/settings/security")

    render_click(view, "remove_passkey", %{"id" => passkey.id})
    assert Accounts.list_passkeys(user) == []
  end

  test "updates the profile and nutrition preference", %{conn: conn} do
    user = user_fixture()
    conn = log_in(conn, user)

    {:ok, view, _html} = live(conn, ~p"/settings/security")

    view
    |> form(
      "form[phx-submit=update_profile]",
      %{
        "user[display_name]" => "Ada Lovelace",
        "user[show_nutrition]" => "true"
      }
    )
    |> render_submit()

    updated = Accounts.get_user!(user.id)
    assert updated.display_name == "Ada Lovelace"
    assert updated.show_nutrition
  end

  test "members cannot reach the admin surface through a LiveView event", %{conn: conn} do
    member = user_fixture()
    conn = log_in(conn, member)

    assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/admin/users")
  end
end
