// The page loads one local library. Input is always a WebKit argument, never HTML.
window.MathJax = {
  startup: {typeset: false},
  tex: {packages: {'[-]': ['autoload', 'require', 'html', 'configmacros']}, maxBuffer: 32768, maxMacros: 1000},
  svg: {fontCache: 'local'},
  options: {enableMenu: false}
};

// Mermaid 13 removed themeCSS. Read only bounded scalar values and apply
// validated declarations to the detached SVG. Never insert a supplied stylesheet.
function themeRules(source) {
  const header = source.slice(0, 65536).replace(/\r\n?/g, "\n");
  const styles = [];
  const yaml = header.match(/^\s*---[ \t]*\n([\s\S]*?)\n[ \t]*---[ \t]*(?:\n|$)/);
  if (yaml) {
    const lines = yaml[1].split("\n");
    const i = lines.findIndex(s => /^[ \t]*themeCSS\s*:/.test(s));
    if (i >= 0) {
      const value = lines[i].slice(lines[i].indexOf(":") + 1).trim();
      if (/^[|>]/.test(value)) {
        const indent = lines[i].search(/\S/);
        for (const line of lines.slice(i + 1)) {
          if (line.trim() && line.search(/\S/) <= indent) break;
          styles.push(line);
        }
      } else styles.push(value.replace(/^['"]|['"]$/g, ""));
    }
  }
  for (const match of header.matchAll(/%%\{\s*(?:init|initialize)\s*:([\s\S]*?)\}%%/g)) {
    const key = match[1].match(/["']?themeCSS["']?\s*:\s*(["'])/);
    if (key) styles.push(match[1].slice(key.index + key[0].length).split(key[1])[0].replace(/\\n/g, " "));
  }
  return styles.join("\n").slice(0, 8192).replace(/\/\*[\s\S]*?\*\//g, "");
}

function applyTheme(svg, css) {
  const color = /^(?:#[a-f\d]{3,8}|[a-z]{1,24}|(?:rgb|hsl)a?\([\d,.% /]+\))$/i;
  const specs = {
    fill:color, stroke:color, color, opacity:/^(?:0?(?:\.\d+)?|1(?:\.0+)?)$/,
    "font-family":/^(?:Arial|Helvetica|Georgia|Verdana|Times New Roman|Courier New|Menlo|monospace|serif|sans-serif|system-ui)$/i,
    "font-weight":/^(?:normal|bold|[1-9]00)$/, "font-size":/^(?:[6-9]|[1-5]\d|6[0-4])px$/,
    "stroke-width":/^(?:\d|1[0-6])(?:\.\d+)?(?:px)?$/,
    "stroke-dasharray":/^(?:\d{1,2}[ ,]{1,2}){0,7}\d{1,2}$/,
    rx:/^\d{1,2}(?:px)?$/, ry:/^\d{1,2}(?:px)?$/
  };
  let remaining = 40000, count = 0;
  for (const rule of css.split("}")) {
    const [selectors, body] = rule.split("{");
    if (!body) continue;
    const props = [];
    for (const decl of body.split(";")) {
      const [name, value] = decl.trim().replace(/\s*!important\s*$/, "").split(/\s*:\s*/, 2);
      if (Object.hasOwn(specs,name) && value && value.length <= 64 && specs[name].test(value))
        props.push([name,value]);
      if (props.length === 12) break;
    }
    if (!props.length) continue;
    for (let selector of selectors.split(",")) {
      if (++count > 32) return;
      selector = selector.trim();
      if (!/^(?:[.#][\w-]{1,64}|rect|text|path|circle|ellipse|polygon|line|g)(?:\s+(?:[.][\w-]{1,64}|rect|text|path|circle|ellipse|polygon|line|g))?$/.test(selector)) continue;
      selector = selector.replace(/^#([\w-]+)/, '[data-id="$1"]');
      for (const el of svg.querySelectorAll(selector)) {
        if ((remaining -= props.length) < 0) return;
        for (const [name,value] of props) {
          const target = el.localName === "g" && el.classList.contains("node")
            ? el.querySelector(name === "color" || name.startsWith("font-") ? "text" : "rect,ellipse,circle,polygon,path") || el : el;
          target.style.setProperty(name === "color" && target.localName === "text" ? "fill" : name, value);
        }
      }
    }
  }
}

async function paint(source, diagram, display, size, dark) {
  let svg, width, height, descent = 0;
  if (diagram) {
    // Mermaid parses both YAML and legacy directives. Keep host policy outside
    // document control, including HTML labels that cannot rasterize in an SVG image.
    mermaid.initialize({
      startOnLoad: false, securityLevel: "strict", theme: dark ? "dark" : "default",
      secure: ["limits", "secure", "securityLevel", "startOnLoad", "maxEdges", "maxTextSize",
        "suppressErrorRendering", "htmlLabels", "themeCSS", "dompurifyConfig"],
      limits: {maxSourceLength: 1000000, maxEdges: 5000, maxNodes: 5000,
        maxDepth: 100, maxOutputLength: 12000000, maxLayoutWork: 3000000},
      maxEdges: 5000, maxTextSize: 1000000, htmlLabels: false,
      flowchart: {htmlLabels: false, useMaxWidth: false}
    });
    const result = await mermaid.render("haruDiagram", source);
    svg = new DOMParser().parseFromString(result.svg, "image/svg+xml").documentElement;
    if (svg.localName !== "svg") throw Error("Invalid diagram");
    const box = svg.viewBox.baseVal;
    width = box.width;
    height = box.height;
    if (source.includes("themeCSS")) applyTheme(svg, themeRules(source));
    svg.style.maxWidth = "none";
  } else {
    await MathJax.startup.promise;
    const container = await MathJax.tex2svgPromise(source, {display, em:size, ex:size * 0.5});
    if (container.querySelector("[data-mml-node=merror]")) throw Error("Invalid formula");
    svg = container.querySelector("svg");
    svg.style.color = dark ? "#ededed" : "#191919";
    const box = svg.viewBox.baseVal;
    width = box.width * size / 1000;
    height = box.height * size / 1000;
    descent = Math.max(0, (box.height + box.y) * size / 1000);
  }
  if (!(width > 0 && height > 0 && width <= 2000000 && height <= 2000000)) throw Error("Invalid bounds");
  // Scale the SVG viewport before decode, including very wide or tall graphs.
  const serializer = new XMLSerializer();
  let vector = "";
  if (diagram) {
    // Keep the full vector for zoom. For panorama-shaped graphs show a
    // central detail inline instead of shrinking every label into a hairline.
    const box = svg.viewBox.baseVal;
    svg.setAttribute("width",width);
    svg.setAttribute("height",height);
    vector = serializer.serializeToString(svg);
    if (vector.length > 12000000) throw Error("Oversized vector");
    const cropWidth = width > height*18 ? height*5 : width;
    const cropHeight = height > width*18 ? width*4 : height;
    if (cropWidth < width || cropHeight < height) {
      const x = box.x + (width-cropWidth)/2, y = box.y + (height-cropHeight)/2;
      svg.setAttribute("viewBox", [x,y,cropWidth,cropHeight].join(" "));
      width = cropWidth;
      height = cropHeight;
    }
  }
  const scale = Math.min(2, 2048/width, 2048/height, Math.sqrt(3000000/(width*height)));
  const w = Math.ceil(width*scale), h = Math.ceil(height*scale);
  svg.setAttribute("width",w);
  svg.setAttribute("height",h);
  const preview = serializer.serializeToString(svg);
  const image = new Image();
  image.src = "data:image/svg+xml;charset=utf-8," + encodeURIComponent(preview);
  await image.decode();
  const canvas = document.createElement("canvas");
  canvas.width = w+4;
  canvas.height = h+4;
  const ctx = canvas.getContext("2d");
  ctx.drawImage(image,2,2,w,h);
  return {png:canvas.toDataURL().split(",")[1],width:canvas.width/scale,height:canvas.height/scale,
    descent:descent+2/scale, vector};
}
