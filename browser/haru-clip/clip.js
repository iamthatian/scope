import {article, markdown, taskURL} from "./article.mjs";
const field = id => document.getElementById(id);
const api = globalThis.browser ?? globalThis.chrome;
const message = key => api.i18n.getMessage(key);
document.documentElement.lang = api.i18n.getUILanguage();
document.documentElement.dir = message("@@bidi_dir") || "ltr";
document.title = field("name").textContent = message("clipName");
for (const key of ["title", "text", "source"]) field(key).setAttribute("aria-label", message(key));
for (const key of ["task", "save"]) field(key).textContent = message(key);
field("message").textContent = message("instructions");

function showError(error) {
  const known = ["invalidURL", "selectText", "tooLarge", "missingTitle", "tooLong"];
  field("message").textContent = message(known.includes(error.message) ? error.message : "unavailable");
}

try {
  const [tab] = await api.tabs.query({active:true,currentWindow:true});
  const [data] = await api.scripting.executeScript({target:{tabId:tab.id},func:article});
  for (const key of ["title","text","source"]) field(key).value = data.result[key];
  if (!data.result.text) field("message").textContent = message("selectText");
  field("save").disabled = false;
  field("task").disabled = false;
} catch {
  field("message").textContent = message("unavailable");
}
field("save").onclick = () => {
  try {
    const {file,body} = markdown({title:field("title").value,text:field("text").value,source:field("source").value});
    const link = document.createElement("a");
    link.download = file;
    link.href = URL.createObjectURL(new Blob([body],{type:"text/markdown;charset=UTF-8"}));
    link.click();
    setTimeout(() => URL.revokeObjectURL(link.href), 1000);
    field("message").textContent = message("instructions");
  } catch (error) {showError(error);}
};
field("task").onclick = () => {
  try {
    location.href = taskURL({title:field("title").value, text:field("text").value, source:field("source").value});
  } catch (error) { showError(error); }
};
