import { Controller } from "@hotwired/stimulus"

// Searchable record picker backed by a <turbo-frame>; degrades to a plain text input without JS.
export default class extends Controller {
  static targets = ["input", "frame", "preview", "previewName", "previewDetail", "submit"]
  static values = {
    url: String,
    scope: String,
    excludeId: Number
  }

  connect() {
    this.disconnected = false
    this.lastQuery = null
    this.loading = false
    this.pendingSearch = false
  }

  disconnect() {
    this.disconnected = true
    this.pendingSearch = false
    window.clearTimeout(this.timer)
  }

  queue(event) {
    if (event?.type === "focus" && this.inputTarget.value.trim() === this.lastQuery) {
      return
    }
    window.clearTimeout(this.timer)
    if (event?.type !== "focus") {
      this.hidePreview()
    }
    this.timer = window.setTimeout(() => this.search(), 250)
  }

  search() {
    window.clearTimeout(this.timer)
    if (!this.hasFrameTarget) { return }
    const q = this.inputTarget.value.trim()
    if (q.length === 1) { return }
    if (q === this.lastQuery) { return }
    if (this.loading) {
      this.pendingSearch = true
      return
    }
    this.lastQuery = q
    const url = new URL(this.urlValue, window.location.href)
    url.searchParams.set("scope", this.scopeValue)
    url.searchParams.set("q", q)
    url.searchParams.set("frame", this.frameTarget.id)
    if (this.hasExcludeIdValue && this.excludeIdValue > 0) {
      url.searchParams.set("exclude_id", String(this.excludeIdValue))
    }
    this.frameTarget.src = url.toString()
    const loaded = this.frameTarget.loaded
    if (loaded && typeof loaded.finally === "function") {
      this.loading = true
      loaded.finally(() => {
        this.loading = false
        if (this.disconnected || !this.pendingSearch) { return }
        this.pendingSearch = false
        this.search()
      })
    }
  }

  pick(event) {
    window.clearTimeout(this.timer)
    this.pendingSearch = false
    const btn = event.currentTarget
    this.inputTarget.value = btn.dataset.recordValue || ""
    this.lastQuery = this.inputTarget.value.trim()
    if (this.hasPreviewNameTarget) {
      this.previewNameTarget.textContent = btn.dataset.recordName || ""
    }
    if (this.hasPreviewDetailTarget) {
      this.previewDetailTarget.textContent = btn.dataset.recordDetail || ""
    }
    if (this.hasPreviewTarget) {
      this.previewTarget.hidden = false
    }
    if (this.hasSubmitTarget) {
      this.submitTarget.focus()
    }
  }

  clear() {
    window.clearTimeout(this.timer)
    this.pendingSearch = false
    this.inputTarget.value = ""
    this.lastQuery = null
    this.hidePreview()
    this.inputTarget.focus()
  }

  hidePreview() {
    if (this.hasPreviewTarget) {
      this.previewTarget.hidden = true
    }
  }
}
