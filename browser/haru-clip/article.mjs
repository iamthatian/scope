// Injected in the active tab only after an explicit click.
export function article() {
  const selection = window.getSelection()?.toString().trim();
  const main = document.querySelector("article") || document.querySelector("main");
  const text = selection || main?.innerText.trim() || "";
  return { title: document.title, text, source: location.href };
}

export function markdown({title, text, source}) {
  const url = new URL(source);
  if (!["http:", "https:"].includes(url.protocol) || url.username || url.password)
    throw Error("Use an HTTP or HTTPS source without credentials.");
  if (!text.trim()) throw Error("Select some text on the page first.");
  const name = title.trim().replace(/[\r\n]+/g," ") || url.hostname;
  const link = url.href.replaceAll("(", "%28").replaceAll(")", "%29");
  const body = "# " + name + "\n\n" + text.trim() + "\n\n[Source](" + link + ")\n";
  if (new TextEncoder().encode(body).length > 32 * 1024 * 1024)
    throw Error("Select less than 32 MiB of text.");
  const file = Array.from(name.replace(/[^\p{L}\p{N} _-]/gu, "_")).slice(0,50).join("") + ".md";
  return {file, body};
}
