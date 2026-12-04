defmodule LightningWeb.Plugs.CSRFProtectionWithFallbackTest do
  # Requests go through the real router with CSRF checks turned back on;
  # Phoenix.ConnTest skips them by default.
  use LightningWeb.ConnCase, async: true

  import Lightning.Factories

  @expired "This form has expired. Please try again."

  setup %{conn: conn} do
    %{conn: put_private(conn, :plug_skip_csrf_protection, false)}
  end

  describe "a form submitted with a stale token" do
    setup :register_and_log_in_user

    # What a browser sends for an HTML form. Map params in tests otherwise go
    # out as multipart/mixed, which no browser form uses.
    setup %{conn: conn} do
      %{
        conn:
          put_req_header(
            conn,
            "content-type",
            "application/x-www-form-urlencoded"
          )
      }
    end

    test "goes back to the page it was submitted from", %{conn: conn} do
      conn =
        conn
        |> put_req_header("referer", "http://www.example.com/users/two-factor")
        |> post("/users/two-factor", %{
          "_csrf_token" => "stale",
          "user" => %{"code" => "123456"}
        })

      assert redirected_to(conn) == "/users/two-factor"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == @expired
    end

    test "keeps the query string of the page it came from", %{conn: conn} do
      conn =
        conn
        |> put_req_header(
          "referer",
          "http://www.example.com/users/two-factor?step=2"
        )
        |> post("/users/two-factor", %{"_csrf_token" => "stale"})

      assert redirected_to(conn) == "/users/two-factor?step=2"
    end

    test "never follows a referer from another site", %{conn: conn} do
      conn =
        conn
        |> put_req_header("referer", "https://evil.example.org/phish")
        |> post("/users/two-factor", %{"_csrf_token" => "stale"})

      assert redirected_to(conn) == "/users/log_in"
    end

    test "goes to log in when there is no referer", %{conn: conn} do
      conn = post(conn, "/users/two-factor", %{"_csrf_token" => "stale"})

      assert redirected_to(conn) == "/users/log_in"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == @expired
    end
  end

  describe "a JSON request with a stale token" do
    setup :register_and_log_in_user

    test "still gets a 403 rather than a redirect", %{conn: conn, user: user} do
      project = insert(:project, project_users: [%{user: user, role: :owner}])
      workflow = insert(:simple_workflow, project: project)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put_req_header("x-csrf-token", "stale")

      assert_error_sent 403, fn ->
        post(
          conn,
          "/projects/#{project.id}/workflows/#{workflow.id}/runs",
          Jason.encode!(%{})
        )
      end
    end
  end
end
