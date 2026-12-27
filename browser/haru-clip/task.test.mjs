import {strict as assert} from "node:assert";
import {taskURL} from "./article.mjs";
const input = {title:"Write C++ & 한글", text:"a + b\nline 2", source:"https://example.org/?q=usb+c&x=2"};
const url = new URL(taskURL(input));
assert.equal(url.host,"clip");
assert(!url.search.includes("+"));
assert.deepEqual(Object.fromEntries(url.searchParams),input);
for (const source of ["file:///tmp/a", "https://a:b@example.org", "javascript:void(0)"])
  assert.throws(() => taskURL({...input, source}));
assert.throws(() => taskURL({...input, text:"x".repeat(40000)}));
