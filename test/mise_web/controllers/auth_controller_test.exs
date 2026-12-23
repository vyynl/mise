defmodule MiseWeb.AuthControllerTest do
  use MiseWeb.ConnCase, async: false

  import Mise.AccountsFixtures

  alias Mise.Accounts

  describe "anonymous access" do
    test "the app root shows the public recipe home", %{conn: conn} do
      conn = get(conn, "/")
      assert html_response(conn, 200) =~ "Recipes from our kitchen"
    end

    test "the sign-in page offers passkeys and authenticator codes", %{conn: conn} do
      conn = get(conn, ~p"/login")

      html = html_response(conn, 200)
      assert html =~ "Sign in with a passkey"
      assert html =~ "Authenticator code"
      assert html =~ "data-webauthn=\"login\""
    end
  end

  describe "setup links" do
    test "sign a new user in once and land on security settings", %{conn: conn} do
      user = admin_fixture()
      token = setup_token_fixture(user)

      conn = get(conn, "/setup/#{token}")
      assert redirected_to(conn) == "/settings/security"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Add a passkey"

      conn = get(recycle(conn), "/settings/security")
      assert html_response(conn, 200) =~ "Security"
    end

    test "cannot be replayed", %{conn: conn} do
      user = admin_fixture()
      token = setup_token_fixture(user)

      _first = get(conn, "/setup/#{token}")

      conn = get(build_conn(), "/setup/#{token}")
      assert redirected_to(conn) == "/login"

      conn = get(recycle(conn), "/login")
      assert html_response(conn, 200) =~ "invalid or has expired"
    end
  end

  describe "TOTP sign-in" do
    test "issues a session for a valid code", %{conn: conn} do
      {user, secret} = totp_fixture(user_fixture())

      conn = post(conn, ~p"/login", %{email: user.email, code: totp_code(secret)})
      assert redirected_to(conn) == "/"

      conn = get(recycle(conn), "/")
      assert html_response(conn, 200) =~ user.display_name
    end

    test "rejects an invalid code without revealing whether the email exists", %{conn: conn} do
      user = user_fixture()

      conn = post(conn, ~p"/login", %{email: user.email, code: "000000"})
      assert redirected_to(conn) == "/login"

      conn = get(recycle(conn), ~p"/login")
      assert html_response(conn, 200) =~ "Invalid email or authenticator code"

      conn = post(build_conn(), ~p"/login", %{email: "nobody@example.com", code: "000000"})
      assert redirected_to(conn) == "/login"
    end

    test "rejects users without TOTP enrolled", %{conn: conn} do
      user = user_fixture()

      conn = post(conn, ~p"/login", %{email: user.email, code: "123456"})
      assert redirected_to(conn) == "/login"
    end
  end

  describe "sessions" do
    test "logout revokes the token and the session", %{conn: conn} do
      user = user_fixture()

      conn =
        conn
        |> log_in(user)
        |> delete(~p"/logout")

      assert redirected_to(conn) == "/login"
      conn = get(recycle(conn), "/")
      assert html_response(conn, 200) =~ "Recipes from our kitchen"
      refute html_response(conn, 200) =~ user.display_name
    end
  end

  describe "passkey endpoints" do
    test "registration options require authentication", %{conn: conn} do
      conn = post(conn, ~p"/settings/passkeys/options", %{})
      assert redirected_to(conn) == "/login"
    end

    test "registration options return a challenge to a signed-in user", %{conn: conn} do
      user = user_fixture()

      conn =
        conn
        |> log_in(user)
        |> post(~p"/settings/passkeys/options", %{})

      assert %{"publicKey" => public_key} = json_response(conn, 200)
      assert is_binary(public_key["challenge"])
      assert public_key["rp"]["name"] == "Mise"
    end

    test "malformed passkey sign-in is rejected", %{conn: conn} do
      conn = post(conn, ~p"/auth/passkey/login", %{})
      assert json_response(conn, 401)["error"] =~ "Passkey sign-in failed"
    end

    test "passkey login options are public and set a challenge", %{conn: conn} do
      conn = post(conn, ~p"/auth/passkey/options", %{})
      assert %{"publicKey" => public_key} = json_response(conn, 200)
      assert public_key["allowCredentials"] == []
    end
  end

  describe "admin surface" do
    test "requires sign-in", %{conn: conn} do
      conn = get(conn, ~p"/admin/users")
      assert redirected_to(conn) == "/login"
    end

    test "is closed to members", %{conn: conn} do
      conn =
        conn
        |> log_in(user_fixture())
        |> get(~p"/admin/users")

      assert redirected_to(conn) == "/"
    end

    test "is open to administrators", %{conn: conn} do
      conn =
        conn
        |> log_in(admin_fixture())
        |> get(~p"/admin/users")

      html = html_response(conn, 200)
      assert html =~ "Household"
      assert html =~ "Add a user"
    end
  end

  describe "OAuth" do
    test "an unconfigured provider is refused", %{conn: conn} do
      conn = get(conn, "/auth/github")
      assert redirected_to(conn) == "/login"

      conn = get(recycle(conn), ~p"/login")
      assert html_response(conn, 200) =~ "not configured"
    end

    test "unknown provider names are refused", %{conn: conn} do
      conn = get(conn, "/auth/gitlab")
      assert redirected_to(conn) == "/login"
      refute Accounts.get_user_by_email("gitlab@example.com")
    end
  end

  describe "rate limiting" do
    test "blocks repeated login attempts from one peer", %{conn: _conn} do
      Application.put_env(:mise, :rate_limit_enabled, true)
      on_exit(fn -> Application.put_env(:mise, :rate_limit_enabled, false) end)

      peer = {203, 0, 113, 42}
      params = %{email: "nobody@example.com", code: "000000"}

      statuses =
        Enum.map(1..25, fn _attempt ->
          build_conn()
          |> Map.put(:remote_ip, peer)
          |> post(~p"/login", params)
          |> Map.fetch!(:status)
        end)

      assert 429 in statuses
    end

    test "does not split the bucket on a forged forwarding header", %{conn: _conn} do
      Application.put_env(:mise, :rate_limit_enabled, true)
      on_exit(fn -> Application.put_env(:mise, :rate_limit_enabled, false) end)

      peer = {203, 0, 113, 43}
      params = %{email: "nobody@example.com", code: "000000"}

      statuses =
        Enum.map(1..25, fn attempt ->
          build_conn()
          |> Map.put(:remote_ip, peer)
          |> put_req_header("cf-connecting-ip", "198.51.100.#{attempt}")
          |> post(~p"/login", params)
          |> Map.fetch!(:status)
        end)

      assert 429 in statuses
    end
  end
end
