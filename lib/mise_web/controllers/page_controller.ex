defmodule MiseWeb.PageController do
  use MiseWeb, :controller

  def home(conn, _params) do
    render(conn, :home)
  end
end
