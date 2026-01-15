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

let csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")

let liveSocket = new LiveSocket("/live", Socket, {
  params: {_csrf_token: csrfToken},
  hooks: Hooks
})

liveSocket.connect()

window.liveSocket = liveSocket
