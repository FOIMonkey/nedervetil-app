import { Controller } from "@hotwired/stimulus"

// The search box on the help front page. It fetches the answers once, on
// first use, and filters them in the browser: nothing typed is sent anywhere.
// Without JavaScript the box stays hidden and the sections are browsed.
export default class extends Controller {
  static targets = ["box", "input", "found", "browse"]
  static values = {
    index: String, contact: String, none: String, try: String,
    contactLabel: String, refusal: Object, citation: String
  }

  connect() {
    this.answers = null
    this.loading = false
    this.boxTarget.hidden = false
    // Back can show Turbo's copy of the page with words still in the box.
    this.show()
  }

  load() {
    if (this.answers || this.loading) { return }
    this.loading = true
    fetch(this.indexValue).
      then((response) => response.json()).
      then((rows) => { this.answers = rows; this.show() }).
      catch(() => {
        this.boxTarget.hidden = true
        this.browseTarget.hidden = false
        this.foundTarget.replaceChildren()
      })
  }

  show() {
    const term = this.plain(this.inputTarget.value).trim().replace(/\?$/, "")
    const words = term.split(/\s+/).filter(Boolean)
    this.browseTarget.hidden = words.length > 0
    if (!words.length) { this.foundTarget.replaceChildren(); return }
    if (!this.answers) { this.load(); return }

    // Rank title/question matches ahead of body-only matches.
    const matches = (text) => words.every((word) => text.includes(word))
    const phrase = words.join(" ")
    const direct = []
    const hits = []
    const mentions = []
    this.answers.forEach((answer) => {
      const title = this.plain(answer.question)
      if (answer.searches?.some((term) => this.plain(term) === phrase)) {
        direct.push(answer)
      } else if (matches(title)) {
        hits.push(answer)
      } else if (matches([title, this.plain(answer.short), this.plain(answer.text)].join(" "))) {
        mentions.push(answer)
      }
    })
    hits.unshift(...direct)
    hits.push(...mentions)
    // Link to the refusal checker on section citations without copying query text into the URL.
    if (this.hasRefusalValue && new RegExp(this.citationValue).test(phrase)) {
      hits.unshift(this.refusalValue)
    }
    this.foundTarget.replaceChildren(hits.length ? this.list(hits) : this.none())
  }

  // The text has curly apostrophes, and keyboards type straight ones.
  plain(text) {
    return text.toLowerCase().replace(/[‘’]/g, "'")
  }

  list(hits) {
    const list = document.createElement("ul")
    list.className = "help-rows"
    hits.forEach((answer) => {
      const link = document.createElement("a")
      link.href = answer.url
      link.textContent = answer.question
      const short = document.createElement("small")
      short.textContent = answer.short
      link.append(short)
      const item = document.createElement("li")
      item.append(link)
      list.append(item)
    })
    return list
  }

  none() {
    const none = document.createElement("p")
    none.className = "help-none"
    const said = document.createElement("b")
    said.textContent = `${this.noneValue} “${this.inputTarget.value}”`
    const contact = document.createElement("a")
    contact.href = this.contactValue
    contact.textContent = this.contactLabelValue
    none.append(said, document.createElement("br"), `${this.tryValue} `,
                contact, ".")
    return none
  }
}
