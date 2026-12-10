export function bytes(n: number | undefined): string {
  if (!n || n < 0) return "0 B";
  const units = ["B", "KB", "MB", "GB", "TB"];
  let i = 0;
  let v = n;
  while (v >= 1000 && i < units.length - 1) {
    v /= 1000;
    i++;
  }
  return `${v >= 100 || i === 0 ? v.toFixed(0) : v.toFixed(1)} ${units[i]}`;
}

export function duration(seconds: number): string {
  if (!isFinite(seconds) || seconds <= 0) return "";
  if (seconds < 60) return `${Math.ceil(seconds)} s`;
  if (seconds < 3600) return `${Math.ceil(seconds / 60)} min`;
  const h = Math.floor(seconds / 3600);
  const m = Math.round((seconds % 3600) / 60);
  return h >= 48 ? `${Math.round(h / 24)} days` : `${h} h ${m} min`;
}

/** True when version a is later than version b ("1.10.0" is later than "1.9.2"). */
export function newer(a: string, b: string): boolean {
  const pa = a.split(".").map((n) => parseInt(n, 10));
  const pb = b.split(".").map((n) => parseInt(n, 10));
  if (pa.length !== 3 || pb.length !== 3 || [...pa, ...pb].some(isNaN)) return false;
  for (let i = 0; i < 3; i++) if (pa[i] !== pb[i]) return pa[i] > pb[i];
  return false;
}

/** "1 title", "3 titles". */
export function count(n: number, one: string, many = one + "s"): string {
  return `${n} ${n === 1 ? one : many}`;
}

/** Puts text on the clipboard. Outpost is served over plain HTTP on the home
 *  network, where browsers withhold the modern clipboard API, so this falls
 *  back to the older way. */
export async function copyText(text: string): Promise<boolean> {
  try {
    if (navigator.clipboard && window.isSecureContext) {
      await navigator.clipboard.writeText(text);
      return true;
    }
  } catch {
    /* fall through */
  }
  // The text is put on the page, selected and copied as a person would. It is
  // plain text in the page, not a form field: Safari on an iPhone or iPad
  // will not select a read-only field, and one that can be typed in brings up
  // the keyboard and scrolls the page to it.
  const holder = document.createElement("span");
  holder.textContent = text;
  holder.setAttribute("aria-hidden", "true");
  holder.style.cssText = "position:fixed;top:0;left:0;opacity:0;pointer-events:none;white-space:pre;-webkit-user-select:text;user-select:text";
  document.body.appendChild(holder);
  const selection = window.getSelection();
  const before = selection && selection.rangeCount > 0 ? selection.getRangeAt(0) : null;
  let ok = false;
  try {
    const range = document.createRange();
    range.selectNodeContents(holder);
    selection?.removeAllRanges();
    selection?.addRange(range);
    ok = document.execCommand("copy");
  } catch {
    ok = false;
  }
  // Leave the reader's own selection as it was.
  selection?.removeAllRanges();
  if (before) selection?.addRange(before);
  holder.remove();
  return ok;
}

export function libraryBase(port: number): string {
  return `${location.protocol}//${location.hostname}:${port}`;
}
