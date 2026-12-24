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
// Drag-to-reorder rows on the recipe import review.
import IngredientReorder from "./ingredient_reorder"
// Live Markdown block editor with formatting buttons and table blocks.
import {MarkdownEditor} from "./markdown_editor"
// Optional camera barcode scanning with a manual-entry fallback.
import BarcodeScanner from "./barcode_scanner"
// Service worker registration and sign-out cleanup of device-scoped state.
import {registerServiceWorker, installLogoutCleanup} from "./pwa"
// Shared pointer-origin highlights and result swap transitions.
import {installUiPolish} from "./ui_polish"
// Page navigation bloom using the shared theme-wave View Transition.
import {createPageBloom} from "./page_bloom"
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/mise"
import topbar from "../vendor/topbar"

// Keep the chat log pinned to the newest message without yanking the view when
// the reader has scrolled up to read history.
const ChatScroll = {
  mounted() {
    this.scrollToBottom()
  },
  updated() {
    const distance = this.el.scrollHeight - this.el.scrollTop - this.el.clientHeight
    if (distance < 120) this.scrollToBottom()
  },
  scrollToBottom() {
    this.el.scrollTop = this.el.scrollHeight
  },
}

// Growing chat composer: Enter sends, Shift+Enter inserts a line break and
// continues Markdown list markers (bullets and numbered items).
const ChatComposer = {
  mounted() {
    this.form = this.el.form
    this.maxHeight = 160

    this.resize = () => {
      this.el.style.height = "auto"
      const next = Math.min(this.el.scrollHeight + 2, this.maxHeight)
      this.el.style.height = `${Math.max(next, 44)}px`
      this.el.style.overflowY = this.el.scrollHeight > this.maxHeight ? "auto" : "hidden"
    }

    this.onInput = () => this.resize()

    this.onKeyDown = (event) => {
      if (event.key !== "Enter" || event.isComposing || event.keyCode === 229) return

      if (!event.shiftKey) {
        if (event.ctrlKey || event.metaKey || event.altKey) return
        event.preventDefault()
        this.submit()
        return
      }

      this.continueList(event)
    }

    this.onSubmit = () => {
      const hadFocus = document.activeElement === this.el
      window.setTimeout(() => {
        if (!this.el.isConnected) return
        this.el.value = ""
        this.resize()
        if (hadFocus) this.el.focus()
      }, 0)
    }

    this.el.addEventListener("input", this.onInput)
    this.el.addEventListener("keydown", this.onKeyDown)
    if (this.form) this.form.addEventListener("submit", this.onSubmit)
    this.resize()
  },

  updated() {
    if (this.resize) this.resize()
  },

  destroyed() {
    this.el.removeEventListener("input", this.onInput)
    this.el.removeEventListener("keydown", this.onKeyDown)
    if (this.form) this.form.removeEventListener("submit", this.onSubmit)
  },

  submit() {
    if (!this.form || this.el.value.trim() === "") return
    const button = this.form.querySelector('button[type="submit"]')
    if (button && button.disabled) return
    this.form.requestSubmit(button || undefined)
  },

  continueList(event) {
    const value = this.el.value
    const start = this.el.selectionStart
    const end = this.el.selectionEnd
    const lineStart = value.lastIndexOf("\n", start - 1) + 1
    const nextBreak = value.indexOf("\n", start)
    const lineEnd = nextBreak === -1 ? value.length : nextBreak
    const line = value.slice(lineStart, lineEnd)
    const unordered = /^(\s*)([-*+]) (.*)$/.exec(line)
    const ordered = /^(\s*)(\d+)([.)]) (.*)$/.exec(line)

    if (!unordered && !ordered) return
    event.preventDefault()

    if (unordered) {
      const [, indent, marker, content] = unordered
      if (content.trim() === "") {
        this.el.setRangeText(`\n${indent}`, lineStart, lineEnd, "end")
      } else {
        this.el.setRangeText(`\n${indent}${marker} `, start, end, "end")
      }
    } else {
      const [, indent, number, delimiter, content] = ordered
      if (content.trim() === "") {
        this.el.setRangeText(`\n${indent}`, lineStart, lineEnd, "end")
      } else {
        const next = Number.parseInt(number, 10) + 1
        this.el.setRangeText(`\n${indent}${next}${delimiter} `, start, end, "end")
      }
    }

    this.resize()
  },
}

