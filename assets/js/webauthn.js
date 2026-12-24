// WebAuthn ceremonies for passkey sign-in and registration.
// The server owns challenge generation and verification; this file only
// translates the browser's ArrayBuffers to base64url JSON.
//
// Options are prefetched when the page loads so the click handler can call
// navigator.credentials.create/get without awaiting a network request first.
// Safari (especially iOS) drops transient user activation across an await and
// rejects the passkey prompt otherwise.

const base64url = {
  encode(buffer) {
    const bytes = new Uint8Array(buffer)
    let binary = ""
    for (let i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i])
    return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "")
  },
  decode(value) {
    const padded = value.replace(/-/g, "+").replace(/_/g, "/") + "=".repeat((4 - (value.length % 4)) % 4)
    const binary = atob(padded)
    const bytes = new Uint8Array(binary.length)
    for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i)
    return bytes.buffer
  }
}

const OPTIONS_TTL_MS = 90_000
const csrfToken = () => document.querySelector("meta[name='csrf-token']")?.getAttribute("content")

async function postJson(url, body) {
  const response = await fetch(url, {
    method: "POST",
    credentials: "same-origin",
    headers: {"content-type": "application/json", "x-csrf-token": csrfToken()},
    body: JSON.stringify(body || {})
  })

  const data = await response.json().catch(() => ({}))
  if (!response.ok) throw new Error(data.error || "Request failed")
  return data
}

function showError(button, message) {
  const container = button.closest("[data-webauthn-scope]") || document
  const error = container.querySelector("[data-webauthn-error]")

  if (error) {
    error.textContent = message
    error.hidden = false
  } else {
    window.alert(message)
  }
}

function clearError(button) {
  const container = button.closest("[data-webauthn-scope]") || document
  const error = container.querySelector("[data-webauthn-error]")
  if (error) error.hidden = true
}

function preparePublicKey(data) {
  const publicKey = data && data.publicKey
  if (!publicKey || !publicKey.challenge) throw new Error("Passkey options were not returned.")

  publicKey.challenge = base64url.decode(publicKey.challenge)

  if (publicKey.user && publicKey.user.id) {
    publicKey.user.id = base64url.decode(publicKey.user.id)
  }

  if (Array.isArray(publicKey.excludeCredentials)) {
    publicKey.excludeCredentials = publicKey.excludeCredentials.map((credential) => ({
      ...credential,
      id: base64url.decode(credential.id)
    }))
  }

  if (Array.isArray(publicKey.allowCredentials) && publicKey.allowCredentials.length > 0) {
    publicKey.allowCredentials = publicKey.allowCredentials.map((credential) => ({
      ...credential,
      id: base64url.decode(credential.id)
    }))
  } else {
    // Omit the empty list rather than sending [] for discoverable credentials.
    delete publicKey.allowCredentials
  }

  return publicKey
}

function prepareOptions(button) {
  if (!button || !button.dataset.optionsUrl) return Promise.resolve(null)

  const request = postJson(button.dataset.optionsUrl)
    .then((data) => {
      const publicKey = preparePublicKey(data)
      button._webauthnOptions = publicKey
      button._webauthnOptionsAt = Date.now()
      return publicKey
    })
    .catch((error) => {
      button._webauthnOptions = null
      button._webauthnOptionsAt = 0
      throw error
    })

  button._webauthnOptionsRequest = request
  return request
}

function prepareAll() {
  document.querySelectorAll("[data-webauthn]").forEach((button) => {
    if (!button._webauthnOptions) prepareOptions(button).catch(() => {})
  })
}

function refreshIfStale(button) {
  if (!button._webauthnOptionsAt) return
  if (Date.now() - button._webauthnOptionsAt > OPTIONS_TTL_MS) {
    prepareOptions(button).catch(() => {})
  }
}

function friendlyError(error, fallback) {
  if (!error) return fallback
  if (error.name === "NotAllowedError" || error.name === "AbortError") {
    return "Passkey prompt was cancelled or timed out. Try again."
  }
  if (error.name === "NotSupportedError") {
    return "This device could not use a passkey here. Try an authenticator code or another device."
  }
  if (error.name === "SecurityError") {
    return "Passkeys require HTTPS on the same site. Use an authenticator code instead."
  }
  return error.message || fallback
}

