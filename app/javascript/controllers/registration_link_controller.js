import { Controller } from "@hotwired/stimulus";

export default class extends Controller {
  static targets = ["token", "status"];

  connect() {
    const fragment = window.location.hash.slice(1);
    if (!fragment) return;

    // Fragments stay in the browser. Send the proof only in the form body.
    try {
      this.tokenTarget.value = decodeURIComponent(fragment);
    } catch {
      return;
    }

    this.statusTarget.textContent = "Checking your sign-up link…";
    this.element.requestSubmit();
  }
}