const CopyLink = {
  mounted() {
    this.label = this.el.querySelector("[data-copy-label]")
    this.original = this.label ? this.label.textContent : null
    this.timer = null

    this.onClick = async () => {
      const url = this.el.dataset.copyUrl
      if (!url) return

      try {
        await this.copy(url)
        this.flash("Copied")
      } catch (_error) {
        this.flash("Copy failed")
      }
    }

    this.el.addEventListener("click", this.onClick)
  },

  async copy(url) {
    if (navigator.clipboard && window.isSecureContext) {
      return navigator.clipboard.writeText(url)
    }

    const input = document.createElement("textarea")
    input.value = url
    input.setAttribute("readonly", "")
    input.style.position = "fixed"
    input.style.opacity = "0"
    document.body.appendChild(input)
    input.select()
    const copied = document.execCommand("copy")
    document.body.removeChild(input)
    if (!copied) throw new Error("copy failed")
  },

  flash(text) {
    if (!this.label) return
    clearTimeout(this.timer)
    this.el.classList.add("is-copied")
    this.label.textContent = text
    this.timer = setTimeout(() => {
      this.label.textContent = this.original
      this.el.classList.remove("is-copied")
    }, 1600)
  },

  destroyed() {
    clearTimeout(this.timer)
    this.el.classList.remove("is-copied")
    this.el.removeEventListener("click", this.onClick)
  },
}

const RatingPicker = {
  mounted() {
    this.fills = Array.from(this.el.querySelectorAll("[data-star-fill]"))
    this.label = this.el.closest("form")?.querySelector("[data-rating-label]")
    this.current = Number(this.el.dataset.ratingCurrent || 0) || 0
    this.previewValue = null
    this.pointerInside = false

    this.onPointerOver = (event) => {
      const button = event.target.closest("[data-rating-value]")
      if (!button || !this.el.contains(button)) return
      this.previewValue = Number(button.dataset.ratingValue)
      this.markHovered(button.closest(".rating-star"))
      this.apply(this.previewValue)
    }
    this.onPointerLeave = () => {
      this.pointerInside = false
      this.previewValue = null
      this.markHovered(null)
      this.apply(this.current)
    }
    this.onFocusIn = (event) => {
      const button = event.target.closest("[data-rating-value]")
      if (!button || !this.el.contains(button)) return
      this.previewValue = Number(button.dataset.ratingValue)
      this.markHovered(button.closest(".rating-star"))
      this.apply(this.previewValue)
    }
    this.onFocusOut = (event) => {
      if (this.el.contains(event.relatedTarget)) return
      this.previewValue = null
      this.markHovered(null)
      this.apply(this.current)
    }

    this.onPointerEnter = () => (this.pointerInside = true)

    this.el.addEventListener("pointerover", this.onPointerOver)
    this.el.addEventListener("pointerenter", this.onPointerEnter)
    this.el.addEventListener("pointerleave", this.onPointerLeave)
    this.el.addEventListener("focusin", this.onFocusIn)
    this.el.addEventListener("focusout", this.onFocusOut)
    this.apply(this.current)
  },

  updated() {
    this.fills = Array.from(this.el.querySelectorAll("[data-star-fill]"))
    this.label = this.el.closest("form")?.querySelector("[data-rating-label]")
    this.current = Number(this.el.dataset.ratingCurrent || 0) || 0

    if (this.previewValue === null) this.apply(this.current)
  },

  markHovered(star) {
    this.el.querySelectorAll(".rating-star.is-hovered").forEach((el) => el.classList.remove("is-hovered"))
    if (star) star.classList.add("is-hovered")
  },

  apply(value) {
    const rating = Number.isFinite(value) ? Math.max(0, Math.min(5, value)) : 0

    this.fills.forEach((fill) => {
      const index = Number(fill.dataset.starIndex)
      const percent = Math.max(0, Math.min(1, rating - (index - 1))) * 100
      fill.style.width = `${percent}%`
    })

    if (this.label) {
      this.label.textContent =
        rating > 0 ? `${formatRatingValue(rating)} of 5 stars` : "Choose 0.5 to 5 stars"
    }
  },

  destroyed() {
    this.el.removeEventListener("pointerover", this.onPointerOver)
    this.el.removeEventListener("pointerenter", this.onPointerEnter)
    this.el.removeEventListener("pointerleave", this.onPointerLeave)
    this.el.removeEventListener("focusin", this.onFocusIn)
    this.el.removeEventListener("focusout", this.onFocusOut)
  },
}

const formatRatingValue = (value) => {
  const rounded = Math.round(value * 10) / 10
  return Number.isInteger(rounded) ? String(rounded) : rounded.toFixed(1)
}

