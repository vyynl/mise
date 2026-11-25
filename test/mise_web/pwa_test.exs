defmodule MiseWeb.PwaTest do
  use MiseWeb.ConnCase, async: false

  import Mise.AccountsFixtures

  test "serves the manifest, service worker and static offline shell", %{conn: conn} do
    manifest = get(conn, "/manifest.webmanifest")
    assert manifest.status == 200
    assert hd(get_resp_header(manifest, "content-type")) =~ "manifest+json"
    assert %{"name" => _, "icons" => icons} = Jason.decode!(manifest.resp_body)
    assert Enum.any?(icons, &(&1["sizes"] == "512x512" and &1["purpose"] == "maskable"))

    sw = build_conn() |> get("/sw.js") |> response(200)
    assert sw =~ "mise-shell-"
    assert sw =~ "OFFLINE_URL"
    assert sw =~ "request.mode === \"navigate\""
    assert sw =~ "prime-shell"
    assert sw =~ "/images/logo.svg"
    assert sw =~ "/images/icon-180.png"

    offline = build_conn() |> get("/offline.html") |> response(200)
    assert offline =~ "You are offline"
    refute offline =~ "<script"
    refute offline =~ "/assets/js/app.js"
    refute offline =~ "current-user-id"
  end

  test "the shell advertises the manifest and the offline indicator", %{conn: conn} do
    user = user_fixture()
    html = conn |> log_in(user) |> get(~p"/shopping") |> html_response(200)

    assert html =~ ~s(rel="manifest")
    assert html =~ ~s(phx-hook="ConnectionStatus")
    assert html =~ ~s(name="current-user-id")
    assert html =~ ~s(phx-hook="ShoppingOutbox")
  end

  test "a signed-out page does not embed a user id", %{conn: conn} do
    html = conn |> get(~p"/login") |> html_response(200)

    assert html =~ ~s(rel="manifest")
    refute html =~ "current-user-id"
  end

  test "HTML responses are not browser-cacheable", %{conn: conn} do
    user = user_fixture()
    conn = conn |> log_in(user) |> get(~p"/shopping")

    assert html_response(conn, 200)
    assert get_resp_header(conn, "cache-control") == ["no-store"]

    for path <- [~p"/", ~p"/login", ~p"/browse"] do
      public = build_conn() |> get(path)

      assert get_resp_header(public, "cache-control") == ["no-store"],
             "expected no-store on #{path}"
    end
  end
end
