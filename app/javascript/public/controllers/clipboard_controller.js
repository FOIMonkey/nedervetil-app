import { Controller } from "@hotwired/stimulus"
import { showBriefly } from "helpers/show_briefly"

// Copies a data-clipboard-text-value string (for text not rendered on the page).
export default class extends Controller {
  static values = { text: String, success: String, failure: String, status: String }

  connect() {
    if (this.hasStatusValue) { this.feedback("") }
  }

  async copy(event) {
    event.preventDefault()
    try {
      await navigator.clipboard.writeText(this.textValue)
    } catch (_) {
      if (this.hasFailureValue) { this.feedback(this.failureValue) }
      return
    }
    if (this.hasStatusValue) {
      this.feedback(this.successValue)
    } else {
      this.confirm()
    }
  }

  feedback(message) {
    const status = document.getElementById(this.statusValue)
    if (status) { status.textContent = message }
  }

  confirm() {
    if (this.successValue) { showBriefly(this.element, this.successValue) }
  }
}
