import "phoenix_html"
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import Sortable from "sortablejs"

let Hooks = {}

Hooks.Sortable = {
  mounted() {
    let el = this.el
    let hook = this

    new Sortable(el, {
      animation: 150,
      handle: ".cursor-move",
      ghostClass: "opacity-50",
      onEnd: function(evt) {
        let ids = Array.from(el.children).map(child => child.dataset.id)
        hook.pushEvent("reorder", {ids: ids})
      }
    })
  }
}

Hooks.ResizablePanel = {
  mounted() {
    const panel = this.el
    const handle = panel.querySelector('[data-resize-handle]')
    const storageKey = panel.dataset.storageKey || 'panel-width'
    const minWidth = parseInt(panel.dataset.minWidth) || 300
    const maxWidth = parseInt(panel.dataset.maxWidth) || 800

    // Restore saved width
    const savedWidth = localStorage.getItem(storageKey)
    if (savedWidth) {
      panel.style.width = savedWidth + 'px'
    }

    let isResizing = false
    let startX = 0
    let startWidth = 0

    handle.addEventListener('mousedown', (e) => {
      isResizing = true
      startX = e.clientX
      startWidth = panel.offsetWidth
      document.body.style.cursor = 'ew-resize'
      document.body.style.userSelect = 'none'
      e.preventDefault()
    })

    document.addEventListener('mousemove', (e) => {
      if (!isResizing) return

      // Panel is on the right, so dragging left increases width
      const delta = startX - e.clientX
      let newWidth = Math.min(maxWidth, Math.max(minWidth, startWidth + delta))
      panel.style.width = newWidth + 'px'
    })

    document.addEventListener('mouseup', () => {
      if (isResizing) {
        isResizing = false
        document.body.style.cursor = ''
        document.body.style.userSelect = ''
        // Save width to localStorage
        localStorage.setItem(storageKey, panel.offsetWidth)
      }
    })
  }
}

let csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")

let liveSocket = new LiveSocket("/live", Socket, {
  params: {_csrf_token: csrfToken},
  hooks: Hooks
})

liveSocket.connect()

window.liveSocket = liveSocket
