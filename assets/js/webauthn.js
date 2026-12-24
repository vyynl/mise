// WebAuthn ceremonies for passkey sign-in and registration.
// The server owns challenge generation and verification; this file only
// translates the browser's ArrayBuffers to base64url JSON.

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

async function register(button) {
  if (!window.isSecureContext) {
    return showError(button, "Passkeys require HTTPS (or localhost). Use an authenticator code instead.")
  }

  if (!window.PublicKeyCredential) {
    return showError(button, "This browser does not support passkeys.")
  }

  try {
    const {publicKey} = await postJson(button.dataset.optionsUrl)
    publicKey.challenge = base64url.decode(publicKey.challenge)
    publicKey.user.id = base64url.decode(publicKey.user.id)
    publicKey.excludeCredentials = (publicKey.excludeCredentials || []).map((credential) => ({
      ...credential,
      id: base64url.decode(credential.id)
    }))

    const credential = await navigator.credentials.create({publicKey})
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
    showError(button, error.message || "Passkey registration failed.")
  }
}

async function login(button) {
  if (!window.isSecureContext) {
    return showError(button, "Passkeys require HTTPS (or localhost). Use an authenticator code instead.")
  }

  if (!window.PublicKeyCredential) {
    return showError(button, "This browser does not support passkeys. Use an authenticator code instead.")
  }

  try {
    const {publicKey} = await postJson(button.dataset.optionsUrl)
    publicKey.challenge = base64url.decode(publicKey.challenge)
    publicKey.allowCredentials = (publicKey.allowCredentials || []).map((credential) => ({
      ...credential,
      id: base64url.decode(credential.id)
    }))

    const credential = await navigator.credentials.get({publicKey})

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
    showError(button, error.message || "Passkey sign-in failed.")
  }
}

document.addEventListener("click", (event) => {
  const button = event.target.closest("[data-webauthn]")
  if (!button) return

  event.preventDefault()

  if (button.dataset.webauthn === "login") login(button)
  if (button.dataset.webauthn === "register") register(button)
})
