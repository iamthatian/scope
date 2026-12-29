import assert from "node:assert/strict";
import {readFile, readdir} from "node:fs/promises";

const root = new URL("../../browser/haru-clip/", import.meta.url);
const load = async path => JSON.parse(await readFile(new URL(path, root), "utf8"));
const manifest = await load("manifest.json");
for (const locale of await readdir(new URL("_locales/", root))) {
  const messages = await load(`_locales/${locale}/messages.json`);
  const fields = Object.fromEntries(["title", "text", "source", "name", "message", "save", "task"]
    .map(id => [id, {setAttribute(key, value) { this[key] = value; }}]));
  const dir = locale === "ar" ? "rtl" : "ltr";
  globalThis.location = {};
  globalThis.document = {documentElement: {}, getElementById: id => fields[id]};
  globalThis.browser = {
    i18n: {
      getUILanguage: () => locale.replace("_", "-"),
      getMessage: key => key === "@@bidi_dir" ? dir : messages[key].message,
    },
    tabs: {query: async () => [{id: 1}]},
    scripting: {executeScript: async () => [{result: {title: "하루", text: "", source: "bad"}}]},
  };
  for (const [, key] of JSON.stringify(manifest).matchAll(/__MSG_(\w+)__/g)) assert(messages[key]);
  await import(new URL(`clip.js?locale=${locale}`, root));
  assert.equal(document.documentElement.dir, dir);
  assert.equal(document.title, messages.clipName.message);
  assert.equal(fields.title.value, "하루");
  assert.equal(fields.title["aria-label"], messages.title.message);
  assert.equal(fields.message.textContent, messages.selectText.message);
  fields.save.onclick();
  assert.equal(fields.message.textContent, messages.invalidURL.message);
  fields.title.value = "";
  fields.task.onclick();
  assert.equal(fields.message.textContent, messages.missingTitle.message);
}
console.log("PASS clipper locale selection, accessible labels and validation messages");
