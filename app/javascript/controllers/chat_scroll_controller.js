import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["messages", "input", "message", "status", "coordinationNotice", "earlier"]
  static values = {
    currentUserId: Number,
    readUrl: String,
    historyUrl: String,
    cursor: Number,
    messagingClosesAt: String,
    historyUnavailableAt: String,
    serverNow: String,
    writable: Boolean
  }

  initialize() {
    this.clockOffset = 0
    this.lastServerNow = null
    this.deadlineMonitoringReady = false
    this.boundCheckAndMarkRead = this.checkAndMarkRead.bind(this)
    this.boundOnScroll = this.onScroll.bind(this)
    this.followLatest = true
    this.boundOnResize = this.onResize.bind(this)
    this.lastMarkedMessageId = 0
    this.boundCheckDeadlines = this.checkDeadlines.bind(this)
    this.boundOnChatOpened = this.onChatOpened.bind(this)
    this.onVisibility = () => this.isForeground() ? this.scheduleSync(0) : this.stopSync()
    this.onStream = (event) => {
      const stream = event.target
      if (stream.action !== "append" || stream.target !== "chat_messages_list" || !this.hasMessagesTarget) return

      // Turbo otherwise moves a duplicate POST / Cable row to the end.
      event.preventDefault()
      this.mergeRows(stream.templateElement.content.cloneNode(true))
      this.scheduleSync(80)
    }
  }

  messageTargetConnected(message) {
    message.dataset.ownMessage = String(Number(message.dataset.senderId) === this.currentUserIdValue)
    if (this.followLatest && this.isForeground()) {
      this.scrollToBottom()
      this.checkAndMarkRead()
    }
  }

  connect() {
    this.deadlineMonitoringReady = true
    this.revoked = false
    this.retryDelay = 0
    this.completeId = this.cursorValue
    document.addEventListener("turbo:before-stream-render", this.onStream)
    document.addEventListener("trip-view:chatClosed", this.onVisibility)
    document.addEventListener("visibilitychange", this.onVisibility)
    window.addEventListener("online", this.onVisibility)
    window.addEventListener("focus", this.onVisibility)
    const source = this.element.querySelector("turbo-cable-stream-source")
    if (source) {
      this.connectionObserver = new MutationObserver(this.onVisibility)
      this.connectionObserver.observe(source, { attributes: true, attributeFilter: ["connected"] })
    }
    this.scheduleSync(0)
    this.updateViewport()
    this.checkDeadlines()
    this.scrollToBottom()
    if (this.hasMessagesTarget) {
      this.messagesTarget.addEventListener("scroll", this.boundOnScroll, { passive: true })
      this.observer = new MutationObserver(() => {
        if (this.followLatest && this.isForeground()) {
          this.scrollToBottom()
        }
        this.checkAndMarkRead()
      })
      this.observer.observe(this.messagesTarget, { childList: true, subtree: true })
    }

    document.addEventListener("visibilitychange", this.boundCheckDeadlines)
    window.addEventListener("focus", this.boundCheckDeadlines)
    document.addEventListener("visibilitychange", this.boundCheckAndMarkRead)
    window.addEventListener("focus", this.boundCheckAndMarkRead)
    document.addEventListener("trip-view:chatOpened", this.boundOnChatOpened)
    window.addEventListener("resize", this.boundOnResize)
    window.visualViewport?.addEventListener("resize", this.boundOnResize)
    window.visualViewport?.addEventListener("scroll", this.boundOnResize)

    requestAnimationFrame(() => {
      this.checkAndMarkRead()
    })
  }

  disconnect() {
    this.stopSync()
    this.connectionObserver?.disconnect()
    document.removeEventListener("turbo:before-stream-render", this.onStream)
    document.removeEventListener("trip-view:chatClosed", this.onVisibility)
    document.removeEventListener("visibilitychange", this.onVisibility)
    window.removeEventListener("online", this.onVisibility)
    window.removeEventListener("focus", this.onVisibility)
    this.deadlineMonitoringReady = false
    if (this.observer) {
      this.observer.disconnect()
    }
    if (this.hasMessagesTarget) {
      this.messagesTarget.removeEventListener("scroll", this.boundOnScroll)
    }
    clearTimeout(this.deadlineTimer)
    document.removeEventListener("visibilitychange", this.boundCheckDeadlines)
    window.removeEventListener("focus", this.boundCheckDeadlines)
    document.removeEventListener("visibilitychange", this.boundCheckAndMarkRead)
    window.removeEventListener("focus", this.boundCheckAndMarkRead)
    document.removeEventListener("trip-view:chatOpened", this.boundOnChatOpened)
    window.removeEventListener("resize", this.boundOnResize)
    window.visualViewport?.removeEventListener("resize", this.boundOnResize)
    window.visualViewport?.removeEventListener("scroll", this.boundOnResize)
  }

  onChatOpened() {
    this.scheduleSync(0)
    requestAnimationFrame(() => {
      this.scrollToBottom()
      this.checkAndMarkRead()
    })
  }

  cursorValueChanged(value) {
    if (!this.deadlineMonitoringReady) return
    this.stopSync()
    this.completeId = value
    this.hasGap = false
    this.scheduleSync(0)
  }

  stopSync() {
    clearTimeout(this.poll)
    this.request?.abort()
    this.request = null
  }

  revoke() {
    if (!this.element.isConnected || this.revoked) return
    this.revoked = true
    this.stopSync()
    clearTimeout(this.deadlineTimer)
    this.element.replaceChildren()
    window.Turbo.visit(window.location.href, { action: "replace" })
  }

  scheduleSync(delay) {
    clearTimeout(this.poll)
    if (this.revoked || !this.hasMessagesTarget || !this.isForeground()) return
    this.poll = setTimeout(() => this.fetchBatch(false), delay)
  }

  loadEarlier() {
    this.fetchBatch(true)
  }

  async fetchBatch(earlier) {
    if (this.request || this.revoked || !this.isForeground() || !this.hasMessagesTarget) return
    if (earlier && !this.hasMessageTarget) return
    const request = new AbortController()
    this.request = request
    const timeout = setTimeout(() => request.abort(), 15000)
    const url = new URL(this.historyUrlValue, location.href)
    if (earlier) url.searchParams.set("before", this.messageTargets[0].dataset.messageId)
    else url.searchParams.set("after", this.completeId)
    if (this.hasEarlierTarget) this.earlierTarget.disabled = true
    let delay = 5000
    try {
      const response = await fetch(url, {
        headers: { Accept: "application/json" }, cache: "no-store", signal: request.signal
      })
      if (this.request !== request) return
      if (response.redirected || [401, 403, 404].includes(response.status)) return this.revoke()
      if (response.status === 409) {
        // An account scrub can remove the cursor itself.
        const missing = Number(url.searchParams.get(earlier ? "before" : "after"))
        this.messageTargets.find(row => Number(row.dataset.messageId) === missing)?.remove()
        this.completeId = 0
        this.hasGap = true
        delay = 0
        return
      }
      if (!response.ok) throw new Error("Chat history unavailable")
      const batch = await response.json()
      if (this.request !== request || !this.hasMessagesTarget || !this.isForeground() || this.revoked) return
      this.retryDelay = 0
      const template = document.createElement("template")
      template.innerHTML = batch.html
      if (batch.html) this.mergeRows(template.content, earlier)
      if (earlier) {
        if (!batch.more && this.hasEarlierTarget) this.earlierTarget.remove()
      } else {
        // Only a contiguous server response advances the read cursor.
        this.completeId = batch.cursor
        this.hasGap = batch.more
        const latest = this.messagesTarget.lastElementChild
        if (batch.more || (latest && Number(latest.dataset.messageId) > batch.cursor)) delay = 0
        this.checkAndMarkRead()
      }
    } catch (error) {
      if (error.name !== "AbortError") {
        this.retryDelay = Math.min(60000, (this.retryDelay || 5000) * 2)
        delay = this.retryDelay
      }
    } finally {
      clearTimeout(timeout)
      if (this.request === request) {
        this.request = null
        if (this.hasEarlierTarget) this.earlierTarget.disabled = false
        this.scheduleSync(delay)
      }
    }
  }

  mergeRows(fragment, earlier = false) {
    const list = this.messagesTarget
    const rows = this.messageTargets
    const anchor = rows.find(row => row.getBoundingClientRect().bottom > list.getBoundingClientRect().top)
    const top = anchor?.getBoundingClientRect().top
    if (earlier) this.followLatest = false
    for (const row of fragment.querySelectorAll("[data-message-id]")) {
      if (document.getElementById(row.id)) continue
      const next = rows.find(item => item.dataset.sentAt > row.dataset.sentAt ||
        (item.dataset.sentAt === row.dataset.sentAt && Number(item.dataset.messageId) > Number(row.dataset.messageId)))
      list.insertBefore(row, next || null)
    }
    if (!this.followLatest && anchor) list.scrollTop += anchor.getBoundingClientRect().top - top
  }

  messagingClosesAtValueChanged() {
    if (this.deadlineMonitoringReady) this.checkDeadlines()
  }

  historyUnavailableAtValueChanged() {
    if (this.deadlineMonitoringReady) this.checkDeadlines()
  }

  serverNowValueChanged() {
    if (this.deadlineMonitoringReady) this.checkDeadlines()
  }

  syncClockOffset() {
    if (!this.hasServerNowValue || this.lastServerNow === this.serverNowValue) return

    this.lastServerNow = this.serverNowValue
    const serverTime = Date.parse(this.serverNowValue)
    this.clockOffset = Number.isFinite(serverTime) ? serverTime - Date.now() : 0
  }

  checkDeadlines() {
    clearTimeout(this.deadlineTimer)
    this.syncClockOffset()
    const now = Date.now() + this.clockOffset
    const history = Date.parse(this.historyUnavailableAtValue)
    const messaging = Date.parse(this.messagingClosesAtValue)
    if (Number.isFinite(history) && now >= history) {
      this.revoked = true
      this.stopSync()
      this.element.replaceChildren()
      this.element.textContent = "Chat history for this trip is no longer available."
      window.Turbo.visit(window.location.href, { action: "replace" })
      return
    }
    if (this.writableValue && Number.isFinite(messaging) && now >= messaging) {
      this.writableValue = false
      const composer = this.element.querySelector("#chat_message_form")
      if (composer) composer.textContent = "Messaging for this trip has closed. You can still read history until scheduled live-database deletion."
      if (this.hasStatusTarget) {
        this.statusTarget.textContent = "Read-only"
        this.statusTarget.className = "px-2.5 py-1 rounded-full text-xs font-semibold bg-neutral-100 text-neutral-600 dark:bg-neutral-800 dark:text-neutral-400"
      }
      if (this.hasCoordinationNoticeTarget) this.coordinationNoticeTarget.textContent = "Trip canceled. Messaging is closed. Chat history remains readable until scheduled deletion."
      this.checkDeadlines()
      return
    }
    const next = [history, this.writableValue ? messaging : NaN].filter(time => Number.isFinite(time) && time > now)
    if (next.length) this.deadlineTimer = setTimeout(this.boundCheckDeadlines, Math.min(Math.min(...next) - now + 1, 2147483647))
  }

  updateViewport() {
    const viewport = window.visualViewport
    this.element.style.setProperty("--chat-viewport-height", `${viewport?.height ?? window.innerHeight}px`)
    this.element.style.setProperty("--chat-viewport-top", `${viewport?.offsetTop ?? 0}px`)
  }

  onResize() {
    this.updateViewport()
    if (this.isForeground() && this.followLatest) {
      this.scrollToBottom()
    }
  }

  onScroll() {
    if (this.disclosureScrollState) return

    this.followLatest = this.isAtBottom()
    this.checkAndMarkRead()
  }

  prepareDisclosureToggle() {
    if (!this.hasMessagesTarget) return

    this.disclosureScrollState = { followLatest: this.followLatest, top: this.messagesTarget.scrollTop }
  }

  deadlineDetailsToggled() {
    const state = this.disclosureScrollState
    if (!state || !this.hasMessagesTarget) return

    // The toggle has applied its layout. Restore now so a later user scroll or
    // toggle cannot be overwritten by an animation frame holding an older state.
    this.followLatest = state.followLatest
    this.messagesTarget.scrollTop = state.followLatest ? this.messagesTarget.scrollHeight : state.top
    this.disclosureScrollState = null
    this.checkAndMarkRead()
  }

  scrollToBottom() {
    if (!this.hasMessagesTarget) return

    requestAnimationFrame(() => {
      if (!this.hasMessagesTarget || !this.followLatest) return
      this.messagesTarget.scrollTop = this.messagesTarget.scrollHeight
      this.checkAndMarkRead()
    })
  }

  resetInput() {
    if (this.hasInputTarget) {
      this.inputTarget.value = ""
    }
  }

  isForeground() {
    if (document.visibilityState === "hidden") return false
    return this.element.getClientRects().length > 0 && !this.element.closest(".hidden")
  }

  isAtBottom() {
    if (!this.hasMessagesTarget) return false
    const threshold = 50
    const distanceToBottom = this.messagesTarget.scrollHeight - this.messagesTarget.scrollTop - this.messagesTarget.clientHeight
    return distanceToBottom <= threshold
  }

  checkAndMarkRead() {
    if (!this.hasReadUrlValue || !this.hasMessagesTarget) return
    if (!this.isForeground()) return
    if (!this.isAtBottom()) return

    const messages = this.messageTargets
    if (messages.length === 0) return

    const lastMessage = messages[messages.length - 1]
    const lastMessageId = Number(lastMessage.dataset.messageId)
    if (!lastMessageId || lastMessageId !== this.completeId || this.hasGap || lastMessageId <= this.lastMarkedMessageId) return

    this.sendMarkRead(lastMessageId)
  }

  sendMarkRead(lastMessageId) {
    this.lastMarkedMessageId = lastMessageId

    const formData = new FormData()
    formData.append("last_message_id", lastMessageId)
    const csrfToken = document.querySelector('meta[name="csrf-token"]')?.getAttribute("content")

    fetch(this.readUrlValue, {
      method: "POST",
      headers: {
        "X-CSRF-Token": csrfToken,
        "Accept": "application/json"
      },
      body: formData
    }).then((response) => {
      if (response.redirected || [401, 403, 404].includes(response.status)) this.revoke()
      if (!response.ok) this.lastMarkedMessageId = 0
    }).catch(() => {
      this.lastMarkedMessageId = 0
    })
  }
}
