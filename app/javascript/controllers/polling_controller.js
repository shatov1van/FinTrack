import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static values = { url: String, interval: { type: Number, default: 2000 } }

  connect() {
    this.timer = window.setInterval(() => this.refresh(), this.intervalValue)
  }

  disconnect() {
    window.clearInterval(this.timer)
  }

  async refresh() {
    if (this.refreshing || document.hidden || this.element.contains(document.activeElement)) return

    this.refreshing = true
    try {
      const response = await fetch(this.urlValue, {
        cache: "no-store",
        headers: { "Accept": "text/html" }
      })
      if (!response.ok) throw new Error(`Polling request failed: ${response.status}`)

      const html = await response.text()
      const page = new DOMParser().parseFromString(html, "text/html")
      const next = page.querySelector("[data-controller~='polling']")
      if (next) this.element.innerHTML = next.innerHTML
    } catch (error) {
      console.error("Page refresh failed", error)
    } finally {
      this.refreshing = false
    }
  }
}
