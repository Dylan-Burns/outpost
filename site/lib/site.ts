// Where Outpost lives.
//
// People type and paste the bare domain. It answers with a redirect to www,
// which is the address the pages are served from, so that is the one given
// to search engines and link previews. Anything that fetches from the bare
// domain (curl -L, the installer, a node) follows the redirect.
export const DOMAIN = "projectoutpost.org";
export const SITE = `https://www.${DOMAIN}`;

/** Where the source lives, for anyone who wants to read it or build it themselves. */
export const REPO = "https://github.com/Dylan-Burns/outpost";

/** The one line that installs Outpost. */
export const INSTALL = `curl -fsSL https://${DOMAIN}/install.sh | sudo bash`;

/** Ollama's own one-line installer, for the optional AI assistant. It works on a Mac and on Linux. */
export const GET_AI = "curl -fsSL https://ollama.com/install.sh | sh";

/** The same two lines for Windows, pasted into PowerShell. */
export const INSTALL_WINDOWS = `irm https://${DOMAIN}/install.ps1 | iex`;
export const GET_AI_WINDOWS = "irm https://ollama.com/install.ps1 | iex";

/** The Windows installer with options: fetched, then run as a block that takes them. */
export function installWindowsWith(options: string): string {
  return `& ([scriptblock]::Create((irm https://${DOMAIN}/install.ps1))) ${options}`;
}
