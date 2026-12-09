import { Controller } from "@hotwired/stimulus"

// Moves focus to the new question or verdict heading whenever the Turbo Frame
// swaps in a new step, without stealing focus on the initial page load.
// Also guards browser Back/Forward in embedded browsers where popstate can
// change the URL without Turbo triggering a restoration visit.
export default class extends Controller {
  static targets = ["heading"]

  connect() {
    this.ready = true
    this.renderedUrl = window.location.href
    this.lastVisitAt = 0
    this.popTimer = null

    if (window.sessionStorage.getItem("refusal-focus") === "1") {
      if (!document.documentElement.hasAttribute("data-turbo-preview")) {
        window.sessionStorage.removeItem("refusal-focus")
      }
      if (this.hasHeadingTarget) { this.headingTarget.focus() }
    }

    this.onVisit = () => { this.lastVisitAt = Date.now() }
    this.onLoad = () => {
      window.setTimeout(() => { this.renderedUrl = window.location.href }, 0)
    }
    this.onPopState = () => {
      const poppedAt = Date.now()
      const targetUrl = window.location.href
      window.clearTimeout(this.popTimer)
      this.popTimer = window.setTimeout(() => {
        if (window.Turbo?.navigator?.currentVisit) return
        if (this.lastVisitAt >= poppedAt - 50) return
        if (targetUrl !== this.renderedUrl && window.location.href === targetUrl) {
          this.renderedUrl = targetUrl
          window.sessionStorage.setItem("refusal-restoring", "1")
          if (window.Turbo?.visit) {
            window.Turbo.visit(targetUrl, { action: "replace" })
          } else {
            window.location.reload()
          }
        }
      }, 80)
    }

    document.addEventListener("turbo:visit", this.onVisit)
    document.addEventListener("turbo:load", this.onLoad)
    this.element.addEventListener("turbo:frame-load", this.onLoad)
    window.addEventListener("popstate", this.onPopState)
  }

  disconnect() {
    window.clearTimeout(this.popTimer)
    document.removeEventListener("turbo:visit", this.onVisit)
    document.removeEventListener("turbo:load", this.onLoad)
    this.element.removeEventListener("turbo:frame-load", this.onLoad)
    window.removeEventListener("popstate", this.onPopState)
  }

  headingTargetConnected(element) {
    if (this.ready) { element.focus() }
  }
}
