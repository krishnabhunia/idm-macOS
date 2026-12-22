// Pieces shared by the panel inside pages and the toolbar popup. A plain script: page scripts cannot be modules.

globalThis.downloadUI = (() => {
  const SVG = "http://www.w3.org/2000/svg";
  const PATHS = {
    tray: ["M4 13.5v4.5a1.5 1.5 0 0 0 1.5 1.5h13A1.5 1.5 0 0 0 20 18v-4.5M12 4v10.5M7.8 10.6L12 14.8l4.2-4.2"],
    media: ["M5.5 5.5h13a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2h-13a2 2 0 0 1-2-2v-9a2 2 0 0 1 2-2z", "M10.3 9.2v5.6l4.6-2.8z"],
    down: ["M7 10l5 5 5-5"],
    close: ["M6 6l12 12M18 6L6 18"],
    warning: ["M12 4.5l8.5 15h-17zM12 10v4.5M12 16.8v.4"],
    key: ["M4.3 15.5a3.7 3.7 0 1 0 7.4 0a3.7 3.7 0 1 0-7.4 0", "M10.7 12.8L19 4.5M15.6 8l2.8 2.8"],
  };

  function element(tag, properties = {}, ...children) {
    const node = document.createElement(tag);
    for (const [name, value] of Object.entries(properties)) {
      if (name in node) node[name] = value;
      else node.setAttribute(name, value);
    }
    node.append(...children);
    return node;
  }

  function icon(name, size) {
    const svg = document.createElementNS(SVG, "svg");
    const attributes = {
      width: size, height: size, viewBox: "0 0 24 24", fill: "none", stroke: "currentColor", "stroke-width": 1.7,
      "stroke-linecap": "round", "stroke-linejoin": "round", "aria-hidden": "true",
    };
    for (const [key, value] of Object.entries(attributes)) svg.setAttribute(key, value);
    for (const d of PATHS[name]) {
      const path = document.createElementNS(SVG, "path");
      path.setAttribute("d", d);
      svg.append(path);
    }
    return svg;
  }

  /** "about 1.9 GB", "910 MB", or "" when nobody knows. */
  function sizeText(variant) {
    if (!variant.size) return "";
    const [unit, bytes] = [["GB", 1e9], ["MB", 1e6], ["KB", 1e3]].find(([, bytes]) => variant.size >= bytes) ?? ["bytes", 1];
    const number = variant.size / bytes;
    const text = unit === "GB" ? number.toFixed(number < 10 ? 2 : 1).replace(/\.?0+$/, "") : String(Math.round(number));
    return `${variant.sizeIsEstimate ? "about " : ""}${text} ${unit}`;
  }

  /** The app says "Audio M4A"; next to a video's qualities that reads "Audio only, M4A". */
  const label = (media, variant) => (media.isAudio ? variant.label : variant.label.replace(/^Audio /, "Audio only, "));

  /** One line for each quality, with its own button. */
  function qualities(media, choose) {
    return element("ul", { className: "qualities" }, ...media.variants.map((variant) => {
      const name = label(media, variant);
      const button = element("button", { className: "get", type: "button", ariaLabel: `Download ${name}` }, icon("tray", 16));
      button.addEventListener("click", () => choose(variant));
      return element("li", {}, element("span", { className: "name" }, name), element("span", { className: "size" }, sizeText(variant)), button);
    }));
  }

  const css = `
    .qualities { margin: 0; padding: 0; list-style: none; }
    .qualities li { display: flex; align-items: center; gap: 10px; padding: 7px 8px 7px 12px; }
    .qualities li + li { border-top: 1px solid var(--line); }
    .name { flex: 1; }
    .size { color: var(--muted); }
    button { font: inherit; color: inherit; cursor: pointer; }
    button:focus-visible { outline: 2px solid var(--focus); outline-offset: 2px; }
    .get { width: 32px; height: 28px; border: 0; border-radius: 7px; background: var(--accent); color: #fff; display: flex; align-items: center; justify-content: center; }
    svg { flex: none; display: block; }
  `;

  return { element, icon, qualities, css };
})();
