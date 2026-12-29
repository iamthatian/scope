// Injected in the active tab only after an explicit click.
export function article() {
  const selection = window.getSelection()?.toString().trim();
  const main = document.querySelector("article") || document.querySelector("main");
  const text = selection || main?.innerText.trim() || "";
  return { title: document.title, text, source: location.href };
}

function sourceURL(source) {
  const url = URL.parse(source);
  if (!url || !["http:", "https:"].includes(url.protocol) || url.username || url.password)
    throw Error("invalidURL");
  return url;
}

export function markdown({title, text, source}) {
  const url = sourceURL(source);
  if (!text.trim()) throw Error("selectText");
  const name = title.trim().replace(/[\r\n]+/g," ") || url.hostname;
  const link = url.href.replaceAll("(", "%28").replaceAll(")", "%29");
  const body = "# " + name + "\n\n" + text.trim() + "\n\n[Source](" + link + ")\n";
  if (new TextEncoder().encode(body).length > 32 * 1024 * 1024)
    throw Error("tooLarge");
  const file = Array.from(name.replace(/[^\p{L}\p{N} _-]/gu, "_")).slice(0,50).join("") + ".md";
  return {file, body};
}

export function taskURL({title, text, source}) {
  if (!title.trim()) throw Error("missingTitle");
  const page = sourceURL(source);
  // Foundation URLComponents treats '+' as a literal plus.
  const params = new URLSearchParams({title:title.trim(), text:text.trim(), source:page.href});
  const url = "haru-tasks://clip?" + params.toString().replaceAll("+", "%20");
  if (url.length > 32768) throw Error("tooLong");
  return url;
}
