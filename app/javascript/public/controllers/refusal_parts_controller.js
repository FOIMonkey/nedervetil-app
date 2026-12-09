import { Controller } from "@hotwired/stimulus"

let restoringHistory = false

document.addEventListener("turbo:visit", (event) => {
  restoringHistory = event.detail.action === "restore"
})

document.addEventListener("turbo:load", () => {
  restoringHistory = false
})

// On a refusal checker question that takes several answers: ticking a part
// clears the one-answer choice below, and choosing that clears the ticks, so
// the form never shows both. Continue with nothing chosen says what to do.
// Saves selections in sessionStorage so browser Back/Forward restores them
// without mutating window.history behind Turbo's back.
export default class extends Controller {
  static values = { empty: String }

  connect() {
    const key = this.storageKey()
    const restoredFlag = window.sessionStorage.getItem("refusal-restoring") === "1"
    if (restoredFlag && !document.documentElement.hasAttribute("data-turbo-preview")) {
      window.sessionStorage.removeItem("refusal-restoring")
    }

    const alreadyChecked = this.allInputs().some((input) => input.checked)
    if (!alreadyChecked && (restoringHistory || restoredFlag || this.isBackForwardNavigation())) {
      this.restoreSaved(key)
    } else if (!alreadyChecked) {
      window.sessionStorage.removeItem(key)
    } else {
      this.saveSelection(key)
    }

    this.check()
  }

  keep(event) {
    if (event.target.checked) {
      const other = event.target.type === "checkbox" ? "radio" : "checkbox"
      this.inputs(other).forEach((input) => { input.checked = false })
    }
    this.saveSelection(this.storageKey())
    this.check()
  }

  // Navigate the Turbo Frame with the same canonical URL path as single-choice
  // links so Turbo sets frame.src and records history reliably on Back/Forward.
  submit(event) {
    if (!window.Turbo?.visit) return

    const parts = this.inputs("checkbox").filter((input) => input.checked).map((input) => input.value)
    const pick = this.inputs("radio").find((input) => input.checked)?.value
    const step = parts.length > 0 ? parts.sort((a, b) => Number(a) - Number(b)).join("-") : pick
    if (!step) return

    event.preventDefault()
    this.saveSelection(this.storageKey())
    window.sessionStorage.setItem("refusal-focus", "1")

    const url = new URL(this.element.action, window.location.origin)
    const formData = new FormData(this.element)
    const previous = formData.get("a")
    for (const [name, value] of formData.entries()) {
      if (name === "parts[]" || name === "pick" || name === "a") continue
      if (value) url.searchParams.set(name, value)
    }
    url.searchParams.set("a", previous ? `${previous}.${step}` : step)

    window.Turbo.visit(url.toString(), { action: "advance" })
  }

  check() {
    const chosen = this.allInputs().some((input) => input.checked)
    this.inputs("checkbox")[0].setCustomValidity(chosen ? "" : this.emptyValue)
  }

  storageKey() {
    const url = new URL(window.location.href)
    url.searchParams.delete("was")
    return `refusal-parts:${url.pathname}?${url.searchParams.toString()}`
  }

  saveSelection(key) {
    const parts = this.inputs("checkbox").filter((input) => input.checked).map((input) => input.value)
    const pick = this.inputs("radio").find((input) => input.checked)?.value || null
    if (parts.length > 0 || pick) {
      window.sessionStorage.setItem(key, JSON.stringify({ parts, pick }))
    } else {
      window.sessionStorage.removeItem(key)
    }
  }

  restoreSaved(key) {
    const raw = window.sessionStorage.getItem(key)
    if (!raw) return

    try {
      const { parts = [], pick = null } = JSON.parse(raw)
      this.inputs("checkbox").forEach((input) => {
        input.checked = parts.includes(input.value)
      })
      this.inputs("radio").forEach((input) => {
        input.checked = pick !== null && input.value === pick
      })
    } catch {
      window.sessionStorage.removeItem(key)
    }
  }

  isBackForwardNavigation() {
    const nav = window.performance?.getEntriesByType?.("navigation")?.[0]
    return nav?.type === "back_forward"
  }

  allInputs() {
    return this.inputs("checkbox").concat(this.inputs("radio"))
  }

  inputs(type) {
    return Array.from(this.element.querySelectorAll(`input[type=${type}]`))
  }
}
