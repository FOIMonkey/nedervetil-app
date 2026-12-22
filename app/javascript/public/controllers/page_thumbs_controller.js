import { Controller } from "@hotwired/stimulus"

// Lazy-load sidebar thumbnails from preview strips or already-loaded page images.
export default class extends Controller {
  static values = { strips: Array }

  connect() {
    if (!("IntersectionObserver" in window)) { return }
    const pagesView = document.getElementById("document-pages-view")
    if (!pagesView) { return }

    const links = new Map()
    this.strips = this.stripsValue
    this.listeners = new AbortController()
    this.previews = new IntersectionObserver(entries => {
      entries.forEach(({ isIntersecting, target }) => {
        if (!isIntersecting) { return }
        this.previews.unobserve(target)
        this.preview(target)
      })
    })
    this.element.querySelectorAll("[data-document-thumb]").forEach(link => {
      links.set(link.dataset.documentThumb, link)
      this.previews.observe(link)
    })

    this.observer = new IntersectionObserver(entries => {
      entries.forEach(({ isIntersecting, target }) => {
        if (!isIntersecting) { return }
        const link = links.get(target.id)
        if (!link) { return }
        this.current?.removeAttribute("aria-current")
        this.current = link
        link.setAttribute("aria-current", "true")
        this.reveal(link)
      })
    }, { rootMargin: "-40% 0px -55% 0px" })
    pagesView.querySelectorAll(".document-page").forEach(page => this.observer.observe(page))
  }

  // Prefer loaded full page; fall back to numbered link if strip is unavailable.
  preview(link) {
    const page = document.getElementById(link.dataset.documentThumb)
    const image = page?.querySelector(".document-paper img")
    const holder = link.querySelector(".document-thumbs__preview")
    if (!image || !holder) { return }

    const options = { once: true, signal: this.listeners.signal }
    const drawPage = () => this.draw(holder, image)
    if (image.naturalWidth) { return drawPage() }
    image.addEventListener("load", drawPage, options)

    const number = Number(page.id.slice("page-".length))
    const strip = this.strips.find(s => number >= s.first && number < s.first + s.count)
    if (!strip) { return }

    // Deduplicate concurrent strip requests per group (strip responses are no-store).
    if (!strip.image) {
      strip.image = new Image()
      strip.image.fetchPriority = "low"
      strip.image.src = strip.url
    }
    const drawTile = () => {
      if (!image.naturalWidth && strip.image.naturalWidth) {
        this.draw(holder, image, strip, number - strip.first)
      }
    }
    if (strip.image.complete) { return drawTile() }
    strip.image.addEventListener("load", drawTile, options)
  }

  draw(holder, image, strip, row) {
    const width = image.naturalWidth || Number(image.getAttribute("width"))
    const height = image.naturalHeight || Number(image.getAttribute("height"))
    if (!width || !height) { return }
    const canvas = document.createElement("canvas")
    const context = canvas.getContext("2d")
    if (!context) { return }
    const tileWidth = strip ? strip.image.naturalWidth : 84
    const tileHeight = strip ? strip.image.naturalHeight / strip.count : 116
    const scale = Math.min(tileWidth / width, tileHeight / height)
    const w = Math.max(1, Math.round(width * scale))
    const h = Math.max(1, Math.round(height * scale))
    canvas.width = w
    canvas.height = h
    if (strip) {
      context.drawImage(strip.image, 0, row * tileHeight, w, h, 0, 0, w, h)
    } else {
      context.drawImage(image, 0, 0, w, h)
    }
    holder.replaceChildren(canvas)
  }

  // Scroll thumbnail list only when the reader is not actively hovering or focusing it.
  reveal(link) {
    const list = this.element
    if (list.scrollHeight <= list.clientHeight || list.matches(":hover, :focus-within")) { return }
    const frame = list.getBoundingClientRect()
    const item = link.getBoundingClientRect()
    const inset = parseFloat(getComputedStyle(list).paddingTop)
    if (item.top < frame.top + inset) {
      list.scrollTop += item.top - frame.top - inset
    } else if (item.bottom > frame.bottom - inset) {
      list.scrollTop += item.bottom - frame.bottom + inset
    }
  }

  disconnect() {
    this.observer?.disconnect()
    this.previews?.disconnect()
    this.listeners?.abort()
    this.strips = []
    this.current?.removeAttribute("aria-current")
    this.current = null
  }
}
