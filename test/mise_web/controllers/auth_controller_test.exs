defmodule MiseWeb.AuthControllerTest do
  use MiseWeb.ConnCase, async: false

  import Mise.AccountsFixtures

  alias Mise.Accounts

  describe "anonymous access" do
    test "the app root shows the public recipe home with a CSP header", %{conn: conn} do
      conn = get(conn, "/")
      assert html_response(conn, 200) =~ "Recipes from our kitchen"
      assert [policy] = get_resp_header(conn, "content-security-policy")
      assert policy =~ "default-src 'self'"
      assert policy =~ "frame-ancestors 'none'"
    end

    test "the sign-in page offers passkeys and authenticator codes", %{conn: conn} do
      conn = get(conn, ~p"/login")

      html = html_response(conn, 200)
      assert html =~ "Sign in with a passkey"
      assert html =~ "Authenticator code"
      assert html =~ "data-webauthn=\"login\""
    end

    test "shows the demo entry only in demo mode", %{conn: conn} do
      previous = Application.get_env(:mise, :demo_mode)

      on_exit(fn ->
        if is_nil(previous),
          do: Application.delete_env(:mise, :demo_mode),
          else: Application.put_env(:mise, :demo_mode, previous)
      end)

      Application.put_env(:mise, :demo_mode, true)

      conn = get(conn, ~p"/login")
      assert html_response(conn, 200) =~ "Explore demo"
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

    test "requires an email and code", %{conn: conn} do
      conn = post(conn, ~p"/login", %{})
      assert redirected_to(conn) == "/login"

      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~
               "Enter your email and authenticator code"
    end

    test "completes an OAuth second-factor challenge", %{conn: _conn} do
      {user, secret} = totp_fixture(user_fixture())

      conn =
        build_conn()
        |> Phoenix.ConnTest.init_test_session(%{pending_2fa_user_id: user.id})
        |> post(~p"/login/two-factor", %{"code" => totp_code(secret)})

      assert redirected_to(conn) == "/"

      conn = get(recycle(conn), "/")
      assert html_response(conn, 200) =~ user.display_name
    end

    test "rejects a second-factor challenge without a user or with a bad code", %{conn: conn} do
      conn = post(conn, ~p"/login/two-factor", %{"code" => "000000"})
      assert redirected_to(conn) == "/login"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Invalid authenticator code"

      conn = post(conn, ~p"/login/two-factor", %{})
      assert redirected_to(conn) == "/login"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Enter your authenticator code."

      {user, _secret} = totp_fixture(user_fixture())

      conn =
        build_conn()
        |> Phoenix.ConnTest.init_test_session(%{pending_2fa_user_id: user.id})
        |> post(~p"/login/two-factor", %{"code" => "000000"})

      assert redirected_to(conn) == "/login"
    end

    test "shows the two-factor screen for a pending OAuth sign-in", %{conn: _conn} do
      {user, _secret} = totp_fixture(user_fixture())

      conn =
        build_conn()
        |> Phoenix.ConnTest.init_test_session(%{pending_2fa_user_id: user.id})
        |> get(~p"/login")

      html = html_response(conn, 200)
      assert html =~ "Two-factor verification"
      assert html =~ user.email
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

    test "passkey sign-in with a challenge and malformed payload is rejected", %{conn: conn} do
      conn = post(conn, ~p"/auth/passkey/options", %{})
      assert %{"publicKey" => _public_key} = json_response(conn, 200)

      conn = post(recycle(conn), ~p"/auth/passkey/login", %{"userHandle" => "not-base64!"})
      assert json_response(conn, 401)["error"] =~ "Passkey sign-in failed"
    end

    test "malformed passkey registration is rejected", %{conn: conn} do
      conn =
        conn
        |> log_in(user_fixture())
        |> post(~p"/settings/passkeys", %{})

      assert json_response(conn, 422)["error"] =~ "Passkey registration failed"
    end

    test "invalid attestation after a challenge is rejected", %{conn: conn} do
      conn = log_in(conn, user_fixture())
      conn = post(conn, ~p"/settings/passkeys/options", %{})
      assert %{"publicKey" => _public_key} = json_response(conn, 200)

      conn =
        post(recycle(conn), ~p"/settings/passkeys", %{
          "response" => %{"attestationObject" => "bad", "clientDataJSON" => "bad"}
        })

      assert json_response(conn, 422)["error"] =~ "Passkey registration failed"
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

    test "a configured provider redirects to the provider", %{conn: conn} do
      previous = Application.get_env(:mise, :oauth)

      on_exit(fn ->
        if is_nil(previous),
          do: Application.delete_env(:mise, :oauth),
          else: Application.put_env(:mise, :oauth, previous)
      end)

      Application.put_env(:mise, :oauth,
        github: [
          client_id: "test-client",
          client_secret: "test-secret",
          redirect_uri: "http://localhost:4000/auth/github/callback"
        ]
      )

      conn = get(conn, "/auth/github")
      location = redirected_to(conn)
      assert location =~ "github.com/login/oauth/authorize"
      assert location =~ "client_id=test-client"
      assert get_session(conn, :oauth_session_params)
    end

    test "an unconfigured provider callback is refused", %{conn: conn} do
      conn = get(conn, "/auth/github/callback?code=abc&state=def")
      assert redirected_to(conn) == "/login"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Sign-in with that provider failed"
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
