defmodule MiseWeb.HealthTest do
  use MiseWeb.ConnCase, async: false

  test "answers 200 when the database is reachable", %{conn: conn} do
    conn = get(conn, "/health")

    assert json_response(conn, 200) == %{"status" => "ok"}
    assert get_resp_header(conn, "cache-control") == ["no-store"]
  end

  test "does not require a session" do
    conn = build_conn() |> get("/health")
    assert json_response(conn, 200) == %{"status" => "ok"}
  end
end
