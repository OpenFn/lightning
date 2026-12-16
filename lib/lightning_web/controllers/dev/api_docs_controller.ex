defmodule LightningWeb.Dev.ApiDocsController do
  @moduledoc """
  Renders the OpenAPI spec with Scalar, for browsing the API in development.
  """
  use LightningWeb, :controller

  @page """
  <!doctype html>
  <html>
    <head>
      <title>Lightning API</title>
      <meta charset="utf-8" />
      <meta name="viewport" content="width=device-width, initial-scale=1" />
    </head>
    <body>
      <div id="app"></div>
      <script
        src="https://cdn.jsdelivr.net/npm/@scalar/api-reference@1.88.1/dist/browser/standalone.js"
        integrity="sha384-/+P8jAh6vXrxoFm7hw4aezGHEyd1vRk5Q6zlQPwIkx+pM359uX7HyU9Js/ZnaqQb"
        crossorigin="anonymous"
      ></script>
      <script>
        Scalar.createApiReference("#app", {
          url: "/api/openapi.yaml",
          showDeveloperTools: "never",
          agent: { disabled: true },
        });
      </script>
    </body>
  </html>
  """

  def show(conn, _params), do: html(conn, @page)
end
