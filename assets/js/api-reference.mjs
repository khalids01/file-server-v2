const reference = document.getElementById("api-reference")

if (reference) {
  import("https://cdn.jsdelivr.net/npm/@scalar/api-reference@1.88.0/esm.js")
    .then(({createApiReference}) => createApiReference(reference, {
      url: reference.dataset.specUrl,
      theme: "kepler",
      documentDownloadType: "none",
      showDeveloperTools: "never",
      persistAuth: true,
      telemetry: false,
      agent: {disabled: true},
      customFetch(input, init) {
        const url = new URL(input instanceof Request ? input.url : input, window.location.href)
        if (url.origin !== window.location.origin) {
          return Promise.reject(new Error("The request tester only connects to this File Server."))
        }

        const headers = new Headers(init?.headers ?? (input instanceof Request ? input.headers : undefined))
        if (url.pathname.startsWith("/api/v2/")) {
          headers.set("x-file-server-docs", "scalar")
        }

        return fetch(input, {...init, headers, credentials: "omit", redirect: "error"})
      },
    }))
    .then(() => document.getElementById("api-reference-fallback")?.remove())
    .catch(() => {
      const status = document.getElementById("api-reference-status")
      if (status) status.textContent = "Could not load the interactive API reference."
    })
}
