// The lines people paste on the Outpost computer differ with the system it
// runs: Terminal and sudo on a Mac or Linux, an administrator PowerShell on
// Windows. The node says which it is in /api/status.

let hostOS = "";

/** Remember the system the node runs on ("linux", "darwin" or "windows"). */
export function setHostOS(os: string | undefined) {
  hostOS = os || "";
}

const SITE = "https://projectoutpost.org";

export type HostLines = {
  /** Where to paste a line that needs an administrator, as in "paste this line into …". */
  adminWindow: string;
  /** Where to paste a line that must not be run as an administrator. */
  userWindow: string;
  /** The installer does it all: run again it updates, with a flag it removes. */
  update: string;
  removeProgram: string;
  removeAll: string;
  /** The outpost command, ready for "setup-code" or "reset-admin" after it. */
  cli: string;
  /** Ollama's own one-line installer. */
  getAI: string;
};

export function hostLines(): HostLines {
  if (hostOS === "windows") {
    // With options, the Windows installer is fetched and run as a block.
    const withOptions = (flags: string) => `& ([scriptblock]::Create((irm ${SITE}/install.ps1))) ${flags}`;
    return {
      adminWindow: "a PowerShell window opened with “Run as administrator”",
      userWindow: "an ordinary PowerShell window (not an administrator one)",
      update: `irm ${SITE}/install.ps1 | iex`,
      removeProgram: withOptions("-Uninstall"),
      removeAll: withOptions("-Uninstall -Purge"),
      cli: '& "$env:ProgramFiles\\Outpost\\bin\\outpost.exe"',
      getAI: "irm https://ollama.com/install.ps1 | iex",
    };
  }
  // The same lines work on a Mac and on Linux.
  const update = `curl -fsSL ${SITE}/install.sh | sudo bash`;
  return {
    adminWindow: "Terminal",
    userWindow: "Terminal",
    update,
    removeProgram: `${update} -s -- --uninstall`,
    removeAll: `${update} -s -- --uninstall --purge`,
    cli: "sudo /opt/outpost/cli/outpost",
    getAI: "curl -fsSL https://ollama.com/install.sh | sh",
  };
}
