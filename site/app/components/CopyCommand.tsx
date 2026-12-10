"use client";
import { useState } from "react";

/** A line to paste, with a button that copies it. `prompt` is what the terminal shows before it: "$" in Terminal, "PS>" in PowerShell. */
export default function CopyCommand({ command, label = "Copy", prompt = "$" }: { command: string; label?: string; prompt?: string }) {
  const [copied, setCopied] = useState(false);
  return (
    <div className="command">
      <code>
        <span className="prompt" aria-hidden="true">{prompt} </span>
        {/* One span per word, so a wrapped command breaks between flags and never inside one. */}
        {command.split(" ").map((word, i) => (
          <span key={i}>
            {i > 0 && " "}
            <span className="word">{word}</span>
          </span>
        ))}
      </code>
      <button
        type="button"
        onClick={async () => {
          try {
            await navigator.clipboard.writeText(command);
            setCopied(true);
            setTimeout(() => setCopied(false), 1800);
          } catch {
            /* clipboard blocked: the text is still selectable */
          }
        }}
        aria-label={copied ? "Copied" : `Copy command: ${command}`}
        data-copied={copied || undefined}
      >
        {copied ? "Copied" : label}
      </button>
    </div>
  );
}
