defmodule MiseWeb.Plugs.TransportSecurityTest do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias MiseWeb.Plugs.TransportSecurity

  setup do
    previous = Application.get_env(:mise, :public_url)
    on_exit(fn -> restore(previous) end)
    :ok
  end

  test "sends HSTS for an HTTPS public origin" do
    Application.put_env(:mise, :public_url, Mise.PublicUrl.parse!("https://mise.example.com"))

    conn = TransportSecurity.call(conn(:get, "/"), [])

    assert get_resp_header(conn, "strict-transport-security") == ["max-age=31536000"]
  end

  test "does not send HSTS for an HTTP public origin" do
    Application.put_env(:mise, :public_url, Mise.PublicUrl.parse!("http://localhost:4000"))

    conn = TransportSecurity.call(conn(:get, "/"), [])

    assert get_resp_header(conn, "strict-transport-security") == []
  end

  defp restore(nil), do: Application.delete_env(:mise, :public_url)
  defp restore(public), do: Application.put_env(:mise, :public_url, public)
end
