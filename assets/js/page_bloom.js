// Page navigation bloom: reuses the theme-wave keyframes defined in
// assets/css/app.css. Desktop starts a View Transition when a navigation begins
// and holds it open until LiveView has patched the destination. Compact/touch
// screens instead clip-animate #main-content after the patch so fixed bottom
// tabs stay tappable while the bloom plays. Ordinary LiveView updates (forms,
// chat, toggles) are never wrapped as page changes.

const STORAGE_KEY = "mise:page-bloom-origin"
const POINTER_INTENT_MS = 1600
const COMPLETE_TIMEOUT_MS = 4000

const reducedMotion = () =>
  window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches

// View Transitions render snapshots that swallow hit-testing until the wave
// finishes. Phones use the #main-content clip bloom instead, keeping the fixed
// bottom tabs interactive throughout.
const compactViewport = () =>
  window.matchMedia && window.matchMedia("(max-width: 1023px), (pointer: coarse)").matches

const normalizeHref = (value) => {
  try {
    return new URL(value, window.location.href).href
  } catch (_error) {
    return value
  }
}

const setWaveOrigin = (origin) => {
  const radius = Math.hypot(
    Math.max(origin.x, window.innerWidth - origin.x),
    Math.max(origin.y, window.innerHeight - origin.y)
  )

  document.documentElement.style.setProperty("--theme-wave-x", `${origin.x}px`)
  document.documentElement.style.setProperty("--theme-wave-y", `${origin.y}px`)
  document.documentElement.style.setProperty(
    "--theme-wave-radius",
    `${Math.ceil(radius)}px`
  )
}

