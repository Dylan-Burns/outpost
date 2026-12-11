import type { Metadata } from "next";
import BetaForm from "../components/BetaForm";

export const metadata: Metadata = {
  title: "Join the beta",
  description: "Ask to try the Outpost app for iPhone, iPad and Mac before it reaches the App Store.",
};

export default function Beta() {
  return (
    <>
      <div className="page-head">
        <div className="wrap">
          <h1>Join the beta</h1>
          <p className="lede">
            The Outpost app makes an iPhone, an iPad or a Mac the Outpost itself: the library, the maps and the assistant on the device, working
            with no internet. Try it before it reaches the App Store.
          </p>
        </div>
      </div>
      <section>
        <div className="wrap">
          <div className="prose beta-page">
            <BetaForm />
            <h2>How it works</h2>
            <ul>
              <li>We send an invitation from Apple&apos;s TestFlight to the email you give, as places open.</li>
              <li>Install TestFlight from the App Store, open the invitation, and install Outpost from there.</li>
              <li>It is free. Builds last 90 days; TestFlight updates them for you.</li>
              <li>Tell us what breaks: TestFlight has a feedback button, and screenshots you take in the app can be sent with a note.</li>
            </ul>
          </div>
        </div>
      </section>
    </>
  );
}
