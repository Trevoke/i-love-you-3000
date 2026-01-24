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
      handle: ".drag-handle",
      ghostClass: "opacity-50",
      onEnd: function(evt) {
        // Collect ALL item IDs (nodes and fan markers) - order matters
        let ids = Array.from(el.children).map(child => child.dataset.id)
        // Target the LiveComponent, not the parent LiveView
        hook.pushEventTo("#dag-editor", "reorder", {ids: ids})
      }
    })
  }
}

Hooks.AutoDismissFlash = {
  mounted() {
    // Auto-dismiss after 5 seconds
    this.timer = setTimeout(() => {
      this.dismiss()
    }, 5000)
  },

  destroyed() {
    if (this.timer) clearTimeout(this.timer)
  },

  dismiss() {
    const kind = this.el.dataset.kind
    this.pushEvent("lv:clear-flash", {key: kind})
    this.el.style.display = 'none'
  }
}

Hooks.IndeterminateCheckbox = {
  mounted() {
    this.el.indeterminate = this.el.dataset.indeterminate === "true"
  },
  updated() {
    this.el.indeterminate = this.el.dataset.indeterminate === "true"
  }
}

Hooks.ChatAutoScroll = {
  mounted() {
    this.observer = new MutationObserver((mutations) => {
      for (const mutation of mutations) {
        if (mutation.type === 'childList' && mutation.addedNodes.length > 0) {
          // Find the last added message element (skip text nodes)
          const addedElements = Array.from(mutation.addedNodes).filter(
            node => node.nodeType === Node.ELEMENT_NODE
          )
          if (addedElements.length === 0) continue

          const newMessage = addedElements[addedElements.length - 1]
          this.scrollToMessage(newMessage)
        }
      }
    })

    this.observer.observe(this.el, { childList: true })
  },

  destroyed() {
    if (this.observer) {
      this.observer.disconnect()
    }
  },

  scrollToMessage(messageEl) {
    const container = this.el
    const containerHeight = container.clientHeight
    const messageHeight = messageEl.offsetHeight
    const messageTop = messageEl.offsetTop

    if (messageHeight <= containerHeight) {
      // Short message: scroll to bottom to see entire message
      container.scrollTop = container.scrollHeight
    } else {
      // Long message: scroll so message top is at container top
      container.scrollTop = messageTop
    }
  }
}

Hooks.ResizablePanel = {
  mounted() {
    this.storageKey = this.el.dataset.storageKey || 'panel-width'
    this.minWidth = parseInt(this.el.dataset.minWidth) || 300
    this.maxWidth = parseInt(this.el.dataset.maxWidth) || 800
    this.isResizing = false
    this.startX = 0
    this.startWidth = 0

    // Apply saved width
    this.applyStoredWidth()

    // Use event delegation on panel to survive LiveView patches
    this.el.addEventListener('mousedown', (e) => {
      if (!e.target.hasAttribute('data-resize-handle')) return

      this.isResizing = true
      this.startX = e.clientX
      this.startWidth = this.el.offsetWidth
      document.body.style.cursor = 'ew-resize'
      document.body.style.userSelect = 'none'
      e.preventDefault()
    })

    document.addEventListener('mousemove', (e) => {
      if (!this.isResizing) return

      const delta = this.startX - e.clientX
      let newWidth = Math.min(this.maxWidth, Math.max(this.minWidth, this.startWidth + delta))
      this.el.style.width = newWidth + 'px'
    })

    document.addEventListener('mouseup', () => {
      if (this.isResizing) {
        this.isResizing = false
        document.body.style.cursor = ''
        document.body.style.userSelect = ''
        localStorage.setItem(this.storageKey, this.el.offsetWidth)
      }
    })
  },

  updated() {
    // Re-apply width after LiveView re-renders
    this.applyStoredWidth()
  },

  applyStoredWidth() {
    const savedWidth = localStorage.getItem(this.storageKey)
    if (savedWidth) {
      this.el.style.width = savedWidth + 'px'
    }
  }
}

let csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")

let liveSocket = new LiveSocket("/live", Socket, {
  params: {_csrf_token: csrfToken},
  hooks: Hooks
})

liveSocket.connect()

window.liveSocket = liveSocket
