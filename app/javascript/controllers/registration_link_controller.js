import { Controller } from "@hotwired/stimulus";

export default class extends Controller {
  static targets = ["form", "token", "status", "completion"];
  static values = { openOnConnect: Boolean };

  connect() {
    if (this.openOnConnectValue) this.open();
  }

  open() {
    const fragment = window.location.hash.slice(1);
    if (!fragment) return;

    // Fragments stay in the browser. Send the proof only in the form body.
    let token;
    try {
      token = decodeURIComponent(fragment);
    } catch {
      return;
    }
    if (document.getElementById(token)) return;

    this.tokenTarget.value = token;
    this.formTarget.requestSubmit();
  }

  showProgress({ detail: { formSubmission } }) {
    this.activeSubmission = formSubmission;
    this.completionTarget.inert = true;
    this.statusTarget.textContent = "Checking your sign-up link…";
  }

  hideProgress({ detail: { formSubmission } }) {
    if (formSubmission !== this.activeSubmission) return;

    this.activeSubmission = null;
    this.completionTarget.inert = false;
    this.statusTarget.textContent = "";
  }
}