const ViewPreference = {
  mounted() {
    this.key = `mise:view:${this.el.dataset.viewKey || "default"}`
    this.onClick = (event) => {
      const option = event.target.closest("[data-view-option]")
      if (!option) return
      try {
        localStorage.setItem(this.key, option.dataset.viewOption)
      } catch (_error) {
        // Private modes can refuse storage; the live view still toggles.
      }
    }
    this.el.addEventListener("click", this.onClick)

    try {
      const saved = localStorage.getItem(this.key)
      if (saved && saved !== this.el.dataset.currentView) {
        this.pushEvent("set_view", {view: saved})
      }
    } catch (_error) {
      // Ignore storage failures.
    }
  },

  destroyed() {
    this.el.removeEventListener("click", this.onClick)
  },
}

const pageBloom = createPageBloom()
pageBloom.install()
const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks: {...colocatedHooks, ShoppingOutbox, ConnectionStatus, IngredientReorder, MarkdownEditor, BarcodeScanner, ChatScroll, ChatComposer, CopyLink, ViewPreference, RatingPicker},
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

// Shared interaction polish (pointer-origin highlights, result swaps).
installUiPolish()

// Tapping a clickable row (shopping items, master list rows) activates its
// explicit check control; nested buttons, selects, inputs and drag handles keep
// their own behavior.
document.addEventListener("click", (event) => {
  const target = event.target
  if (!(target instanceof Element)) return

  const row = target.closest("[data-row-check]")
  if (!row) return

  if (
    target.closest(
      "[data-row-check-button], button, a, input, select, textarea, label, form, [data-drag-handle]"
    )
  ) {
    return
  }

  const control = row.querySelector("[data-row-check-button]")
  if (!control) return

  event.preventDefault()
  control.click()
})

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

const closeMenus = () => {
  document.querySelectorAll("details.dropdown[open]").forEach((details) => {
    details.open = false
  })
}

window.addEventListener("phx:close-menus", closeMenus)

document.addEventListener("click", (event) => {
  if (!(event.target instanceof Element)) return
  document.querySelectorAll("details.dropdown[open]").forEach((details) => {
    if (!details.contains(event.target)) details.open = false
  })
})

document.addEventListener("keydown", (event) => {
  if (event.key === "Escape") closeMenus()
})

// Keep the fixed mobile tabs out of the way of the on-screen keyboard. A
// short restore delay lets the blur-triggering tap land before the tabs cover
// the control again.
const MOBILE_EDITABLE_SELECTOR = [
  "input:not([type='hidden']):not([type='checkbox']):not([type='radio']):not([type='button']):not([type='submit']):not([type='reset'])",
  "select",
  "textarea",
  "[contenteditable='true']",
].join(", ")

let mobileEditingTimer = null

const setMobileEditing = (active) => {
  window.clearTimeout(mobileEditingTimer)
  const root = document.documentElement

  if (active) {
    if (window.matchMedia("(max-width: 1023px)").matches) {
      root.classList.add("mobile-editing")
    }
  } else {
    mobileEditingTimer = window.setTimeout(() => {
      root.classList.remove("mobile-editing")
    }, 250)
  }
}

document.addEventListener("focusin", (event) => {
  if (event.target instanceof Element && event.target.matches(MOBILE_EDITABLE_SELECTOR)) {
    setMobileEditing(true)
  }
})

document.addEventListener("focusout", (event) => {
  if (event.target instanceof Element && event.target.matches(MOBILE_EDITABLE_SELECTOR)) {
    setMobileEditing(false)
  }
})

window.addEventListener("phx:page-loading-start", () => {
  window.clearTimeout(mobileEditingTimer)
  document.documentElement.classList.remove("mobile-editing")
})

// Native <dialog> drawers: JS.show does not call showModal, so bridge the
// open/close commands explicitly. The browser keeps the focus trap and Escape.
const closeDialog = (dialog) => {
  if (dialog.open) {
    dialog.close()
  } else if (dialog.matches(":modal")) {
    // A LiveView patch removed `open` while the dialog was still in the top
    // layer, so close() alone would no-op and leave the page inert.
    dialog.showModal()
    dialog.close()
  }
}

const watchDialog = (dialog) => {
  if (dialog._dialogBindings) return

  dialog._dialogBindings = true

  // LiveView patches leave `open` alone via JS.ignore_attributes/1, so a
  // native close (backdrop click or Escape) is final. Treat any click outside
  // the modal box as a backdrop click and close once, explicitly.
  dialog.addEventListener("click", (event) => {
    if (!dialog.open) return

    const box = dialog.querySelector(":scope > .modal-box")
    if (box && box.contains(event.target)) return

    event.preventDefault()
    closeDialog(dialog)
  })
}

