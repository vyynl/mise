defmodule MiseWeb.AdminLiveTest do
  use MiseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Mise.AccountsFixtures

  alias Mise.Accounts

  test "anonymous visitors are redirected to sign-in", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/login"}}} = live(conn, ~p"/admin/users")
  end

  test "members are redirected home", %{conn: conn} do
    member = user_fixture()
    conn = log_in(conn, member)

    assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/admin/users")
  end

  test "administrators can provision a user and receive a one-time setup link", %{conn: conn} do
    admin = admin_fixture()
    conn = log_in(conn, admin)

    {:ok, view, html} = live(conn, ~p"/admin/users")
    assert html =~ "Household"

    html =
      view
      |> form(
        "form[phx-submit=create]",
        %{
          "user[email]" => "new@example.com",
          "user[display_name]" => "New Cook",
          "user[role]" => "member"
        }
      )
      |> render_submit()

    assert html =~ "One-time setup link"
    assert html =~ "new@example.com"

    user = Accounts.get_user_by_email("new@example.com")
    assert user.display_name == "New Cook"
    assert user.role == :member
    refute user.show_nutrition
  end

  test "invalid user attributes re-render without creating a user", %{conn: conn} do
    conn = log_in(conn, admin_fixture())

    {:ok, view, _html} = live(conn, ~p"/admin/users")

    html =
      view
      |> form(
        "form[phx-submit=create]",
        %{
          "user[email]" => "not-an-email",
          "user[display_name]" => "Bad",
          "user[role]" => "member"
        }
      )
      |> render_submit()

    assert html =~ "email"
    assert Accounts.list_users() |> Enum.count() == 1
  end

  test "issues a fresh setup link for an existing user", %{conn: conn} do
    conn = log_in(conn, admin_fixture())
    target = user_fixture()
    {:ok, view, _html} = live(conn, ~p"/admin/users")

    html = render_click(view, "issue_setup", %{"id" => target.id})
    assert html =~ "Setup link for #{target.email}"
    assert html =~ "/setup/"
  end

  test "an administrator cannot demote themselves", %{conn: conn} do
    admin = admin_fixture()
    conn = log_in(conn, admin)
    {:ok, view, _html} = live(conn, ~p"/admin/users")

    html =
      view
      |> form(
        "#user-form-#{admin.id}",
        %{"user[display_name]" => admin.display_name, "user[role]" => "member"}
      )
      |> render_submit()

    assert html =~ "cannot remove your own administrator role"
    assert Accounts.get_user!(admin.id).role == :admin
  end

  test "an administrator can update another user's role and nutrition flag", %{conn: conn} do
    conn = log_in(conn, admin_fixture())
    target = user_fixture()

    {:ok, view, _html} = live(conn, ~p"/admin/users")

    view
    |> form(
      "#user-form-#{target.id}",
      %{
        "user[display_name]" => "Renamed",
        "user[role]" => "admin",
        "user[show_nutrition]" => "true"
      }
    )
    |> render_submit()

    updated = Accounts.get_user!(target.id)
    assert updated.display_name == "Renamed"
    assert updated.role == :admin
    assert updated.show_nutrition
  end
end