export function createPageBloom() {
  let lastPointer = null
  let lastHref = window.location.href
  let active = null
  let compactOrigin = null
  let contentBloomTimer = null
  let contentBloomMain = null
  let contentBloomEnd = null

  const rememberPointer = (event) => {
    lastPointer = {x: event.clientX, y: event.clientY, at: Date.now()}
    try {
      sessionStorage.setItem(
        STORAGE_KEY,
        JSON.stringify({x: lastPointer.x, y: lastPointer.y})
      )
    } catch (_error) {
      // Private modes can refuse storage; live navigation still uses memory.
    }
  }

  const navigationOrigin = () => {
    if (lastPointer && Date.now() - lastPointer.at <= POINTER_INTENT_MS) {
      return {x: lastPointer.x, y: lastPointer.y}
    }
    return {x: window.innerWidth / 2, y: window.innerHeight / 2}
  }

  const clearContentBloom = () => {
    document.documentElement.classList.remove("page-bloom-enter")
    if (contentBloomMain && contentBloomEnd) {
      contentBloomMain.removeEventListener("animationend", contentBloomEnd)
    }
    contentBloomMain = null
    contentBloomEnd = null
    if (contentBloomTimer) window.clearTimeout(contentBloomTimer)
    contentBloomTimer = null
  }

  const triggerContentBloom = (origin) => {
    const main = document.getElementById("main-content")
    if (!main) return

    setWaveOrigin(origin)
    clearContentBloom()
    void main.offsetWidth
    document.documentElement.classList.add("page-bloom-enter")
    contentBloomMain = main
    contentBloomEnd = (event) => {
      if (event.target === main) clearContentBloom()
    }
    main.addEventListener("animationend", contentBloomEnd)
    contentBloomTimer = window.setTimeout(clearContentBloom, 1100)
  }

  const cleanup = (state) => {
    if (!state || active !== state) return
    active = null
    if (state.timeout) window.clearTimeout(state.timeout)
  }

  const reveal = (state) => {
    if (!state || state.resolved) return
    state.resolved = true
    lastHref = window.location.href

    if (state.resolveUpdate) {
      const resolve = state.resolveUpdate
      state.resolveUpdate = null
      resolve()
    }
  }

  const supersede = () => {
    if (!active) return true
    if (!active.resolved) return false

    const previous = active
    active = null
    if (previous.timeout) window.clearTimeout(previous.timeout)
    if (previous.transition && typeof previous.transition.skipTransition === "function") {
      try {
        previous.transition.skipTransition()
      } catch (_error) {
        // Already finished; nothing to skip.
      }
    }
    return true
  }

  const begin = () => {
    if (reducedMotion()) return

    if (compactViewport()) {
      compactOrigin = navigationOrigin()
      return
    }

    if (typeof document.startViewTransition !== "function" || !supersede()) {
      return
    }

    setWaveOrigin(navigationOrigin())

    const state = {
      resolved: false,
      resolveUpdate: null,
      timeout: null,
      transition: null,
    }

    try {
      const transition = document.startViewTransition(() => {
        return new Promise((resolve) => {
          if (state.resolved) {
            resolve()
          } else {
            state.resolveUpdate = resolve
          }
        })
      })

      state.transition = transition
      active = state

      if (transition && transition.finished) {
        transition.finished.then(
          () => cleanup(state),
          () => cleanup(state)
        )
      } else {
        cleanup(state)
      }

      state.timeout = window.setTimeout(
        () => reveal(state),
        COMPLETE_TIMEOUT_MS
      )
    } catch (_error) {
      if (active === state) cleanup(state)
    }
  }

  const install = () => {
    document.addEventListener("pointerdown", rememberPointer, {
      capture: true,
      passive: true,
    })

    const accelerated = new WeakMap()

    const accelerateOnScroll = () => {
      const root = document.documentElement
      const bloomActive =
        (active && active.resolved) ||
        root.classList.contains("page-bloom-vt") ||
        root.classList.contains("page-bloom-enter")
      if (!bloomActive) return

      const now = performance.now()
      for (const animation of document.getAnimations()) {
        if (animation.playState !== "running") continue
        if (animation.animationName !== "theme-wave") continue

        const timing = animation.effect && animation.effect.getComputedTiming
          ? animation.effect.getComputedTiming()
          : null
        const duration = timing && Number.isFinite(timing.duration) ? timing.duration : 700
        const current = Number(animation.currentTime) || 0
        const remaining = Math.max(0, duration - current)
        if (remaining <= 150) continue

        const deadline = accelerated.get(animation) || now + 150
        accelerated.set(animation, deadline)
        const wallRemaining = Math.max(1, deadline - now)
        animation.playbackRate = Math.max(1, remaining / wallRemaining)
      }
    }
    const scrollKeys = new Set([
      "ArrowUp",
      "ArrowDown",
      "PageUp",
      "PageDown",
      "Home",
      "End",
      " ",
      "Spacebar",
    ])

    window.addEventListener("wheel", accelerateOnScroll, {
      capture: true,
      passive: true,
    })
    window.addEventListener("touchmove", accelerateOnScroll, {
      capture: true,
      passive: true,
    })
    window.addEventListener("keydown", (event) => {
      if (scrollKeys.has(event.key)) accelerateOnScroll()
    })

    window.addEventListener("phx:before-navigate", (event) => {
      const detail = event.detail || {}
      if (!detail.href) return

      // Same-view patch history entries have no page-loading lifecycle; leave
      // them to LiveView's normal patch instead of risking a held snapshot.
      if (detail.pop && detail.patch) return

      const target = normalizeHref(detail.href)
      if (!detail.pop && target === normalizeHref(lastHref)) return

      begin()
    })

    window.addEventListener("phx:server-navigate", (event) => {
      const detail = event.detail || {}
      if (!detail.to) return
      if (normalizeHref(detail.to) === normalizeHref(lastHref)) return

      begin()
    })

    window.addEventListener("phx:page-loading-start", (event) => {
      const detail = event.detail || {}
      if (!["patch", "redirect"].includes(detail.kind)) return
      if (detail.to && normalizeHref(detail.to) === normalizeHref(lastHref)) return

      begin()
    })

    window.addEventListener("phx:page-loading-stop", () => {
      if (active) reveal(active)
      lastHref = window.location.href

      if (compactOrigin && document.getElementById("main-content")) {
        const origin = compactOrigin
        compactOrigin = null
        triggerContentBloom(origin)
      }
    })
  }

  return {install}
}
