defmodule MiseWeb.Plugs.SessionTest do
  use ExUnit.Case, async: false

  import Plug.Test

  alias MiseWeb.Plugs.Session

  @opts [
    store: :cookie,
    key: "_mise_session_test",
    signing_salt: "test-salt",
    same_site: "Lax"
  ]

  setup do
    previous = Application.get_env(:mise, :public_url)
    on_exit(fn -> restore_public_url(previous) end)
    :ok
  end

  test "marks the cookie Secure when PUBLIC_URL is HTTPS" do
    Application.put_env(:mise, :public_url, Mise.PublicUrl.parse!("https://mise.example.com"))
    cookie = session_cookie()

    assert String.downcase(cookie) =~ "secure"
    assert String.downcase(cookie) =~ "httponly"
  end

  test "omits Secure for an HTTP public origin" do
    Application.put_env(:mise, :public_url, Mise.PublicUrl.parse!("http://localhost:4000"))
    cookie = session_cookie()

    refute String.downcase(cookie) =~ "secure"
  end

  defp restore_public_url(nil), do: Application.delete_env(:mise, :public_url)
  defp restore_public_url(public), do: Application.put_env(:mise, :public_url, public)

  defp session_cookie do
    conn =
      conn(:get, "/")
      |> Map.put(:secret_key_base, String.duplicate("a", 64))
      |> Session.call(@opts)
      |> Plug.Conn.fetch_session()
      |> Plug.Conn.put_session(:probe, "1")
      |> Plug.Conn.send_resp(200, "")

    conn |> Plug.Conn.get_resp_header("set-cookie") |> Enum.join("; ")
  end
end
