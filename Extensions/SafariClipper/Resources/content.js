(() => {
  "use strict";

  const extAPI = typeof browser !== "undefined" ? browser : chrome;

  const IGNORED_TAGS = new Set([
    "SCRIPT",
    "STYLE",
    "NOSCRIPT",
    "TEMPLATE",
    "SVG",
    "CANVAS",
    "IFRAME",
    "NAV",
    "FOOTER",
    "ASIDE",
    "FORM",
    "BUTTON",
    "INPUT",
    "SELECT",
    "TEXTAREA",
    "DIALOG",
  ]);

  function resolveURL(raw) {
    if (!raw) return "";
    try {
      const resolved = new URL(raw, document.baseURI);
      if (resolved.protocol === "http:" || resolved.protocol === "https:") {
        return resolved.href;
      }
      return "";
    } catch {
      return "";
    }
  }

  function cleanInlineWhitespace(text) {
    return text.replace(/[ \t\r\n]+/g, " ");
  }

  function getMetaContent(selectors) {
    for (const sel of selectors) {
      const el = document.querySelector(sel);
      const val = el?.getAttribute("content")?.trim();
      if (val) return val;
    }
    return "";
  }

  function getCanonicalURL() {
    const link = document.querySelector('link[rel="canonical"]');
    const href = link?.getAttribute("href");
    return resolveURL(href) || window.location.href;
  }

  function getPageTitle() {
    const ogTitle = getMetaContent([
      'meta[property="og:title"]',
      'meta[name="twitter:title"]',
    ]);
    if (ogTitle) return ogTitle;

    const h1 = document.querySelector("article h1, main h1, h1");
    const h1Text = h1?.textContent?.trim();
    if (h1Text && h1Text.length <= 180) return h1Text;

    return (document.title || window.location.hostname || "Untitled Page").trim();
  }

  function pickArticleRoot() {
    const explicit =
      document.querySelector("article") ||
      document.querySelector('[role="main"]') ||
      document.querySelector("main");
    if (explicit && (explicit.textContent || "").trim().length >= 200) {
      return explicit;
    }

    let bestNode = document.body;
    let bestScore = 0;
    const candidates = document.querySelectorAll("article, main, section, div");
    for (const el of candidates) {
      if (IGNORED_TAGS.has(el.tagName)) continue;
      const paragraphs = el.querySelectorAll("p");
      if (paragraphs.length < 2) continue;

      let score = 0;
      for (const p of paragraphs) {
        const len = (p.textContent || "").trim().length;
        if (len >= 40) score += len;
      }
      const cls = `${el.className || ""} ${el.id || ""}`.toLowerCase();
      if (/(article|post|content|entry|story|prose|markdown)/.test(cls)) score *= 1.35;
      if (/(sidebar|comment|footer|header|nav|menu|promo|cookie)/.test(cls)) score *= 0.35;

      if (score > bestScore) {
        bestScore = score;
        bestNode = el;
      }
    }
    return bestNode || document.body;
  }

  function nodeToMarkdown(node, listDepth = 0) {
    if (!node) return "";

    if (node.nodeType === Node.TEXT_NODE) {
      return cleanInlineWhitespace(node.nodeValue || "");
    }

    if (node.nodeType !== Node.ELEMENT_NODE) {
      return "";
    }

    const tag = node.tagName;
    if (IGNORED_TAGS.has(tag)) return "";
    if (node.getAttribute("aria-hidden") === "true") return "";

    const childrenMD = (depth = listDepth) => {
      let out = "";
      for (const child of node.childNodes) {
        out += nodeToMarkdown(child, depth);
      }
      return out;
    };

    switch (tag) {
      case "H1":
      case "H2":
      case "H3":
      case "H4":
      case "H5":
      case "H6": {
        const level = Number(tag.slice(1));
        const text = childrenMD().trim();
        return text ? `\n\n${"#".repeat(level)} ${text}\n\n` : "";
      }

      case "P": {
        const text = childrenMD().trim();
        return text ? `\n\n${text}\n\n` : "";
      }

      case "BR":
        return "\n";

      case "HR":
        return "\n\n---\n\n";

      case "STRONG":
      case "B": {
        const text = childrenMD().trim();
        return text ? `**${text}**` : "";
      }

      case "EM":
      case "I": {
        const text = childrenMD().trim();
        return text ? `*${text}*` : "";
      }

      case "DEL":
      case "S": {
        const text = childrenMD().trim();
        return text ? `~~${text}~~` : "";
      }

      case "CODE": {
        if (node.parentElement?.tagName === "PRE") {
          return node.textContent || "";
        }
        const text = (node.textContent || "").trim();
        return text ? `\`${text.replace(/`/g, "\\`")}\`` : "";
      }

      case "PRE": {
        const codeEl = node.querySelector("code");
        const langMatch = (codeEl?.className || node.className || "").match(/language-([a-zA-Z0-9_+-]+)/);
        const lang = langMatch ? langMatch[1] : "";
        const raw = (codeEl ? codeEl.textContent : node.textContent) || "";
        const trimmed = raw.replace(/^\n+|\n+$/g, "");
        return trimmed ? `\n\n\`\`\`${lang}\n${trimmed}\n\`\`\`\n\n` : "";
      }

      case "BLOCKQUOTE": {
        const inner = childrenMD().trim();
        if (!inner) return "";
        const quoted = inner
          .split("\n")
          .map((line) => `> ${line}`)
          .join("\n");
        return `\n\n${quoted}\n\n`;
      }

      case "A": {
        const href = resolveURL(node.getAttribute("href"));
        const label = childrenMD().trim();
        if (!label) return "";
        return href ? `[${label}](${href})` : label;
      }

      case "IMG": {
        const src = resolveURL(node.getAttribute("src") || node.getAttribute("data-src"));
        if (!src) return "";
        const alt = (node.getAttribute("alt") || "").replace(/[\[\]]/g, "").trim();
        return `\n\n![${alt}](${src})\n\n`;
      }

      case "UL":
      case "OL": {
        const isOrdered = tag === "OL";
        const items = [];
        let index = 1;
        for (const child of node.children) {
          if (child.tagName !== "LI") continue;
          const indent = "  ".repeat(listDepth);
          const prefix = isOrdered ? `${index}. ` : "- ";
          const itemBody = nodeToMarkdown(child, listDepth + 1).trim();
          if (itemBody) {
            items.push(`${indent}${prefix}${itemBody.replace(/\n+/g, `\n${indent}  `)}`);
            index += 1;
          }
        }
        return items.length ? `\n\n${items.join("\n")}\n\n` : "";
      }

      case "LI":
        return childrenMD(listDepth);

      case "TABLE": {
        const rows = Array.from(node.querySelectorAll("tr")).map((tr) =>
          Array.from(tr.querySelectorAll("th, td")).map((cell) =>
            cleanInlineWhitespace(cell.textContent || "").trim().replace(/\|/g, "\\|")
          )
        ).filter((cells) => cells.length > 0);
        if (rows.length === 0) return "";
        const colCount = Math.max(...rows.map((r) => r.length));
        const normalized = rows.map((r) => {
          const copy = r.slice();
          while (copy.length < colCount) copy.push("");
          return `| ${copy.join(" | ")} |`;
        });
        const separator = `| ${Array(colCount).fill("---").join(" | ")} |`;
        return `\n\n${normalized[0]}\n${separator}\n${normalized.slice(1).join("\n")}\n\n`;
      }

      default:
        return childrenMD();
    }
  }

  function normalizeMarkdown(md) {
    return md
      .replace(/[ \t]+\n/g, "\n")
      .replace(/\n{3,}/g, "\n\n")
      .trim();
  }

  function extractSelectionMarkdown() {
    const sel = window.getSelection();
    if (!sel || sel.isCollapsed || sel.rangeCount === 0) return "";
    const container = document.createElement("div");
    for (let i = 0; i < sel.rangeCount; i += 1) {
      container.appendChild(sel.getRangeAt(i).cloneContents());
    }
    const md = normalizeMarkdown(nodeToMarkdown(container));
    return md || (sel.toString() || "").trim();
  }

  function extractArticleMarkdown(title) {
    const root = pickArticleRoot();
    let md = normalizeMarkdown(nodeToMarkdown(root));
    // Avoid duplicating the H1 if it matches the extracted title
    if (md.startsWith("# ")) {
      const firstBreak = md.indexOf("\n");
      const firstHeading = (firstBreak >= 0 ? md.slice(2, firstBreak) : md.slice(2)).trim();
      if (firstHeading.toLowerCase() === title.toLowerCase()) {
        md = (firstBreak >= 0 ? md.slice(firstBreak + 1) : "").trim();
      }
    }
    return md;
  }

  function extractPageClip() {
    const title = getPageTitle();
    const url = getCanonicalURL();
    const description = getMetaContent([
      'meta[name="description"]',
      'meta[property="og:description"]',
    ]);
    const selectionMarkdown = extractSelectionMarkdown();
    const articleMarkdown = extractArticleMarkdown(title);

    const host = (() => {
      try {
        return new URL(url).hostname.replace(/^www\./, "");
      } catch {
        return url;
      }
    })();

    const sourceLine = `Source: [${host}](${url})`;
    const bookmarkMarkdown = description
      ? `${sourceLine}\n\n> ${description}`
      : sourceLine;

    return {
      title,
      url,
      hasSelection: selectionMarkdown.length > 0,
      articleMarkdown: articleMarkdown ? `${sourceLine}\n\n${articleMarkdown}` : bookmarkMarkdown,
      selectionMarkdown: selectionMarkdown ? `${sourceLine}\n\n${selectionMarkdown}` : "",
      bookmarkMarkdown,
    };
  }

  // Expose helper for programmatic executeScript fallback as well as message listener
  window.__engramExtractPageClip = extractPageClip;

  if (extAPI?.runtime?.onMessage) {
    extAPI.runtime.onMessage.addListener((message, _sender, sendResponse) => {
      if (message?.type === "engram:extract") {
        sendResponse(extractPageClip());
        return true;
      }
      return false;
    });
  }
})();
