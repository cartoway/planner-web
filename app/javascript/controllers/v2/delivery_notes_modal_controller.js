import { Controller } from '@hotwired/stimulus'
import { renderStreamMessage } from '@hotwired/turbo'
import { clearBootstrapModalLock } from 'lib/clear_bootstrap_modal_lock'

const MODAL_ID = 'operation-send-delivery-notes'

// Owns send-delivery-notes button/modal inject + open (keeps operation-show thinner).
export default class extends Controller {
  static values = { uiUrl: String }

  connect () {
    // Delivery-notes buttons omit data-bs-toggle (see _send_delivery_notes_button).
    this._onOpenClick = (event) => {
      const trigger = event.target.closest(`[data-bs-target="#${MODAL_ID}"]`)
      if (!trigger || trigger.disabled || !this.uiUrlValue) return
      event.preventDefault()
      event.stopPropagation()
      if (this._opening) return
      // Mark injected so a concurrent live ensureUi() does not teardown an open modal.
      this._requested = true
      this._opening = true
      this._refresh({ openModal: true }).finally(() => {
        this._opening = false
      })
    }
    this.element.addEventListener('click', this._onOpenClick, true)
  }

  disconnect () {
    if (this._onOpenClick) {
      this.element.removeEventListener('click', this._onOpenClick, true)
      this._onOpenClick = null
    }
  }

  // First exportable stop: inject button+modal when absent, then open.
  ensureUi () {
    if (this._requested || !this.uiUrlValue) return
    this._requested = true
    if (document.getElementById(MODAL_ID)) return
    this._refresh({ openModal: true }).then((ok) => {
      if (!ok) this._requested = false
    })
  }

  async _refresh ({ openModal = false } = {}) {
    const url = this.uiUrlValue
    if (!url) return false
    const gen = (this._gen = (this._gen || 0) + 1)
    try {
      const res = await fetch(url, {
        headers: { Accept: 'text/vnd.turbo-stream.html' },
        credentials: 'same-origin'
      })
      if (gen !== this._gen) return false
      if (!res.ok) return false
      const contentType = res.headers.get('Content-Type') || ''
      if (!contentType.includes('turbo-stream')) return false
      const html = await res.text()
      if (gen !== this._gen) return false
      this._teardown()
      renderStreamMessage(html)
      if (openModal) this._show()
      return true
    } catch (_err) {
      return false
    }
  }

  _teardown () {
    const modal = document.getElementById(MODAL_ID)
    const instance = modal && window.bootstrap?.Modal?.getInstance(modal)
    if (instance) instance.dispose()
    modal?.classList.remove('show', 'showing')
    clearBootstrapModalLock()
  }

  _show () {
    const modal = document.getElementById(MODAL_ID)
    if (!modal || !window.bootstrap?.Modal) return
    window.bootstrap.Modal.getOrCreateInstance(modal).show()
  }
}
