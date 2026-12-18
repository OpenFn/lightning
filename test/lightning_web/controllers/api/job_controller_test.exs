defmodule LightningWeb.API.JobControllerTest do
  use LightningWeb.ConnCase, async: true

  import LightningWeb.API.SpecHelpers
  import LightningWeb.ApiReadHelpers
  import Lightning.Factories
  import Lightning.JobsFixtures

  setup %{conn: conn} do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  describe "index" do
    setup [:assign_bearer_for_api, :create_project_for_current_user, :create_job]

    test "lists the project's jobs, on the nested route and the plain one", %{
      conn: conn,
      job: job
    } do
      for path <- [
            ~p"/api/projects/#{job.workflow.project_id}/jobs",
            ~p"/api/jobs"
          ] do
        assert conn |> get(path) |> json_response(200) |> Map.fetch!("data") == [
                 %{
                   "attributes" => %{"name" => "some name"},
                   "id" => job.id,
                   "links" => %{
                     "self" =>
                       "#{LightningWeb.Endpoint.url()}/api/jobs/#{job.id}"
                   },
                   "relationships" => %{},
                   "type" => "jobs"
                 }
               ]
      end
    end

    test "reads the number a page param starts with, and falls back to the default for one it can't read",
         %{conn: conn, project: project} do
      workflow = insert(:workflow, project: project)
      insert_list(11, :job, workflow: workflow)

      for {query, entries, page} <- [
            {"page=5abc&page_size=2.0", 2, %{"page" => "5", "page_size" => "2"}},
            {"page=abc&page_size=xyz", 10,
             %{"page" => "1", "page_size" => "10"}},
            {"page[]=2&page_size[]=2", 10,
             %{"page" => "1", "page_size" => "10"}},
            {"page=-1&page_size=0", 10, %{"page" => "1", "page_size" => "10"}}
          ] do
        assert %{"data" => data, "links" => %{"self" => self}} =
                 conn |> get("/api/jobs?" <> query) |> json_response(200)

        assert {length(data), URI.decode_query(URI.parse(self).query)} ==
                 {entries, page},
               query
      end
    end

    test "pagination links carry the project filter applied and nothing else",
         %{conn: conn, project: project} do
      for {path, request_path, query} <- [
            {~p"/api/jobs?#{%{project_id: project.id, page_size: 1, foo: "bar"}}",
             "/api/jobs", %{"project_id" => project.id}},
            {~p"/api/projects/#{project.id}/jobs?page_size=1&foo=bar",
             "/api/projects/#{project.id}/jobs", %{}},
            {~p"/api/jobs?page_size=1&foo=bar", "/api/jobs", %{}}
          ] do
        %{"links" => links} = conn |> get(path) |> json_response(200)

        for key <- ["self", "first"] do
          uri = URI.parse(links[key])
          assert uri.path == request_path

          assert URI.decode_query(uri.query) ==
                   Map.merge(query, %{"page" => "1", "page_size" => "1"})
        end
      end
    end
  end

  describe "at 2026-12-01" do
    @describetag api_version: "2026-12-01"
    setup [:assign_bearer_for_api, :create_project_for_current_user, :create_job]

    test "lists the project's jobs, with page links and no meta", %{
      conn: conn,
      job: job,
      project: project
    } do
      url = LightningWeb.Endpoint.url()

      for {path, page} <- [
            {~p"/api/projects/#{project.id}/jobs",
             "#{url}/api/projects/#{project.id}/jobs?page=1&page_size=10"},
            {~p"/api/jobs", "#{url}/api/jobs?page=1&page_size=10"}
          ] do
        conn = get(conn, path)

        assert json_response(conn, 200) == %{
                 "data" => [
                   %{
                     "type" => "jobs",
                     "id" => job.id,
                     "attributes" => %{"name" => "some name"},
                     "relationships" => %{},
                     "links" => %{"self" => "#{url}/api/jobs/#{job.id}"}
                   }
                 ],
                 "included" => [],
                 "links" => %{
                   "self" => page,
                   "first" => page,
                   "last" => page,
                   "next" => nil,
                   "prev" => nil
                 }
               }

        assert_spec_response(conn, 200)
      end
    end

    test "answers the job on its own route and the project's", %{
      conn: conn,
      job: job,
      project: project
    } do
      url = LightningWeb.Endpoint.url()

      for path <- [
            ~p"/api/jobs/#{job}",
            ~p"/api/projects/#{project.id}/jobs/#{job}"
          ] do
        conn = get(conn, path)

        assert json_response(conn, 200) == %{
                 "data" => %{
                   "type" => "jobs",
                   "id" => job.id,
                   "attributes" => %{"name" => "some name"},
                   "relationships" => %{},
                   "links" => %{"self" => "#{url}/api/jobs/#{job.id}"}
                 },
                 "included" => [],
                 "links" => %{"self" => url <> path}
               }

        assert_spec_response(conn, 200)
      end
    end
  end

  describe "show" do
    setup [:assign_bearer_for_api, :create_project_for_current_user, :create_job]

    test "answers the job, and links to it without the request's query", %{
      conn: conn,
      job: job
    } do
      url = "#{LightningWeb.Endpoint.url()}/api/jobs/#{job.id}"

      assert conn |> get(~p"/api/jobs/#{job}?foo=bar") |> json_response(200) ==
               %{
                 "data" => %{
                   "attributes" => %{"name" => "some name"},
                   "id" => job.id,
                   "links" => %{"self" => url},
                   "relationships" => %{},
                   "type" => "jobs"
                 },
                 "included" => [],
                 "links" => %{"self" => url}
               }
    end
  end

  describe "who may reach it" do
    setup [:assign_bearer_for_api, :create_project_for_current_user]

    test "a caller without permission gets the same 403 whether or not the job exists, a permitted one 404 or 400, and a member of a project scheduled for deletion 409",
         %{conn: member, project: project} do
      member
      |> who_may_read(project, "jobs", &create_job(%{project: &1}).job)
      |> assert_refusals()
    end
  end

  defp create_job(%{project: project}) do
    %{job: job} = workflow_job_fixture(project_id: project.id)
    %{job: job}
  end
end
