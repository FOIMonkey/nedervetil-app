import { Controller } from "@hotwired/stimulus"

const SHARED_BOILERPLATE = new Set([
  "foi", "eir", "act", "2004",
  "of", "the", "under", "freedom", "information", "environmental", "regulations"
])

const JURISDICTION_BOILERPLATE = {
  uk: new Set([...SHARED_BOILERPLATE, "foia", "2000"]),
  scotland: new Set([...SHARED_BOILERPLATE, "foisa", "eirs", "scotland", "scottish", "2002"])
}

// Narrows the refusal checker's list of reasons as the visitor types a word,
// phrase, or citation (such as s43, s.43, Section 43(2) FOIA, reg 12(4)(b))
// from a refusal. Without JavaScript the box stays hidden and the whole list
// is shown.
export default class extends Controller {
  static targets = ["box", "input", "common", "group", "row", "none"]
  static values = { where: String }

  connect() {
    this.boxTarget.hidden = false
  }

  filter() {
    const tokens = this.tokenize(this.inputTarget.value)
    if (this.hasCommonTarget) {
      this.commonTarget.hidden = tokens.length > 0
    }

    const rows = this.rowTargets.map((row) => ({
      row,
      text: this.normalizeText(row.dataset.search || row.textContent)
    }))

    // For subsection citations like "section 43(2)" or "section 33(1)(b)",
    // keep exact matches when a row lists that subsection; otherwise step back
    // to the parent section (e.g. "section 43" or "section 33(1)").
    const resolved = tokens.map((token) => this.resolveToken(token, rows))

    rows.forEach(({ row, text }) => {
      row.hidden = !resolved.every(({ value, exactBoundary }) => {
        if (exactBoundary) {
          return new RegExp(`\\b${this.escapeRegExp(value)}(?![0-9a-z])`).test(text)
        }
        return text.includes(value)
      })
    })

    this.groupTargets.forEach((group) => {
      group.hidden = !group.querySelector("[data-refusal-filter-target='row']:not([hidden])")
    })
    this.noneTarget.hidden = this.rowTargets.some((row) => !row.hidden)
  }

  normalizeText(value) {
    return value.toLowerCase().replace(/[\u2018\u2019]/g, "'")
  }

  tokenize(value) {
    const normalized = this.normalizeText(value)
      .replace(/\b(?:sec(?:tion)?s?|ss?)\.?\s*(?=\d{1,3}(?!\d))/g, "section:")
      .replace(/\b(?:reg(?:ulation)?s?|r)\.?\s*(?=\d{1,3}(?!\d))/g, "regulation:")
      .replace(/\(\s+/g, "(")
      .replace(/\s+\)/g, ")")
      .replace(/(\d+[a-z]?)\s+\(/g, "$1(")
      .replace(/\)\s+\(/g, ")(")

    const raw = normalized
      .split(/\s+/)
      .map((token) => this.stripOuterPunctuation(token))
      .filter(Boolean)
      .map((token) => token.replace(/^(section|regulation):/, "$1 "))

    // Drop pasted law boilerplate matching the current jurisdiction ("Section
    // 43(2) FOIA" on UK, "Environmental Information (Scotland) Regulations
    // 2004 10(4)(b)" on Scotland) while keeping wrong-jurisdiction clues like
    // "FOISA" on the UK menu and keeping single-word searches like "eir".
    const boilerplate = JURISDICTION_BOILERPLATE[this.whereValue] || SHARED_BOILERPLATE
    const substantive = raw.filter((token) => !boilerplate.has(token))
    return substantive.length > 0 ? substantive : raw
  }

  stripOuterPunctuation(token) {
    let cleaned = token
      .replace(/^[.,;:!?'"(\[]+/, "")
      .replace(/[.,;:!?'"\]]+$/, "")

    while (cleaned.endsWith(")") && this.count(cleaned, ")") > this.count(cleaned, "(")) {
      cleaned = cleaned.slice(0, -1)
    }
    return cleaned
  }

  count(text, char) {
    return text.split(char).length - 1
  }

  resolveToken(token, rows) {
    if (!token.includes("(") || rows.some(({ text }) => text.includes(token))) {
      return { value: token, exactBoundary: false }
    }

    let candidate = token
    while (/\([^()]*\)$/.test(candidate)) {
      candidate = candidate.replace(/\([^()]*\)$/, "")
      if (rows.some(({ text }) => new RegExp(`\\b${this.escapeRegExp(candidate)}(?![0-9a-z])`).test(text))) {
        return { value: candidate, exactBoundary: true }
      }
    }

    return { value: token, exactBoundary: false }
  }

  escapeRegExp(value) {
    return value.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")
  }
}
