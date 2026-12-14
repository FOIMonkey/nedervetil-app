import { Controller } from "@hotwired/stimulus"

// Check quickly at first and after a change. Leave the manual link available
// for a job which outlasts automatic updates.
const DELAYS = [1500, 1500, 3000, 5000, 8000]
const LIMIT = 5 * 60 * 1000

export default class extends Controller {
  static values = { url: String }
  static targets = ["paused"]

  connect() {
    this.deadline = Date.now() + LIMIT
    this.failures = 0
    this.idle = 0
    this.lastMessage = null
    this.stopped = false
    this.pausedTarget.hidden = true
    this.schedule()
  }

  disconnect() {
    this.stopped = true
    clearTimeout(this.timer)
    this.request?.abort()
    this.request = null
  }

  pause() {
    this.stopped = true
    this.pausedTarget.hidden = false
  }

  schedule() {
    clearTimeout(this.timer)
    if (this.stopped || document.hidden || this.request) return

    const delay = DELAYS[Math.min(this.idle, DELAYS.length - 1)]
    if (Date.now() + delay > this.deadline) return this.pause()
    this.timer = setTimeout(() => this.refresh(), delay)
  }

  async refresh() {
    if (this.stopped || document.hidden || this.request) return
    if (Date.now() > this.deadline) return this.pause()

    const request = this.request = new AbortController()
    const timeout = setTimeout(() => request.abort(), 10000)
    try {
      const response = await fetch(this.urlValue, {
        headers: { Accept: "text/vnd.turbo-stream.html" },
        signal: request.signal
      })
      if (this.request !== request) return
      if (response.redirected || [401, 403, 404, 410, 429, 503].includes(response.status)) return this.pause()
      if (!response.ok) throw new Error("Could not load document progress")
      const content = await response.text()
      if (this.request !== request || !this.element.isConnected) return

      this.failures = 0
      if (content === this.lastMessage) {
        this.idle += 1
      } else {
        this.idle = 0
        this.lastMessage = content
        window.Turbo.renderStreamMessage(content)
        // Keep the request lock until Turbo has applied the stream.
        await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))
        if (this.request !== request || !this.element.isConnected) return
        if (this.element.querySelector("[data-disclosure-work-finished]")) {
          this.stopped = true
          window.location.replace(this.urlValue)
          return
        }
      }
    } catch {
      if (this.request !== request) return
      this.failures += 1
      this.idle += 1
      if (this.failures >= 5) return this.pause()
    } finally {
      clearTimeout(timeout)
      if (this.request === request) this.request = null
    }
    this.schedule()
  }
}
