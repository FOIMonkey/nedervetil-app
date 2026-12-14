import { Controller } from "@hotwired/stimulus"

// Keep over-limit pastes editable. Only the advice, which changes at a
// threshold, is live-announced. The server enforces the limit on submission.
export default class extends Controller {
  static targets = ["count", "hint", "announcement"]
  static values = {
    field: String,
    limit: Number, count: String, one: String, many: String, messageOver: String,
    over: String, fits: String, messageS: String,
    thresholdL: Number, messageL: String,
    thresholdXl: Number, messageXl: String
  }

  connect() {
    this.field = this.element.closest("form")?.querySelector(this.fieldValue)
    if (!this.field) { return }
    this.number = new Intl.NumberFormat(document.documentElement.lang || "en")
    this.submittedError = document.getElementById("request-length-error")
    this.level = null
    this.levels = [{ threshold: 0, css: "text-length-s", message: this.messageSValue }]
    this.levels.push({ threshold: this.limitValue + 1, css: "text-length-over", message: this.messageOverValue })
    if (this.thresholdLValue && this.messageLValue) {
      this.levels.push({ threshold: this.thresholdLValue, css: "text-length-l", message: this.messageLValue })
    }
    if (this.thresholdXlValue && this.messageXlValue) {
      this.levels.push({ threshold: this.thresholdXlValue, css: "text-length-xl", message: this.messageXlValue })
    }
    this.levels.sort((a, b) => b.threshold - a.threshold)
    this.update = this.update.bind(this)
    this.field.addEventListener("input", this.update)
    this.field.addEventListener("change", this.update)
    this.update()
  }

  disconnect() {
    if (!this.field) { return }
    this.field.removeEventListener("input", this.update)
    this.field.removeEventListener("change", this.update)
  }

  // A submitted count is stale on the first edit. Keep unrelated errors.
  clearSubmittedError() {
    const summary = this.submittedError.closest("#errorExplanation")
    if (this.field.getAttribute("aria-describedby") === this.submittedError.id) {
      this.field.setAttribute("aria-describedby", this.element.id)
    }
    this.submittedError.remove()
    this.submittedError = null
    if (summary && !summary.querySelector("li")) { summary.remove() }
  }

  update(event) {
    if (event && this.submittedError) { this.clearSubmittedError() }

    // Textareas already use LF. Include internal spaces and blank lines,
    // matching RequestLetter::Length and Whitespace.trim at the edges.
    const value = this.field.value.replace(/[\u0085\u180e\u200b-\u200d\u2060]/g, " ").trim()
    const length = [...value].length
    const excess = length - this.limitValue
    const count = this.number.format(excess > 0 ? excess : length)
    const over = excess === 1 ? this.oneValue : this.manyValue
    this.countTarget.textContent = (excess > 0 ? over : this.countValue).replace("%d", count)
    const level = this.levels.find((candidate) => length >= candidate.threshold)
    if (level === this.level) { return }
    const wasOver = this.level?.css === "text-length-over"
    if (excess > 0) {
      this.field.setAttribute("aria-invalid", "true")
    } else if (wasOver && !this.field.getAttribute("aria-describedby")?.includes("errorExplanation")) {
      this.field.removeAttribute("aria-invalid")
    }
    this.announcementTarget.textContent = excess > 0 ? this.overValue : (wasOver ? this.fitsValue : "")
    this.level = level
    this.hintTarget.textContent = level.message
    this.levels.forEach((candidate) => this.element.classList.remove(candidate.css))
    this.element.classList.add(level.css)
  }
}