window.addEventListener("phx:open-dialog", (event) => {
  const dialog = document.getElementById(event.detail.id)
  if (!dialog) return

  watchDialog(dialog)
  if (!dialog.open) dialog.showModal()
})

window.addEventListener("phx:close-dialog", (event) => {
  const dialog = document.getElementById(event.detail.id)
  if (!dialog) return

  closeDialog(dialog)
})

// A navigation starts with a clean dialog state; an editor left open on the
// previous recipe must not reopen on the next one.
window.addEventListener("phx:page-loading-start", () => {
  document.querySelectorAll("dialog").forEach((dialog) => closeDialog(dialog))
})

// Close an open slot-editor dialog only after the server confirmed the save.
window.addEventListener("phx:slot-saved", () => {
  document.querySelectorAll("dialog").forEach((dialog) => closeDialog(dialog))
})

// Flash countdowns: auto-dismiss after the bar drains, pause while hovered or
// focused, and clear the server flash so a re-render cannot bring it back.
const flashStates = new WeakMap()

const flashDuration = (el) => {
  const value = Number.parseInt(el.dataset.flashDuration || "6000", 10)
  return Number.isFinite(value) ? Math.max(value, 1000) : 6000
}

const createFlashState = (el) => {
  let remaining = flashDuration(el)
  let startedAt = 0
  let timer = null
  const bar = el.querySelector(".flash-progress")

  const clear = () => {
    if (timer) clearTimeout(timer)
    timer = null
  }

  const dismiss = () => {
    clear()
    flashStates.delete(el)
    const close = el.querySelector("button[aria-label]")
    if (el.closest("[data-phx-main]") && close) {
      close.click()
    } else {
      el.hidden = true
    }
  }

  const schedule = () => {
    startedAt = Date.now()
    timer = setTimeout(dismiss, remaining)
  }

  const pause = () => {
    if (!timer) return
    clear()
    remaining = Math.max(remaining - (Date.now() - startedAt), 0)
    if (bar) bar.style.animationPlayState = "paused"
  }

  const resume = () => {
    if (timer || remaining <= 0) return
    if (bar) bar.style.animationPlayState = "running"
    schedule()
  }

  const reset = () => {
    clear()
    remaining = flashDuration(el)
    if (bar) {
      bar.style.animation = "none"
      void bar.offsetWidth
      bar.style.animation = ""
      bar.style.animationPlayState = "running"
    }
    schedule()
  }

  return {start: resume, pause, resume, reset, stop: clear}
}

const bindFlash = (el) => {
  if (flashStates.has(el) || el.dataset.flashAutoHide !== "true") return

  const state = createFlashState(el)
  flashStates.set(el, state)
  el.addEventListener("mouseenter", state.pause)
  el.addEventListener("mouseleave", state.resume)
  el.addEventListener("focusin", state.pause)
  el.addEventListener("focusout", (event) => {
    if (!el.contains(event.relatedTarget)) state.resume()
  })
  el.addEventListener("click", state.stop)
  state.start()
}

const scanFlashes = () => {
  document.querySelectorAll('[data-flash-auto-hide="true"]').forEach(bindFlash)
}

document.addEventListener("DOMContentLoaded", scanFlashes)
window.addEventListener("phx:page-loading-stop", scanFlashes)

new MutationObserver((mutations) => {
  const changed = new Set()
  for (const mutation of mutations) {
    const node = mutation.target.nodeType === 1 ? mutation.target : mutation.target.parentElement
    const flash = node && node.closest ? node.closest('[data-flash-auto-hide="true"]') : null
    if (flash) changed.add(flash)
  }
  changed.forEach((el) => flashStates.get(el)?.reset())
  scanFlashes()
}).observe(document.body, {childList: true, subtree: true, characterData: true})

// Keep the accessible theme toggle's pressed state in sync with the attribute
// the root layout applies before paint. Feedback is local and instant.
const syncThemeButtons = () => {
  const root = document.documentElement
  const current = root.getAttribute("data-theme") === "dark" ? "dark" : "light"

  document.querySelectorAll("[data-theme-option]").forEach(button => {
    const active = button.dataset.themeOption === current
    button.setAttribute("aria-pressed", active ? "true" : "false")
  })
}

syncThemeButtons()
window.addEventListener("phx:set-theme", () => setTimeout(syncThemeButtons, 0))
window.addEventListener("phx:page-loading-stop", syncThemeButtons)
new MutationObserver(syncThemeButtons).observe(document.documentElement, {
  attributes: true,
  attributeFilter: ["data-theme"]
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
