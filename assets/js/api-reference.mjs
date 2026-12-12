const reference = document.getElementById("api-reference")

if (reference) {
  import("https://cdn.jsdelivr.net/npm/@scalar/api-reference@1.88.0/esm.js")
    .then(({createApiReference}) => createApiReference(reference, {
      url: reference.dataset.specUrl,
      hideTestRequestButton: true,
      persistAuth: false,
      agent: {disabled: true},
    }))
    .catch(() => {
      document.getElementById("api-reference-status").textContent =
        "Could not load the interactive reference. Open the specification below."
    })
}
