"use client";
// The form on /beta: a first and last name and an email, sent to /api/beta.
import { useState } from "react";
import { checkBetaRequest } from "@/lib/beta";

type State = { kind: "idle" } | { kind: "sending" } | { kind: "done" } | { kind: "error"; message: string };

export default function BetaForm() {
  const [state, setState] = useState<State>({ kind: "idle" });

  async function submit(e: React.FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const data = Object.fromEntries(new FormData(e.currentTarget));
    const checked = checkBetaRequest(data);
    if (!checked.ok) return setState({ kind: "error", message: checked.error });
    setState({ kind: "sending" });
    try {
      const res = await fetch("/api/beta", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(data) });
      if (res.ok) return setState({ kind: "done" });
      const body = await res.json().catch(() => ({}));
      setState({ kind: "error", message: body.error || "That did not go through. Please try again." });
    } catch {
      setState({ kind: "error", message: "That did not go through. Check your connection and try again." });
    }
  }

  if (state.kind === "done") {
    return (
      <div className="beta-done" role="status">
        <h2>You&apos;re on the list</h2>
        <p>
          We&apos;ll email you an invitation from Apple&apos;s TestFlight when there&apos;s a place. Install TestFlight from the App Store, then
          open the invitation on your iPhone, iPad or Mac.
        </p>
      </div>
    );
  }

  return (
    <form className="beta-form" onSubmit={submit} noValidate>
      <div className="beta-names">
        <label>
          <span className="label">First name</span>
          <input name="firstName" autoComplete="given-name" maxLength={60} required />
        </label>
        <label>
          <span className="label">Last name</span>
          <input name="lastName" autoComplete="family-name" maxLength={60} required />
        </label>
      </div>
      <label>
        <span className="label">Email</span>
        <input name="email" type="email" autoComplete="email" inputMode="email" maxLength={254} required />
      </label>
      {/* Left empty by people; bots fill it in. */}
      <label className="beta-trap" aria-hidden="true">
        Website <input name="website" tabIndex={-1} autoComplete="off" />
      </label>
      {state.kind === "error" && (
        <p className="beta-error" role="alert">
          {state.message}
        </p>
      )}
      <button type="submit" className="btn" disabled={state.kind === "sending"}>
        {state.kind === "sending" ? "Sending…" : "Request beta access"}
      </button>
      <p className="beta-small">
        Your name and email are used only to send the TestFlight invitation, and deleted when the beta ends. See{" "}
        <a href="/privacy#beta">Privacy</a>.
      </p>
    </form>
  );
}
