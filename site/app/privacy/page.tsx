import type { Metadata } from "next";
import Link from "next/link";
import { REPO } from "@/lib/site";

export const metadata: Metadata = {
  title: "Privacy",
  description: "What Outpost connects to, and what it keeps: nothing about you leaves your device or your computer.",
};

export default function Privacy() {
  return (
    <>
      <div className="page-head">
        <div className="wrap">
          <h1>Privacy</h1>
          <p className="lede">Outpost has no accounts, no analytics and no advertising. Nothing about you is collected, by us or by anyone through us.</p>
        </div>
      </div>
      <section>
        <div className="wrap doc">
          <article className="prose">
            <h2 id="keeps">What Outpost keeps</h2>
            <p>
              What you choose to download (archives, maps and AI models), your choices and your settings. All of it stays on the device or
              computer Outpost runs on. In the app for iPhone, iPad and Mac it is kept inside the app and left out of the device&apos;s backups, because
              all of it can be downloaded again. Deleting the app deletes it.
            </p>
            <p>
              Questions you ask the assistant are answered on the device itself, by a model stored there. They are not sent anywhere and not kept
              after you close the page.
            </p>
            <h2 id="connects">What Outpost connects to</h2>
            <p>Only when there is internet, and only for what you asked for:</p>
            <ul>
              <li>
                <strong>projectoutpost.org</strong>, for the signed list of what can be downloaded, and the map fonts and icons. On a computer,
                also the number of the newest release.
              </li>
              <li>
                <strong>The publishers of what you choose</strong>: download.kiwix.org for archives, build.protomaps.com for maps, and Hugging
                Face for AI models in the app (Ollama on a computer).
              </li>
            </ul>
            <p>
              These requests carry what any download does: your device&apos;s internet address, and a line naming the program as Outpost and its
              version. Nothing else is sent: no identifier, no list of what you have, no questions. The publishers&apos; own privacy policies apply
              to their servers. You can turn off looking for new titles under Settings, and Outpost then connects to nothing until you download
              something.
            </p>
            <h2 id="check">Checking this</h2>
            <p>
              Outpost is free software, so none of this has to be taken on trust: <a href={REPO}>its source is public</a>. The app&apos;s privacy
              label in the App Store says the same: no data collected.
            </p>
            <p>
              Questions about privacy: see <Link href="/support">Support</Link>.
            </p>
          </article>
        </div>
      </section>
    </>
  );
}
