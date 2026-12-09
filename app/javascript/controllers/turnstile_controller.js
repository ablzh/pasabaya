import { Controller } from "@hotwired/stimulus";

let scriptReady;

function loadTurnstile() {
  scriptReady ||= new Promise((resolve, reject) => {
    const script = document.createElement("script");
    script.src = "https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit";
    script.async = true;

    const failed = () => {
      script.remove();
      reject(new Error("Turnstile could not load"));
    };
    script.onload = () => {
      if (typeof window.turnstile?.render !== "function") return failed();
      resolve(window.turnstile);
    };
    script.onerror = failed;
    document.head.append(script);
  }).catch(error => {
    scriptReady = null;
    throw error;
  });

  return scriptReady;
}

export default class extends Controller {
  static targets = ["widget", "response", "submit", "status"];
  static values = { siteKey: String, action: String };

  async connect() {
    this.updateResponse("");
    try {
      const turnstile = await loadTurnstile();
      if (!this.element.isConnected || this.widgetId) return;

      this.widgetId = turnstile.render(this.widgetTarget, {
        sitekey: this.siteKeyValue,
        action: this.actionValue,
        theme: "auto",
        size: this.widgetTarget.clientWidth < 300 ? "compact" : "flexible",
        "response-field": false,
        callback: token => this.updateResponse(token),
        "expired-callback": () => this.updateResponse(""),
        "timeout-callback": () => this.updateResponse("", "The security check timed out. Try again."),
        "error-callback": () => this.updateResponse("", "The security check could not finish. If it keeps failing, reload this page.")
      });
    } catch {
      this.updateResponse("", "The security check could not load. Reload this page and try again.");
    }
  }

  disconnect() {
    if (this.widgetId) window.turnstile.remove(this.widgetId);
    this.widgetId = null;
  }

  reset() {
    if (!this.element.isConnected || !this.widgetId) return;

    this.updateResponse("");
    window.turnstile.reset(this.widgetId);
  }

  syncControls() {
    if (!this.element.isConnected) return;

    this.responseTarget.value = this.token || "";
    this.submitTarget.disabled = !this.token;
  }

  updateResponse(token, message = "") {
    if (!this.element.isConnected) return;

    this.token = token;
    this.syncControls();
    this.statusTarget.textContent = message;
    this.statusTarget.hidden = !message;
  }
}
