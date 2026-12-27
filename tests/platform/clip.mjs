import assert from "node:assert/strict";
import {article,markdown} from "../../browser/haru-clip/article.mjs";
globalThis.window = {getSelection:()=>"선택"};
globalThis.location = {href:"https://example.org/a(b)"};
globalThis.document = {title:"../하루",querySelector:()=>({innerText:"article"})};
assert.equal(article().text,"선택");
window.getSelection=()=>null;
const clip=markdown(article());
assert.equal(clip.file,"___하루.md");
assert.ok(clip.body.includes("article\n\n[Source](https://example.org/a%28b%29)"));
for(const source of ["javascript:alert(1)","file:///a","https://user:pwd@example.com/"])
  assert.throws(()=>markdown({...article(),source}));
console.log("PASS clipper selection, article, source, filename and protocol checks");
