defmodule MiseWeb.ConnCase do
  @moduledoc """
  This module defines the test case to be used by
  tests that require setting up a connection.

  Such tests rely on `Phoenix.ConnTest` and also
  import other functionality to make it easier
  to build common data structures and query the data layer.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use MiseWeb.ConnCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      # The default endpoint for testing
      @endpoint MiseWeb.Endpoint

      use MiseWeb, :verified_routes

      # Import conveniences for testing with connections
      import Plug.Conn
      import Phoenix.ConnTest
      import MiseWeb.ConnCase
      import Mise.AccountsFixtures
    end
  end

  setup tags do
    Mise.DataCase.setup_sandbox(tags)
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end

  @doc """
  Puts a valid session token for `user` on the connection.

  Works for dead views and LiveViews (the LiveView test helpers copy the
  connection's session into the socket).
  """
  def log_in(conn, user) do
    token = Mise.AccountsFixtures.session_token_fixture(user)
    Phoenix.ConnTest.init_test_session(conn, %{user_token: token})
  end
end
