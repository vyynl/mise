// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// You can include dependencies in two ways.
//
// The simplest option is to put them in assets/vendor and
// import them using relative paths:
//
//     import "../vendor/some-package.js"
//
// Alternatively, you can `npm install some-package --prefix assets` and import
// them using a path starting with the package name:
//
//     import "some-package"
//
// If you have dependencies that try to import CSS, esbuild will generate a separate `app.css` file.
// To load it, simply add a second `<link>` to your `root.html.heex` file.

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
// WebAuthn passkey ceremonies (login + registration).
import "./webauthn"
// Offline shopping outbox (IndexedDB queue) and connection indicator.
import {ShoppingOutbox, ConnectionStatus} from "./offline"
// Service worker registration and sign-out cleanup of device-scoped state.
import {registerServiceWorker, installLogoutCleanup} from "./pwa"
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/mise"
import topbar from "../vendor/topbar"

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks: {...colocatedHooks, ShoppingOutbox, ConnectionStatus},
})

// Show progress bar on live navigation and form submits
topbar.config({barColors: {0: "#29d"}, shadowColor: "rgba(0, 0, 0, .3)"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

// connect if there are any LiveViews on the page
liveSocket.connect()

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

// PWA: cache the static shell; clear device state on sign-out.
registerServiceWorker()
installLogoutCleanup()

// The More drawer and user menu are local UI: toggle/close them in the next
// frame without a server round-trip.
const moreDrawer = () => document.getElementById("more-drawer")

window.addEventListener("phx:toggle-more", () => {
  const drawer = moreDrawer()
  if (!drawer) return
  drawer.checked = !drawer.checked
  syncMoreExpanded()
})

const syncMoreExpanded = () => {
  const open = Boolean(moreDrawer() && moreDrawer().checked)
  document.querySelectorAll("[aria-controls='more-drawer']").forEach((button) => {
    button.setAttribute("aria-expanded", String(open))
  })

  const panel = document.getElementById("more-drawer-panel")
  if (panel) {
    panel.inert = !open
    panel.setAttribute("aria-hidden", String(!open))
  }
}

document.addEventListener("change", (event) => {
  if (event.target && event.target.id === "more-drawer") syncMoreExpanded()
})

window.addEventListener("phx:page-loading-stop", syncMoreExpanded)
syncMoreExpanded()

window.addEventListener("phx:close-more", () => {
  const drawer = moreDrawer()
  if (drawer) drawer.checked = false
  syncMoreExpanded()
})

window.addEventListener("phx:close-menus", () => {
  document.querySelectorAll("details.dropdown[open]").forEach((details) => {
    details.open = false
  })
})

// Native <dialog> drawers: JS.show does not call showModal, so bridge the
// open/close commands explicitly. The browser keeps the focus trap and Escape.
window.addEventListener("phx:open-dialog", (event) => {
  const dialog = document.getElementById(event.detail.id)
  if (dialog && !dialog.open) dialog.showModal()
})

window.addEventListener("phx:close-dialog", (event) => {
  const dialog = document.getElementById(event.detail.id)
  if (dialog && dialog.open) dialog.close()
})

// Close an open slot-editor dialog only after the server confirmed the save.
window.addEventListener("phx:slot-saved", () => {
  document.querySelectorAll("dialog[open]").forEach(dialog => dialog.close())
})

// Keep the accessible theme toggle's pressed state in sync with the attribute
// the root layout applies before paint. Feedback is local and instant.
const syncThemeButtons = () => {
  const root = document.documentElement
  const source = root.getAttribute("data-theme-source") || "system"
  const current = source === "system" ? "system" : root.getAttribute("data-theme")

  document.querySelectorAll("[data-theme-option]").forEach(button => {
    const active = button.dataset.themeOption === current
    button.setAttribute("aria-pressed", active ? "true" : "false")
    button.classList.toggle("bg-base-100", active)
    button.classList.toggle("shadow-sm", active)
  })
}

syncThemeButtons()
window.addEventListener("phx:set-theme", () => setTimeout(syncThemeButtons, 0))
window.addEventListener("phx:page-loading-stop", syncThemeButtons)
new MutationObserver(syncThemeButtons).observe(document.documentElement, {
  attributes: true,
  attributeFilter: ["data-theme", "data-theme-source"]
})

// The lines below enable quality of life phoenix_live_reload
// development features:
//
//     1. stream server logs to the browser console
//     2. click on elements to jump to their definitions in your code editor
//
if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ({detail: reloader}) => {
    // Enable server log streaming to client.
    // Disable with reloader.disableServerLogs()
    reloader.enableServerLogs()

    // Open configured PLUG_EDITOR at file:line of the clicked element's HEEx component
    //
    //   * click with "c" key pressed to open at caller location
    //   * click with "d" key pressed to open at function component definition location
    let keyDown
    window.addEventListener("keydown", e => keyDown = e.key)
    window.addEventListener("keyup", _e => keyDown = null)
    window.addEventListener("click", e => {
      if(keyDown === "c"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtCaller(e.target)
      } else if(keyDown === "d"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtDef(e.target)
      }
    }, true)

    window.liveReloader = reloader
  })
}
