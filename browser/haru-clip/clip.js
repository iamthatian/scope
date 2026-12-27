import {article, markdown} from "./article.mjs";
const field = id => document.getElementById(id);
const api = globalThis.browser ?? globalThis.chrome;
try {
  const [tab] = await api.tabs.query({active:true,currentWindow:true});
  const [data] = await api.scripting.executeScript({target:{tabId:tab.id},func:article});
  for (const key of ["title","text","source"]) field(key).value = data.result[key];
  if (!data.result.text) field("message").textContent = "Select text on the page, then reopen the clipper.";
  field("save").disabled = false;
  field("task").disabled = false;
} catch {
  field("message").textContent = "This page cannot be clipped. Try an ordinary web article.";
}
field("save").onclick = () => {
  try {
    const {file,body} = markdown({title:field("title").value,text:field("text").value,source:field("source").value});
    const link = document.createElement("a");
    link.download = file;
    link.href = URL.createObjectURL(new Blob([body],{type:"text/markdown;charset=UTF-8"}));
    link.click();
    setTimeout(() => URL.revokeObjectURL(link.href), 1000);
    field("message").textContent = "In Haru, use Capture and export → Choose files to import the clip.";
  } catch (error) {field("message").textContent = error.message;}
};
field("task").onclick = () => {
  const params = new URLSearchParams({
    title: field("title").value.trim(),
    source: field("source").value.trim(),
    text: field("text").value.trim()
  });
  const url = "haru-tasks://clip?" + params;
  if (!params.get("title") || !/^https?:\/\//i.test(params.get("source")) || url.length > 32768) {
    field("message").textContent = "Use a title, a web link and a short selection. Save longer articles as Markdown.";
    return;
  }
  location.href = url;
};
