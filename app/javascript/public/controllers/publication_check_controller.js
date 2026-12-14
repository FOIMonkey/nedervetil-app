import { Controller } from "@hotwired/stimulus"

// Only a fresh subject checks in place. A redirect through the frame
// would fetch the full editor twice and lose the browser's Back state.
export default class extends Controller {
  static targets = ["error"]

  connect() {
    this.element.dataset.turbo = "true"
  }

  disconnect() {
    delete this.element.dataset.turbo
  }

  // The field survives a frame update, so its validation state must follow
  // the newly rendered error. Full-page responses use the HTML attributes.
  validated() {
    const subject = this.element.querySelector("#subject")
    const error = this.element.querySelector("#subject-error")
    if (!subject || !error) { return }

    if (error.hidden) {
      subject.removeAttribute("aria-invalid")
    } else {
      subject.setAttribute("aria-invalid", "true")
      subject.focus()
    }
  }

  received(event) {
    const response = event.detail.fetchResponse.response
    if (!response.ok) { return this.failed(event) }
    if (response.status !== 201 && !response.redirected) { return }
    event.preventDefault()
    const path = response.redirected ? response.url : response.headers.get("Location")
    if (path && new URL(path, window.location.href).origin === window.location.origin) {
      window.location.assign(path)
    } else {
      this.failed(event)
    }
  }

  // Leave the subject in place. A retry submits the full, private form.
  failed(event) {
    event.preventDefault()
    this.element.dataset.turbo = "false"
    this.errorTarget.hidden = false
  }
}
