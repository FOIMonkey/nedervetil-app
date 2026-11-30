import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static values = { url: String }

  connect() {
    this.failures = 0
    this.lastMessage = null
    this.schedule()
  }

  disconnect() {
    clearTimeout(this.timer)
    this.request?.abort()
  }

  schedule() {
    this.timer = setTimeout(() => this.refresh(), 1500)
  }

  async refresh() {
    const request = this.request = new AbortController()
    const timeout = setTimeout(() => request.abort(), 10000)
    try {
      const response = await fetch(this.urlValue, {
        headers: { Accept: "text/vnd.turbo-stream.html" },
        signal: request.signal
      })
      if (response.redirected || [401, 403, 404].includes(response.status)) return
      if (!response.ok) throw new Error("Could not load document progress")
      const content = await response.text()
      if (!this.element.isConnected) return

      this.failures = 0
      if (content === this.lastMessage) {
        this.schedule()
        return
      }
      this.lastMessage = content
      window.Turbo.renderStreamMessage(content)
      // Turbo applies the stream on the next animation frame.
      requestAnimationFrame(() => requestAnimationFrame(() => {
        if (!this.element.isConnected) return
        if (this.element.querySelector("[data-disclosure-work-finished]")) {
          window.location.replace(this.urlValue)
        } else {
          this.schedule()
        }
      }))
    } catch {
      this.failures += 1
      if (this.element.isConnected && this.failures < 5) this.schedule()
    } finally {
      clearTimeout(timeout)
    }
  }
}