function freshOptions(button) {
  const publicKey = button._webauthnOptions
  if (!publicKey) return null
  if (Date.now() - button._webauthnOptionsAt > OPTIONS_TTL_MS) return null
  return publicKey
}

async function register(button, publicKey) {
  clearError(button)

  if (!window.isSecureContext) {
    return showError(button, "Passkeys require HTTPS (or localhost). Use an authenticator code instead.")
  }

  if (!window.PublicKeyCredential) {
    return showError(button, "This browser does not support passkeys.")
  }

  let credential
  try {
    credential = await navigator.credentials.create({publicKey})
  } catch (error) {
    // The server challenge is still valid after a cancelled prompt.
    showError(button, friendlyError(error, "Passkey registration failed."))
    return
  }

  try {
    const transports = credential.response.getTransports ? credential.response.getTransports() : []

    const result = await postJson(button.dataset.verifyUrl, {
      id: credential.id,
      rawId: base64url.encode(credential.rawId),
      type: credential.type,
      name: button.dataset.passkeyName || "Passkey",
      response: {
        attestationObject: base64url.encode(credential.response.attestationObject),
        clientDataJSON: base64url.encode(credential.response.clientDataJSON),
        transports
      }
    })

    window.location.assign(result.redirect || window.location.href)
  } catch (error) {
    button._webauthnOptions = null
    button._webauthnOptionsAt = 0
    prepareOptions(button).catch(() => {})
    showError(button, error.message || "Passkey registration failed.")
  }
}

async function login(button, publicKey) {
  clearError(button)

  if (!window.isSecureContext) {
    return showError(button, "Passkeys require HTTPS (or localhost). Use an authenticator code instead.")
  }

  if (!window.PublicKeyCredential) {
    return showError(button, "This browser does not support passkeys. Use an authenticator code instead.")
  }

  let credential
  try {
    credential = await navigator.credentials.get({publicKey})
  } catch (error) {
    showError(button, friendlyError(error, "Passkey sign-in failed."))
    return
  }

  try {
    const result = await postJson(button.dataset.verifyUrl, {
      id: credential.id,
      rawId: base64url.encode(credential.rawId),
      type: credential.type,
      userHandle: credential.response.userHandle
        ? base64url.encode(credential.response.userHandle)
        : null,
      response: {
        authenticatorData: base64url.encode(credential.response.authenticatorData),
        clientDataJSON: base64url.encode(credential.response.clientDataJSON),
        signature: base64url.encode(credential.response.signature)
      }
    })

    window.location.assign(result.redirect || "/")
  } catch (error) {
    button._webauthnOptions = null
    button._webauthnOptionsAt = 0
    prepareOptions(button).catch(() => {})
    showError(button, error.message || "Passkey sign-in failed.")
  }
}

document.addEventListener("click", (event) => {
  const button = event.target.closest("[data-webauthn]")
  if (!button) return

  event.preventDefault()
  clearError(button)

  const options = freshOptions(button)

  if (!options) {
    prepareOptions(button).catch(() => {})
    showError(button, "Getting passkey options ready — tap again in a moment.")
    return
  }

  if (button.dataset.webauthn === "login") login(button, options)
  if (button.dataset.webauthn === "register") register(button, options)
})

document.addEventListener("visibilitychange", () => {
  if (document.visibilityState === "visible") {
    document.querySelectorAll("[data-webauthn]").forEach((button) => refreshIfStale(button))
  }
})

window.addEventListener("focus", () => {
  document.querySelectorAll("[data-webauthn]").forEach((button) => {
    if (!button._webauthnOptions) prepareOptions(button).catch(() => {})
    else refreshIfStale(button)
  })
})

window.addEventListener("phx:page-loading-stop", prepareAll)

if (document.readyState === "loading") {
  document.addEventListener("DOMContentLoaded", prepareAll)
} else {
  prepareAll()
}
