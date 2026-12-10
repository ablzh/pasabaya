import { Controller } from "@hotwired/stimulus";

export default class extends Controller {
  static targets = ["token"];

  connect() {
    this.readFragment();
  }

  clear() {
    this.tokenTarget.value = "";
    this.tokenTarget.defaultValue = "";
  }

  readFragment() {
    if (!window.location.hash) return;

    // Only an explicit form submission sends the proof to the server.
    this.tokenTarget.value = window.location.hash.slice(1);
    history.replaceState(history.state, "", window.location.pathname);
  }
}
