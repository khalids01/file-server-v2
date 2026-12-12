defmodule AppWeb.DocsHTML do
  use AppWeb, :html

  def index(assigns) do
    ~H"""
    <main id="api-reference" data-spec-url={~p"/docs/openapi.yaml"}>
      <div class="mx-auto max-w-2xl px-6 py-12">
        <h1 class="mb-4 text-2xl font-semibold">File Server API</h1>
        <p id="api-reference-status" role="status">Loading API reference…</p>
        <.link href={~p"/docs/openapi.yaml"} class="mt-4 inline-block underline">
          OpenAPI specification
        </.link>
      </div>
    </main>
    """
  end
end
