defmodule AppWeb.DocsHTML do
  use AppWeb, :html

  def index(assigns) do
    ~H"""
    <main id="api-reference" data-spec-url={~p"/docs/openapi.yaml"} aria-label="File Server API">
      <div id="api-reference-fallback" class="mx-auto max-w-2xl px-6 py-8">
        <p id="api-reference-status" role="status">Loading API reference…</p>
        <.link href={~p"/docs/agent-guide.md"} class="mt-3 inline-block underline">
          Agent integration guide
        </.link>
      </div>
    </main>
    """
  end
end
