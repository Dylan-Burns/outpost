import type { Metadata } from "next";
import Link from "next/link";
import { REPO } from "@/lib/site";

export const metadata: Metadata = {
  title: "Support",
  description: "How to get help with Outpost, on a computer or in the app for iPhone, iPad and Mac.",
};

export default function Support() {
  return (
    <>
      <div className="page-head">
        <div className="wrap">
          <h1>Support</h1>
          <p className="lede">Most answers are on the help pages. For anything else, the project&apos;s issue tracker is read by the people who build it.</p>
        </div>
      </div>
      <section>
        <div className="wrap doc">
          <article className="prose">
            <h2 id="first">First, the help pages</h2>
            <ul>
              <li><Link href="/install">Install guide</Link>: setting Outpost up on a computer, and the app for iPhone, iPad and Mac.</li>
              <li><Link href="/docs">Help and answers</Link>: what Outpost is, common questions, and what to do when something goes wrong.</li>
            </ul>
            <h2 id="ask">Asking for help, or reporting a problem</h2>
            <p>
              Open an issue at <a href={`${REPO}/issues`}>github.com/Dylan-Burns/outpost/issues</a>. Say what you were doing, what you expected
              and what happened instead, and which device or computer it was on. A screenshot helps. Please do not put anything private in an
              issue: it is public.
            </p>
            <p>
              In the app, the version is under Settings. On a computer, the installer and the dashboard&apos;s Settings page show it.
            </p>
            <h2 id="security">Security problems</h2>
            <p>
              Please do not report a security problem in a public issue. The <a href={`${REPO}/blob/main/SECURITY.md`}>security policy</a> says
              how to report one privately.
            </p>
            <h2 id="medical">Medical questions</h2>
            <p>
              Outpost is a reference, not a doctor, and its maintainers cannot give medical advice. In an emergency, call your local emergency
              number.
            </p>
          </article>
        </div>
      </section>
    </>
  );
}
