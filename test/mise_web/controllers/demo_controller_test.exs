defmodule MiseWeb.DemoControllerTest do
  use MiseWeb.ConnCase, async: false

  alias Mise.Accounts

  setup do
    previous = Application.get_env(:mise, :demo_mode, false)
    on_exit(fn -> Application.put_env(:mise, :demo_mode, previous) end)
    :ok
  end

  test "is not found when demo mode is off", %{conn: conn} do
    Application.put_env(:mise, :demo_mode, false)

    conn = post(conn, ~p"/demo", %{})

    assert conn.status == 404
    assert get_session(conn, :user_token) == nil
  end

  test "signs in the seeded demo member when enabled", %{conn: conn} do
    Application.put_env(:mise, :demo_mode, true)

    {:ok, _user} =
      Accounts.create_user(%{
        email: "demo@example.com",
        display_name: "Demo",
        role: "member",
        show_nutrition: false
      })

    conn = post(conn, ~p"/demo", %{})

    assert redirected_to(conn) == "/"

    conn = get(recycle(conn), "/")
    assert html_response(conn, 200) =~ "Demo"
  end

  test "the login page offers the demo only when enabled", %{conn: conn} do
    Application.put_env(:mise, :demo_mode, false)
    refute html_response(get(conn, ~p"/login"), 200) =~ "Explore demo"

    Application.put_env(:mise, :demo_mode, true)
    assert html_response(get(build_conn(), ~p"/login"), 200) =~ "Explore demo"
  end
end
