// Shared interaction polish: pointer-origin highlight expansion and result swap
// transitions. The highlight is painted by CSS (see assets/css/app.css); this
// module only supplies the origin and a set-speed duration.
//
// Speed is fixed in pixels per millisecond, so small controls settle quickly
// and large cards expand calmly without exceeding a comfortable cap.

const HIGHLIGHT_SELECTOR = [
  ".hl",
  ".btn",
  ".nav-link",
  ".tab-link",
  ".chip",
  ".row-highlight",
  ".recipe-card",
  ".cookbook-card",
  ".step-row",
].join(",")

const SELECTED_SELECTOR = [
  '[aria-pressed="true"]',
  '[aria-selected="true"]',
  '[aria-current="page"]',
  ".btn-active",
  ".is-selected",
].join(",")

const SPEED_PX_PER_MS = 0.65
const MIN_DURATION_MS = 220
const MAX_DURATION_MS = 640
const POINTER_INTENT_MS = 1600

const reducedMotion = () =>
  window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches

const applyOrigin = (el, x, y) => {
  if (!el || !el.getBoundingClientRect) return
  if (reducedMotion()) return

  const rect = el.getBoundingClientRect()
  if (rect.width === 0 || rect.height === 0) return

  const originX = Math.min(Math.max(x, 0), rect.width)
  const originY = Math.min(Math.max(y, 0), rect.height)
  const farX = Math.max(originX, rect.width - originX)
  const farY = Math.max(originY, rect.height - originY)
  const radius = Math.ceil(Math.hypot(farX, farY))
  const duration = Math.min(
    MAX_DURATION_MS,
    Math.max(MIN_DURATION_MS, Math.round(radius / SPEED_PX_PER_MS))
  )

  el.style.setProperty("--hl-origin-x", `${Math.round(originX)}px`)
  el.style.setProperty("--hl-origin-y", `${Math.round(originY)}px`)
  el.style.setProperty("--hl-radius", `${radius}px`)
  el.style.setProperty("--hl-duration", `${duration}ms`)
}

const setOriginFromPoint = (el, clientX, clientY) => {
  if (!el || !el.getBoundingClientRect) return
  const rect = el.getBoundingClientRect()
  applyOrigin(el, clientX - rect.left, clientY - rect.top)
}

const setCenterOrigin = (el) => {
  if (!el || !el.getBoundingClientRect) return
  const rect = el.getBoundingClientRect()
  applyOrigin(el, rect.width / 2, rect.height / 2)
}

const highlightTarget = (target) => {
  if (!target || !target.closest) return null
  return target.closest(HIGHLIGHT_SELECTOR)
}

const isSelected = (el) => el.matches && el.matches(SELECTED_SELECTOR)

const observeSwapTargets = (root = document) => {
  root.querySelectorAll("[data-motion-swap]").forEach((el) => {
    if (el._miseSwapObserver) return

    const trigger = () => {
      if (reducedMotion()) return
      el.classList.remove("motion-swap")
      void el.offsetWidth
      el.classList.add("motion-swap")
    }

    el.addEventListener("animationend", (event) => {
      if (event.target === el) el.classList.remove("motion-swap")
    })

    const observer = new MutationObserver(trigger)
    observer.observe(el, { attributes: true, attributeFilter: ["data-view"] })
    el._miseSwapObserver = observer
  })
}

export function installUiPolish() {
  let hoverTarget = null
  let lastPointer = null

  const rememberPointer = (event) => {
    lastPointer = {x: event.clientX, y: event.clientY, at: Date.now()}
  }

  const applySelectedOrigin = (el) => {
    if (!el || !el.getBoundingClientRect) return
    if (
      lastPointer &&
      Date.now() - lastPointer.at <= POINTER_INTENT_MS &&
      !reducedMotion()
    ) {
      setOriginFromPoint(el, lastPointer.x, lastPointer.y)
    } else {
      setCenterOrigin(el)
    }
  }

  document.addEventListener(
    "pointerover",
    (event) => {
      if (event.pointerType === "touch") return
      const el = highlightTarget(event.target)
      if (!el) return
      if (el === hoverTarget && el.style.getPropertyValue("--hl-origin-x")) return
      hoverTarget = el
      rememberPointer(event)
      setOriginFromPoint(el, event.clientX, event.clientY)
    },
    {passive: true}
  )

  document.addEventListener(
    "pointerout",
    (event) => {
      const el = highlightTarget(event.target)
      if (el && !el.contains(event.relatedTarget)) hoverTarget = null
    },
    {passive: true}
  )

  document.addEventListener(
    "pointerdown",
    (event) => {
      const el = highlightTarget(event.target)
      if (!el) return
      rememberPointer(event)
      setOriginFromPoint(el, event.clientX, event.clientY)
    },
    {capture: true, passive: true}
  )

  document.addEventListener("focusin", (event) => {
    const el = highlightTarget(event.target)
    if (el) {
      lastPointer = null
      setCenterOrigin(el)
    }
  })

  document.addEventListener("keydown", (event) => {
    if (event.key !== "Enter" && event.key !== " " && event.key !== "Spacebar") return
    const el = highlightTarget(event.target)
    if (el) {
      lastPointer = null
      setCenterOrigin(el)
    }
  })

  const bindSwaps = () => observeSwapTargets(document)

  document.addEventListener("DOMContentLoaded", bindSwaps)
  window.addEventListener("phx:page-loading-stop", bindSwaps)
  bindSwaps()

  // LiveView patches can replace a toggled/selected element or change its
  // pressed attribute. Re-apply the pointer origin so selected highlights do
  // not snap back to a center-origin animation.
  new MutationObserver((mutations) => {
    for (const mutation of mutations) {
      if (mutation.type === "attributes") {
        const el = mutation.target
        if (el.nodeType === 1 && el.matches && el.matches(HIGHLIGHT_SELECTOR) && isSelected(el)) {
          applySelectedOrigin(el)
        }
        continue
      }

      mutation.addedNodes.forEach((node) => {
        if (node.nodeType !== 1) return
        if (node.matches && node.matches("[data-motion-swap]")) {
          observeSwapTargets(node.parentElement || document)
        } else if (node.querySelector && node.querySelector("[data-motion-swap]")) {
          observeSwapTargets(node)
        }
        const selected = node.matches && node.matches(SELECTED_SELECTOR)
          ? [node]
          : node.querySelectorAll
            ? [...node.querySelectorAll(SELECTED_SELECTOR)]
            : []
        selected.forEach((el) => {
          const target = highlightTarget(el)
          if (target) applySelectedOrigin(target)
        })
      })
    }
  }).observe(document.body, {
    childList: true,
    subtree: true,
    attributes: true,
    attributeFilter: ["aria-pressed", "aria-selected", "aria-current", "class"],
  })
}
