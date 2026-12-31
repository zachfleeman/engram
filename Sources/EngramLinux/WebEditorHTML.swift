import Foundation

/// Self-contained, zero-dependency, offline interactive live-Markdown editor rendered inside WebKitGTK 6.0.
/// Bridges bidirectionally in-process with Swift `EngramCore` via `window.webkit.messageHandlers.engram`.
enum WebEditorHTML {
    static let document: String = #"""
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:;" />
<style>
:root {
  --bg: #252422;
  --list-bg: #22211F;
  --text: #E6E2DC;
  --dim: #9B958D;
  --syn: #635E58;
  --heading: #F7F4F0;
  --accent: #EB5E5E;
  --link: #F07070;
  --code-bg: #1C1B19;
  --code-fg: #DDD8D0;
  --tag-bg: #312F2C;
  --tag-fg: #C0B9B0;
  --quote-bar: #EB5E5E;
  --quote-text: #ADA79E;
  --selection: rgba(235, 94, 94, 0.26);
  --hairline: #33312E;
  --syn-kw: #F27983;
  --syn-str: #87D37C;
  --syn-num: #F0A45D;
  --syn-cmt: #736E68;
  --syn-type: #73B8F8;
  --syn-fn: #C49BFF;
  --hl-yellow: rgba(133, 110, 24, 0.47);
  --hl-green: rgba(31, 111, 61, 0.47);
  --hl-blue: rgba(30, 91, 154, 0.47);
  --hl-pink: rgba(142, 40, 84, 0.47);
  --hl-violet: rgba(90, 50, 146, 0.47);
  --danger: #F26363;
  --warning: #F0A45D;
  --success: #62C987;
  --font-body: "Adwaita Sans", "Inter", "Noto Sans", system-ui, sans-serif;
  --font-heading: "Adwaita Sans", "Inter", "Noto Sans", system-ui, sans-serif;
  --font-mono: "JetBrainsMono Nerd Font", "Adwaita Mono", ui-monospace, monospace;
  --font-size: 15.5px;
  --line-height: 1.62;
  --max-width: 740px;
}

* { box-sizing: border-box; }

html, body {
  margin: 0;
  padding: 0;
  width: 100%;
  min-height: 100%;
  background: var(--bg);
  color: var(--text);
  font-family: var(--font-body);
  font-size: var(--font-size);
  line-height: var(--line-height);
  -webkit-font-smoothing: antialiased;
  text-rendering: optimizeLegibility;
  overflow-x: hidden;
  user-select: text;
}

::selection { background: var(--selection); }

/* Thin quiet scrollbar */
::-webkit-scrollbar { width: 8px; height: 8px; }
::-webkit-scrollbar-track { background: transparent; }
::-webkit-scrollbar-thumb {
  background: color-mix(in srgb, var(--dim) 28%, transparent);
  border-radius: 999px;
}
::-webkit-scrollbar-thumb:hover {
  background: color-mix(in srgb, var(--dim) 48%, transparent);
}

#canvas {
  max-width: var(--max-width);
  margin: 0 auto;
  padding: 20px 44px 240px 44px;
  min-height: 100vh;
}

/* ===== YAML PROPERTIES BAR ===== */
#props-bar {
  display: none;
  flex-wrap: wrap;
  align-items: center;
  gap: 6px;
  margin-bottom: 16px;
  padding-bottom: 12px;
  border-bottom: 1px solid color-mix(in srgb, var(--hairline) 75%, transparent);
}
#props-bar.visible { display: flex; }

.prop-chip {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  padding: 3px 9px;
  border-radius: 6px;
  background: color-mix(in srgb, var(--tag-bg) 75%, transparent);
  border: 1px solid color-mix(in srgb, var(--hairline) 85%, transparent);
  font-size: 12px;
  line-height: 1.3;
  cursor: pointer;
  transition: border-color 120ms ease, background-color 120ms ease;
}
.prop-chip:hover {
  border-color: color-mix(in srgb, var(--accent) 45%, transparent);
}
.prop-key {
  color: var(--dim);
  font-weight: 500;
}
.prop-val {
  color: var(--text);
  font-weight: 500;
}
.prop-del {
  margin-left: 2px;
  color: var(--dim);
  opacity: 0;
  font-size: 13px;
  line-height: 1;
  transition: opacity 100ms ease, color 100ms ease;
}
.prop-chip:hover .prop-del { opacity: 0.8; }
.prop-del:hover { color: var(--danger); opacity: 1; }

.prop-add-btn {
  border: none;
  background: transparent;
  color: var(--dim);
  font-size: 12px;
  font-family: inherit;
  padding: 3px 7px;
  border-radius: 6px;
  cursor: pointer;
  transition: background-color 110ms ease, color 110ms ease;
}
.prop-add-btn:hover {
  background: color-mix(in srgb, var(--tag-bg) 80%, transparent);
  color: var(--heading);
}

/* ===== DOCUMENT BLOCKS & LINES ===== */
#doc {
  outline: none;
  min-height: 60vh;
}

.md-line {
  position: relative;
  min-height: 1.62em;
  padding: 1.5px 0;
  white-space: pre-wrap;
  word-break: break-word;
  outline: none;
  border-radius: 4px;
}

.md-line.editing {
  caret-color: var(--accent);
}

.md-line.empty-line {
  min-height: 1.35em;
}

/* Headings */
.md-line.h1 {
  font-family: var(--font-heading);
  font-size: 1.85em;
  font-weight: 750;
  line-height: 1.24;
  letter-spacing: -0.025em;
  color: var(--heading);
  margin-top: 4px;
  margin-bottom: 10px;
}
.md-line.h2 {
  font-family: var(--font-heading);
  font-size: 1.38em;
  font-weight: 700;
  line-height: 1.3;
  letter-spacing: -0.018em;
  color: var(--heading);
  margin-top: 22px;
  margin-bottom: 6px;
}
.md-line.h3 {
  font-family: var(--font-heading);
  font-size: 1.16em;
  font-weight: 660;
  line-height: 1.35;
  letter-spacing: -0.01em;
  color: var(--heading);
  margin-top: 16px;
  margin-bottom: 4px;
}
.md-line.h4, .md-line.h5, .md-line.h6 {
  font-family: var(--font-heading);
  font-size: 1.02em;
  font-weight: 650;
  color: var(--heading);
  margin-top: 12px;
  margin-bottom: 3px;
}

/* Heading Fold Chevron in left gutter */
.fold-btn {
  position: absolute;
  left: -26px;
  top: 50%;
  transform: translateY(-50%);
  width: 20px;
  height: 20px;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  border: none;
  background: transparent;
  color: var(--dim);
  opacity: 0;
  cursor: pointer;
  border-radius: 5px;
  padding: 0;
  transition: opacity 120ms ease, transform 140ms ease, background-color 110ms ease, color 110ms ease;
}
.md-line:hover .fold-btn,
.fold-btn.folded {
  opacity: 0.72;
}
.fold-btn:hover {
  opacity: 1 !important;
  color: var(--heading);
  background: color-mix(in srgb, var(--dim) 14%, transparent);
}
.fold-btn svg {
  width: 12px;
  height: 12px;
  transition: transform 140ms ease;
}
.fold-btn.folded svg {
  transform: rotate(-90deg);
}

.folded-pill {
  display: inline-flex;
  align-items: center;
  margin-left: 8px;
  padding: 1px 8px;
  border-radius: 999px;
  background: var(--tag-bg);
  color: var(--dim);
  font-size: 11px;
  font-weight: 500;
  vertical-align: middle;
  cursor: pointer;
  letter-spacing: 0;
}
.folded-pill:hover {
  color: var(--heading);
}

/* Interactive Circular Checkbox Task Items */
.md-line.task-line {
  display: flex;
  align-items: flex-start;
  gap: 10px;
  padding: 3px 0;
}
.task-check-btn {
  flex: 0 0 auto;
  width: 19px;
  height: 19px;
  margin-top: 3px;
  padding: 0;
  border: none;
  background: transparent;
  cursor: pointer;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  transition: transform 120ms cubic-bezier(0.2, 0.9, 0.3, 1.3);
}
.task-check-btn:hover {
  transform: scale(1.08);
}
.task-check-btn:active {
  transform: scale(0.92);
}
.task-check-btn svg {
  width: 18px;
  height: 18px;
  display: block;
}
.task-circle {
  fill: transparent;
  stroke: color-mix(in srgb, var(--dim) 68%, transparent);
  stroke-width: 1.75;
  transition: fill 140ms ease, stroke 140ms ease;
}
.task-check-btn:hover .task-circle {
  stroke: var(--accent);
  fill: color-mix(in srgb, var(--accent) 12%, transparent);
}
.task-check-btn.checked .task-circle {
  fill: var(--accent);
  stroke: var(--accent);
}
.task-tick {
  fill: none;
  stroke: #ffffff;
  stroke-width: 2.1;
  stroke-linecap: round;
  stroke-linejoin: round;
  opacity: 0;
  transform-origin: center;
  transition: opacity 120ms ease;
}
.task-check-btn.checked .task-tick {
  opacity: 1;
}
.task-content {
  flex: 1 1 auto;
  min-width: 0;
  outline: none;
}
.task-line.checked .task-content {
  color: var(--dim);
  text-decoration: line-through;
  text-decoration-color: color-mix(in srgb, var(--dim) 65%, transparent);
  opacity: 0.72;
}

/* Bullet & Ordered Lists */
.md-line.bullet-line,
.md-line.ordered-line {
  display: flex;
  align-items: flex-start;
  gap: 9px;
  padding: 2px 0;
}
.bullet-dot {
  flex: 0 0 auto;
  width: 16px;
  text-align: center;
  color: var(--accent);
  font-weight: 700;
  font-size: 1.05em;
  line-height: var(--line-height);
  user-select: none;
}
.ordered-num {
  flex: 0 0 auto;
  min-width: 20px;
  color: var(--accent);
  font-weight: 600;
  font-size: 0.93em;
  font-variant-numeric: tabular-nums;
  line-height: var(--line-height);
  user-select: none;
}
.list-content {
  flex: 1 1 auto;
  min-width: 0;
  outline: none;
}

/* Blockquote */
.md-line.quote-line {
  border-left: 3px solid var(--quote-bar);
  padding: 3px 0 3px 16px;
  margin: 4px 0;
  color: var(--quote-text);
  font-style: italic;
  border-radius: 0 4px 4px 0;
}

/* Horizontal Rule */
.md-hr {
  position: relative;
  height: 22px;
  display: flex;
  align-items: center;
  cursor: text;
  margin: 8px 0;
}
.md-hr::after {
  content: "";
  width: 100%;
  height: 1px;
  background: var(--hairline);
}

/* ===== STYLED CALLOUT CARDS ===== */
.md-callout {
  margin: 12px 0;
  padding: 12px 15px;
  border-radius: 10px;
  border-left: 3.5px solid var(--callout-color, var(--accent));
  background: color-mix(in srgb, var(--callout-color, var(--accent)) 10%, var(--bg));
  border-top: 1px solid color-mix(in srgb, var(--callout-color, var(--accent)) 18%, transparent);
  border-right: 1px solid color-mix(in srgb, var(--callout-color, var(--accent)) 18%, transparent);
  border-bottom: 1px solid color-mix(in srgb, var(--callout-color, var(--accent)) 18%, transparent);
  cursor: text;
}
.callout-header {
  display: flex;
  align-items: center;
  gap: 7px;
  font-weight: 680;
  font-size: 0.92em;
  color: var(--callout-color, var(--accent));
  margin-bottom: 5px;
}
.callout-header svg {
  width: 15px;
  height: 15px;
  flex-shrink: 0;
}
.callout-body {
  color: var(--text);
  font-size: 0.96em;
  line-height: 1.55;
}
.callout-body p {
  margin: 2px 0;
}

/* ===== SYNTAX-HIGHLIGHTED FENCED CODE BLOCKS ===== */
.md-codeblock {
  margin: 14px 0;
  border-radius: 10px;
  background: var(--code-bg);
  border: 1px solid color-mix(in srgb, var(--hairline) 85%, transparent);
  overflow: hidden;
}
.codeblock-header {
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 6px 12px;
  border-bottom: 1px solid color-mix(in srgb, var(--hairline) 60%, transparent);
  background: color-mix(in srgb, var(--text) 2.5%, var(--code-bg));
  user-select: none;
}
.codeblock-lang {
  font-family: var(--font-mono);
  font-size: 11px;
  font-weight: 600;
  letter-spacing: 0.05em;
  text-transform: uppercase;
  color: var(--dim);
}
.codeblock-copy {
  border: none;
  background: transparent;
  color: var(--dim);
  font-family: var(--font-body);
  font-size: 11.5px;
  font-weight: 500;
  padding: 2px 8px;
  border-radius: 5px;
  cursor: pointer;
  transition: background-color 110ms ease, color 110ms ease;
}
.codeblock-copy:hover {
  background: color-mix(in srgb, var(--text) 8%, transparent);
  color: var(--heading);
}
.codeblock-copy.copied {
  color: var(--success);
}
.codeblock-pre {
  margin: 0;
  padding: 13px 15px;
  font-family: var(--font-mono);
  font-size: 0.87em;
  line-height: 1.55;
  color: var(--code-fg);
  overflow-x: auto;
  white-space: pre;
  cursor: text;
}
.codeblock-edit {
  width: 100%;
  display: block;
  margin: 0;
  padding: 13px 15px;
  border: none;
  outline: none;
  resize: none;
  background: transparent;
  color: var(--code-fg);
  font-family: var(--font-mono);
  font-size: 0.87em;
  line-height: 1.55;
  caret-color: var(--accent);
  tab-size: 2;
}
.tok-kw { color: var(--syn-kw); font-weight: 550; }
.tok-str { color: var(--syn-str); }
.tok-num { color: var(--syn-num); }
.tok-cmt { color: var(--syn-cmt); font-style: italic; }
.tok-type { color: var(--syn-type); }
.tok-fn { color: var(--syn-fn); }

/* ===== INTERACTIVE GFM TABLES ===== */
.md-table-wrap {
  margin: 14px 0;
  border-radius: 9px;
  border: 1px solid var(--hairline);
  overflow-x: auto;
  background: color-mix(in srgb, var(--list-bg) 45%, var(--bg));
}
.md-table {
  width: 100%;
  border-collapse: collapse;
  font-size: 0.93em;
}
.md-table th,
.md-table td {
  padding: 8px 12px;
  border-bottom: 1px solid color-mix(in srgb, var(--hairline) 75%, transparent);
  border-right: 1px solid color-mix(in srgb, var(--hairline) 55%, transparent);
  outline: none;
  min-width: 72px;
  vertical-align: top;
}
.md-table th:last-child,
.md-table td:last-child { border-right: none; }
.md-table tr:last-child td { border-bottom: none; }
.md-table th {
  background: color-mix(in srgb, var(--text) 4.5%, var(--bg));
  color: var(--heading);
  font-weight: 650;
}
.md-table th:focus,
.md-table td:focus {
  box-shadow: inset 0 0 0 1.5px color-mix(in srgb, var(--accent) 70%, transparent);
  background: color-mix(in srgb, var(--accent) 6%, var(--bg));
}
.table-actions {
  display: none;
  justify-content: flex-end;
  gap: 6px;
  padding: 4px 8px;
  border-top: 1px solid color-mix(in srgb, var(--hairline) 60%, transparent);
}
.md-table-wrap:hover .table-actions,
.md-table-wrap:focus-within .table-actions {
  display: flex;
}
.table-action-btn {
  border: none;
  background: transparent;
  color: var(--dim);
  font-size: 11px;
  font-family: inherit;
  padding: 2px 7px;
  border-radius: 5px;
  cursor: pointer;
}
.table-action-btn:hover {
  background: color-mix(in srgb, var(--text) 8%, transparent);
  color: var(--heading);
}

/* ===== INLINE RICH ELEMENTS ===== */
.md-bold { font-weight: 700; color: var(--heading); }
.md-italic { font-style: italic; }
.md-underline { text-decoration: underline; text-underline-offset: 2.5px; }
.md-strike { text-decoration: line-through; color: var(--dim); }
.md-syn { color: var(--syn); font-weight: 400; font-style: normal; }

.md-code {
  font-family: var(--font-mono);
  font-size: 0.86em;
  background: var(--code-bg);
  color: var(--code-fg);
  padding: 1px 5px;
  border-radius: 5px;
  border: 1px solid color-mix(in srgb, var(--hairline) 75%, transparent);
}

.md-hl {
  padding: 0.5px 4px;
  border-radius: 4px;
  color: var(--heading);
}
.md-hl-yellow { background: var(--hl-yellow); }
.md-hl-green { background: var(--hl-green); }
.md-hl-blue { background: var(--hl-blue); }
.md-hl-pink { background: var(--hl-pink); }
.md-hl-violet { background: var(--hl-violet); }

.md-tag {
  display: inline-block;
  padding: 0.5px 8px;
  border-radius: 999px;
  background: var(--tag-bg);
  color: var(--tag-fg);
  font-size: 0.87em;
  font-weight: 550;
  line-height: 1.45;
  cursor: pointer;
  transition: background-color 110ms ease, color 110ms ease;
}
.md-tag:hover {
  background: color-mix(in srgb, var(--accent) 22%, var(--tag-bg));
  color: var(--heading);
}

.md-wiki {
  display: inline-flex;
  align-items: center;
  gap: 3px;
  padding: 0.5px 7px;
  border-radius: 6px;
  background: color-mix(in srgb, var(--accent) 13%, transparent);
  color: var(--accent);
  font-weight: 580;
  cursor: pointer;
  transition: background-color 110ms ease;
}
.md-wiki:hover {
  background: color-mix(in srgb, var(--accent) 24%, transparent);
}

.md-link {
  color: var(--link);
  text-decoration: underline;
  text-decoration-color: color-mix(in srgb, var(--link) 45%, transparent);
  text-underline-offset: 2.5px;
  cursor: pointer;
}
.md-link:hover {
  text-decoration-color: var(--link);
}

/* Inline Images */
.md-img-wrap {
  margin: 12px 0;
}
.md-img-wrap img {
  max-width: 100%;
  border-radius: 9px;
  border: 1px solid color-mix(in srgb, var(--hairline) 75%, transparent);
  display: block;
}
.md-img-caption {
  font-size: 12px;
  color: var(--dim);
  margin-top: 4px;
}

/* ===== FLOATING AUTOCOMPLETE POPOVER ===== */
#autocomplete {
  position: fixed;
  z-index: 999;
  display: none;
  min-width: 220px;
  max-width: 340px;
  max-height: 240px;
  overflow-y: auto;
  padding: 5px;
  border-radius: 10px;
  background: var(--list-bg);
  border: 1px solid var(--hairline);
  box-shadow: 0 10px 28px rgba(0, 0, 0, 0.32);
}
#autocomplete.visible { display: block; }
.ac-item {
  display: flex;
  align-items: center;
  gap: 8px;
  padding: 6px 10px;
  border-radius: 7px;
  font-size: 13px;
  color: var(--text);
  cursor: pointer;
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}
.ac-item.active, .ac-item:hover {
  background: color-mix(in srgb, var(--accent) 18%, transparent);
  color: var(--heading);
}
.ac-badge {
  font-size: 11px;
  color: var(--accent);
  font-weight: 700;
}
</style>
</head>
<body>
<div id="canvas">
  <div id="props-bar"></div>
  <div id="doc"></div>
</div>
<div id="autocomplete"></div>

<script>
(() => {
  'use strict';

  const docEl = document.getElementById('doc');
  const propsBarEl = document.getElementById('props-bar');
  const acEl = document.getElementById('autocomplete');

  let state = {
    noteId: null,
    lines: [''],
    readOnly: false,
    isDirty: false,
    markupMode: 'hide', // 'hide' | 'dim' | 'show'
    autoSortTodos: false,
    activeLine: -1,
    foldedHeadings: new Set(),
    noteTitles: [],
    tags: [],
    images: {}, // filename -> dataURI
    undoStack: [],
    redoStack: [],
    lastUndoAt: 0,
    saveTimer: null,
    acState: null // { kind: 'wiki'|'tag', lineIdx, startCol, query, items, selectedIdx }
  };

  function postSwift(payload) {
    try {
      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.engram) {
        window.webkit.messageHandlers.engram.postMessage(JSON.stringify(payload));
      }
    } catch (e) {}
  }

  function escapeHtml(s) {
    return s
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }

  // ===== YAML FRONTMATTER DETECTION =====
  function parseFrontMatter(lines) {
    if (lines.length < 3 || lines[0].trim() !== '---') return null;
    let end = -1;
    for (let i = 1; i < lines.length; i++) {
      if (lines[i].trim() === '---') { end = i; break; }
    }
    if (end === -1) return null;
    const props = [];
    for (let i = 1; i < end; i++) {
      const m = lines[i].match(/^([A-Za-z0-9_\-\s]+?):\s*(.*)$/);
      if (m) props.push({ key: m[1].trim(), value: m[2].trim(), line: i });
    }
    return { start: 0, end, props };
  }

  function renderPropertiesBar(fm) {
    propsBarEl.innerHTML = '';
    if (!fm || fm.props.length === 0) {
      propsBarEl.classList.remove('visible');
      return;
    }
    propsBarEl.classList.add('visible');
    fm.props.forEach((p) => {
      const chip = document.createElement('span');
      chip.className = 'prop-chip';
      chip.innerHTML = `<span class="prop-key">${escapeHtml(p.key)}</span><span class="prop-val">${escapeHtml(p.value)}</span>${state.readOnly ? '' : '<span class="prop-del" title="Remove">×</span>'}`;
      chip.addEventListener('click', (e) => {
        if (state.readOnly) return;
        if (e.target.classList.contains('prop-del')) {
          e.stopPropagation();
          removeProperty(p.key);
          return;
        }
        const nextVal = window.prompt(`Edit "${p.key}"`, p.value);
        if (nextVal !== null) {
          pushUndo();
          state.lines[p.line] = `${p.key}: ${nextVal}`;
          commitAndRender(-1);
        }
      });
      propsBarEl.appendChild(chip);
    });
    if (!state.readOnly) {
      const addBtn = document.createElement('button');
      addBtn.className = 'prop-add-btn';
      addBtn.textContent = '+ Property';
      addBtn.addEventListener('click', () => addPropertyPrompt());
      propsBarEl.appendChild(addBtn);
    }
  }

  function addPropertyPrompt() {
    if (state.readOnly) return;
    const key = window.prompt('Property name (e.g. status, author, project):', '');
    if (!key || !key.trim()) return;
    const val = window.prompt(`Value for "${key.trim()}":`, '');
    if (val === null) return;
    pushUndo();
    const fm = parseFrontMatter(state.lines);
    const cleanLine = `${key.trim()}: ${val.trim()}`;
    if (fm) {
      state.lines.splice(fm.end, 0, cleanLine);
    } else {
      state.lines.unshift('---', cleanLine, '---', '');
    }
    commitAndRender(-1);
  }

  function removeProperty(key) {
    const fm = parseFrontMatter(state.lines);
    if (!fm) return;
    pushUndo();
    const idx = fm.props.findIndex(p => p.key === key);
    if (idx >= 0) {
      state.lines.splice(fm.props[idx].line, 1);
      const updated = parseFrontMatter(state.lines);
      if (updated && updated.props.length === 0) {
        state.lines.splice(0, updated.end + 1);
        if (state.lines.length > 0 && state.lines[0] === '') state.lines.shift();
      }
      commitAndRender(-1);
    }
  }

  // ===== SYNTAX HIGHLIGHTER FOR CODE BLOCKS =====
  function highlightCode(code, lang) {
    const l = (lang || '').toLowerCase();
    const kwSet = new Set([
      'func','let','var','struct','class','enum','protocol','extension','import','return','if','else','guard','for','while','switch','case','default','break','continue','async','await','try','catch','throw','throws','public','private','internal','static','final','actor','true','false','nil','self','Self','in','where','defer',
      'def','from','as','with','yield','lambda','None','True','False','and','or','not','pass','raise','except','finally',
      'const','function','export','new','typeof','interface','type','extends','implements','null','undefined','of',
      'fn','pub','mut','impl','trait','match','use','mod','crate','Some','Ok','Err',
      'SELECT','FROM','WHERE','INSERT','INTO','UPDATE','DELETE','CREATE','TABLE','JOIN','LEFT','ORDER','BY','GROUP','LIMIT','VALUES','AND','OR','NOT','NULL','AS'
    ]);

    let out = '';
    let i = 0;
    const n = code.length;
    while (i < n) {
      // Line comment // or #
      if ((code[i] === '/' && code[i+1] === '/') || ((l === 'python' || l === 'py' || l === 'bash' || l === 'sh' || l === 'yaml' || l === 'yml' || l === 'ruby') && code[i] === '#')) {
        let j = i;
        while (j < n && code[j] !== '\n') j++;
        out += `<span class="tok-cmt">${escapeHtml(code.slice(i, j))}</span>`;
        i = j; continue;
      }
      // Block comment /* */
      if (code[i] === '/' && code[i+1] === '*') {
        let j = code.indexOf('*/', i + 2);
        j = j === -1 ? n : j + 2;
        out += `<span class="tok-cmt">${escapeHtml(code.slice(i, j))}</span>`;
        i = j; continue;
      }
      // Strings
      if (code[i] === '"' || code[i] === "'" || code[i] === '`') {
        const q = code[i];
        let j = i + 1;
        while (j < n && code[j] !== q && code[j] !== '\n') {
          if (code[j] === '\\') j++;
          j++;
        }
        if (j < n && code[j] === q) j++;
        out += `<span class="tok-str">${escapeHtml(code.slice(i, j))}</span>`;
        i = j; continue;
      }
      // Numbers
      if (/[0-9]/.test(code[i]) && (i === 0 || !/[A-Za-z0-9_]/.test(code[i-1]))) {
        let j = i;
        while (j < n && /[0-9._xXa-fA-F]/.test(code[j])) j++;
        out += `<span class="tok-num">${escapeHtml(code.slice(i, j))}</span>`;
        i = j; continue;
      }
      // Identifiers
      if (/[A-Za-z_]/.test(code[i])) {
        let j = i;
        while (j < n && /[A-Za-z0-9_]/.test(code[j])) j++;
        const word = code.slice(i, j);
        if (kwSet.has(word) || (l === 'sql' && kwSet.has(word.toUpperCase()))) {
          out += `<span class="tok-kw">${escapeHtml(word)}</span>`;
        } else if (/^[A-Z][A-Za-z0-9_]*$/.test(word)) {
          out += `<span class="tok-type">${escapeHtml(word)}</span>`;
        } else if (code[j] === '(') {
          out += `<span class="tok-fn">${escapeHtml(word)}</span>`;
        } else {
          out += escapeHtml(word);
        }
        i = j; continue;
      }
      out += escapeHtml(code[i]);
      i++;
    }
    return out;
  }

  // ===== INLINE MARKDOWN RENDERER (Hide / Dim / Show) =====
  function renderInline(raw, revealSyntax) {
    const showSyn = revealSyntax || state.markupMode === 'show';
    const dimSyn = revealSyntax || state.markupMode === 'dim';
    const syn = (s) => (showSyn || dimSyn) ? `<span class="md-syn">${escapeHtml(s)}</span>` : '';

    // Tokenize left-to-right cleanly without overlapping regex corruption
    let out = '';
    let i = 0;
    const n = raw.length;

    while (i < n) {
      // Escaped char
      if (raw[i] === '\\' && i + 1 < n) {
        out += syn('\\') + escapeHtml(raw[i + 1]);
        i += 2; continue;
      }

      // Inline code `...`
      if (raw[i] === '`') {
        const end = raw.indexOf('`', i + 1);
        if (end !== -1 && end > i + 1) {
          const inner = raw.slice(i + 1, end);
          out += `${syn('`')}<code class="md-code">${escapeHtml(inner)}</code>${syn('`')}`;
          i = end + 1; continue;
        }
      }

      // Wiki-link [[Target|Alias]] or [[Target#Heading]]
      if (raw[i] === '[' && raw[i + 1] === '[') {
        const end = raw.indexOf(']]', i + 2);
        if (end !== -1 && end > i + 2) {
          const inner = raw.slice(i + 2, end);
          const pipeIdx = inner.indexOf('|');
          const targetPart = pipeIdx >= 0 ? inner.slice(0, pipeIdx) : inner;
          const display = pipeIdx >= 0 ? inner.slice(pipeIdx + 1) : inner;
          const hashIdx = targetPart.indexOf('#');
          const slashIdx = targetPart.indexOf('/');
          let targetNote = targetPart;
          let targetHeading = '';
          if (hashIdx >= 0) {
            targetNote = targetPart.slice(0, hashIdx);
            targetHeading = targetPart.slice(hashIdx + 1);
          } else if (slashIdx >= 0) {
            targetNote = targetPart.slice(0, slashIdx);
            targetHeading = targetPart.slice(slashIdx + 1);
          }
          if (revealSyntax) {
            out += `${syn('[[')}<span class="md-wiki" data-wiki="${escapeHtml(targetNote)}" data-heading="${escapeHtml(targetHeading)}">${escapeHtml(inner)}</span>${syn(']]')}`;
          } else {
            out += `<span class="md-wiki" data-wiki="${escapeHtml(targetNote)}" data-heading="${escapeHtml(targetHeading)}">${escapeHtml(display)}</span>`;
          }
          i = end + 2; continue;
        }
      }

      // Markdown link [label](url)
      if (raw[i] === '[') {
        const m = raw.slice(i).match(/^\[([^\]]+)\]\(([^)\s]+)\)/);
        if (m) {
          const label = m[1];
          const url = m[2];
          if (revealSyntax) {
            out += `${syn('[')}<a class="md-link" data-url="${escapeHtml(url)}">${escapeHtml(label)}</a>${syn(`](${url})`)}`;
          } else {
            out += `<a class="md-link" data-url="${escapeHtml(url)}" title="${escapeHtml(url)}">${escapeHtml(label)}</a>`;
          }
          i += m[0].length; continue;
        }
      }

      // Highlight =={color}text== or ==text==
      if (raw[i] === '=' && raw[i + 1] === '=') {
        const end = raw.indexOf('==', i + 2);
        if (end !== -1 && end > i + 2) {
          let inner = raw.slice(i + 2, end);
          let color = 'yellow';
          let openMark = '==';
          const cm = inner.match(/^\{(yellow|green|blue|pink|violet)\}/);
          if (cm) {
            color = cm[1];
            openMark = `=={${color}}`;
            inner = inner.slice(cm[0].length);
          }
          out += `${syn(openMark)}<mark class="md-hl md-hl-${color}">${renderInline(inner, revealSyntax)}</mark>${syn('==')}`;
          i = end + 2; continue;
        }
      }

      // Bold+Italic ***...***
      if (raw.startsWith('***', i)) {
        const end = raw.indexOf('***', i + 3);
        if (end !== -1 && end > i + 3) {
          out += `${syn('***')}<strong class="md-bold"><em class="md-italic">${renderInline(raw.slice(i + 3, end), revealSyntax)}</em></strong>${syn('***')}`;
          i = end + 3; continue;
        }
      }

      // Bold **...**
      if (raw.startsWith('**', i)) {
        const end = raw.indexOf('**', i + 2);
        if (end !== -1 && end > i + 2) {
          out += `${syn('**')}<strong class="md-bold">${renderInline(raw.slice(i + 2, end), revealSyntax)}</strong>${syn('**')}`;
          i = end + 2; continue;
        }
      }

      // Strikethrough ~~...~~
      if (raw.startsWith('~~', i)) {
        const end = raw.indexOf('~~', i + 2);
        if (end !== -1 && end > i + 2) {
          out += `${syn('~~')}<del class="md-strike">${renderInline(raw.slice(i + 2, end), revealSyntax)}</del>${syn('~~')}`;
          i = end + 2; continue;
        }
      }

      // Underline ~...~
      if (raw[i] === '~' && raw[i + 1] !== '~') {
        const end = raw.indexOf('~', i + 1);
        if (end !== -1 && end > i + 1 && raw[end + 1] !== '~') {
          out += `${syn('~')}<span class="md-underline">${renderInline(raw.slice(i + 1, end), revealSyntax)}</span>${syn('~')}`;
          i = end + 1; continue;
        }
      }

      // Italic *...*
      if (raw[i] === '*' && raw[i + 1] !== '*' && raw[i + 1] !== ' ') {
        const end = raw.indexOf('*', i + 1);
        if (end !== -1 && end > i + 1 && raw[end - 1] !== ' ') {
          out += `${syn('*')}<em class="md-italic">${renderInline(raw.slice(i + 1, end), revealSyntax)}</em>${syn('*')}`;
          i = end + 1; continue;
        }
      }

      // Inline Tag #tag or #nested/tag or #multi word# (closing # cannot start another tag)
      if (raw[i] === '#' && (i === 0 || /[\s(\[{]/.test(raw[i - 1]))) {
        const mMulti = raw.slice(i).match(/^#([A-Za-z0-9_\-/\u00C0-\u024F][A-Za-z0-9_\-/\u00C0-\u024F ]*[A-Za-z0-9_\-/\u00C0-\u024F])#(?![A-Za-z0-9_\u00C0-\u024F])/);
        const mSimple = raw.slice(i).match(/^#([A-Za-z0-9_\-/\u00C0-\u024F]+)/);
        const match = mMulti || mSimple;
        if (match && !/^[0-9]+$/.test(match[1])) {
          const tagPath = match[1].replace(/\/+$/, '').trim();
          if (tagPath.length > 0) {
            out += `<span class="md-tag" data-tag="${escapeHtml(tagPath)}">#${escapeHtml(tagPath)}</span>`;
            i += match[0].length; continue;
          }
        }
      }

      // Bare URL https://...
      if (raw.startsWith('https://', i) || raw.startsWith('http://', i)) {
        const m = raw.slice(i).match(/^https?:\/\/[^\s<>)\]]+/);
        if (m) {
          out += `<a class="md-link" data-url="${escapeHtml(m[0])}">${escapeHtml(m[0])}</a>`;
          i += m[0].length; continue;
        }
      }

      out += escapeHtml(raw[i]);
      i++;
    }
    return out;
  }

  // ===== LINE PARSING HELPERS =====
  function parseTaskLine(line) {
    const m = line.match(/^(\s*)([-*+])\s+\[([ xX])\]\s?(.*)$/);
    if (!m) return null;
    return { indent: m[1], bullet: m[2], checked: m[3].toLowerCase() === 'x', text: m[4] };
  }

  function parseBulletLine(line) {
    const m = line.match(/^(\s*)([-*+])\s+(.*)$/);
    if (!m) return null;
    return { indent: m[1], bullet: m[2], text: m[3] };
  }

  function parseOrderedLine(line) {
    const m = line.match(/^(\s*)(\d+)([.)])\s+(.*)$/);
    if (!m) return null;
    return { indent: m[1], num: m[2], delim: m[3], text: m[4] };
  }

  function parseHeadingLine(line) {
    const m = line.match(/^(#{1,6})\s+(.*)$/);
    if (!m) return null;
    return { level: m[1].length, hashes: m[1], text: m[2] };
  }

  function parseImageLine(line) {
    const m = line.trim().match(/^!\[([^\]]*)\]\(([^)]+)\)$/);
    if (!m) return null;
    return { alt: m[1], src: m[2].trim() };
  }

  function isTableSeparator(line) {
    return /^\s*\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)+\|?\s*$/.test(line);
  }

  function splitTableRow(line) {
    let s = line.trim();
    if (s.startsWith('|')) s = s.slice(1);
    if (s.endsWith('|')) s = s.slice(0, -1);
    return s.split('|').map(c => c.trim());
  }

  function buildTableRow(cells) {
    return '| ' + cells.map(c => c.replace(/\|/g, '\\|').trim()).join(' | ') + ' |';
  }

  function calloutStyle(kind) {
    switch (kind.toUpperCase()) {
      case 'TIP': return { color: 'var(--success)', title: 'Tip', icon: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M9 18h6M10 22h4M12 2a7 7 0 0 0-4 12.7V16h8v-1.3A7 7 0 0 0 12 2z"/></svg>' };
      case 'IMPORTANT': return { color: 'var(--syn-fn)', title: 'Important', icon: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><circle cx="12" cy="12" r="10"/><line x1="12" y1="8" x2="12" y2="12"/><line x1="12" y1="16" x2="12.01" y2="16"/></svg>' };
      case 'WARNING': return { color: 'var(--warning)', title: 'Warning', icon: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M10.29 3.86L1.82 18a2 2 0 0 0 1.71 3h16.94a2 2 0 0 0 1.71-3L13.71 3.86a2 2 0 0 0-3.42 0z"/><line x1="12" y1="9" x2="12" y2="13"/><line x1="12" y1="17" x2="12.01" y2="17"/></svg>' };
      case 'CAUTION': return { color: 'var(--danger)', title: 'Caution', icon: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><polygon points="7.86 2 16.14 2 22 7.86 22 16.14 16.14 22 7.86 22 2 16.14 2 7.86 7.86 2"/><line x1="12" y1="8" x2="12" y2="12"/><line x1="12" y1="16" x2="12.01" y2="16"/></svg>' };
      default: return { color: 'var(--syn-type)', title: 'Note', icon: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><circle cx="12" cy="12" r="10"/><line x1="12" y1="16" x2="12" y2="12"/><line x1="12" y1="8" x2="12.01" y2="8"/></svg>' };
    }
  }

  // ===== FOLDING COMPUTATION =====
  function computeHiddenLines(lines, startIdx) {
    const hidden = new Set();
    const foldCounts = new Map();
    let i = startIdx;
    while (i < lines.length) {
      const h = parseHeadingLine(lines[i]);
      if (h && state.foldedHeadings.has(i)) {
        let j = i + 1;
        while (j < lines.length) {
          const nextH = parseHeadingLine(lines[j]);
          if (nextH && nextH.level <= h.level) break;
          hidden.add(j);
          j++;
        }
        foldCounts.set(i, j - i - 1);
        i = j;
        continue;
      }
      i++;
    }
    return { hidden, foldCounts };
  }

  // ===== RENDER FULL DOCUMENT =====
  function renderDocument(focusLineIdx = state.activeLine, caretCol = null) {
    const fm = parseFrontMatter(state.lines);
    renderPropertiesBar(fm);

    const startLine = fm ? fm.end + 1 : 0;
    const { hidden, foldCounts } = computeHiddenLines(state.lines, startLine);

    docEl.innerHTML = '';
    let i = startLine;
    let elementToFocus = null;

    while (i < state.lines.length) {
      if (hidden.has(i)) { i++; continue; }
      const line = state.lines[i];

      // 1. Fenced Code Block ```lang ... ```
      const fenceMatch = line.match(/^```([A-Za-z0-9_+#.\-]*)\s*$/);
      if (fenceMatch) {
        let end = i + 1;
        while (end < state.lines.length && !state.lines[end].match(/^```\s*$/)) end++;
        const lang = fenceMatch[1] || '';
        const bodyLines = state.lines.slice(i + 1, end);
        const isEditingBlock = !state.readOnly && (focusLineIdx >= i && focusLineIdx <= Math.min(end, state.lines.length - 1));
        const blockStart = i;
        const blockEnd = end;

        const wrap = document.createElement('div');
        wrap.className = 'md-codeblock';
        wrap.dataset.start = String(blockStart);

        const hdr = document.createElement('div');
        hdr.className = 'codeblock-header';
        hdr.innerHTML = `<span class="codeblock-lang">${escapeHtml(lang || 'code')}</span>`;
        const copyBtn = document.createElement('button');
        copyBtn.className = 'codeblock-copy';
        copyBtn.textContent = 'Copy';
        copyBtn.addEventListener('click', (e) => {
          e.stopPropagation();
          const codeStr = bodyLines.join('\n');
          postSwift({ type: 'copyText', text: codeStr });
          copyBtn.textContent = 'Copied ✓';
          copyBtn.classList.add('copied');
          setTimeout(() => { copyBtn.textContent = 'Copy'; copyBtn.classList.remove('copied'); }, 1400);
        });
        hdr.appendChild(copyBtn);
        wrap.appendChild(hdr);

        if (isEditingBlock) {
          const ta = document.createElement('textarea');
          ta.className = 'codeblock-edit';
          ta.spellcheck = false;
          ta.value = bodyLines.join('\n');
          ta.rows = Math.max(2, bodyLines.length);
          ta.addEventListener('input', () => {
            pushUndo();
            const newBody = ta.value.split('\n');
            const hasClose = blockEnd < state.lines.length && /^```\s*$/.test(state.lines[blockEnd]);
            const replaceCount = (hasClose ? blockEnd + 1 : state.lines.length) - blockStart;
            const replacement = ['```' + lang, ...newBody, '```'];
            state.lines.splice(blockStart, replaceCount, ...replacement);
            ta.rows = Math.max(2, newBody.length);
            scheduleSave();
          });
          ta.addEventListener('keydown', (e) => {
            if (e.key === 'Tab') {
              e.preventDefault();
              const s = ta.selectionStart, endPos = ta.selectionEnd;
              ta.value = ta.value.slice(0, s) + '  ' + ta.value.slice(endPos);
              ta.selectionStart = ta.selectionEnd = s + 2;
              ta.dispatchEvent(new Event('input'));
            } else if (e.key === 'Escape') {
              state.activeLine = -1;
              renderDocument(-1);
            } else if (e.key === 'ArrowDown' && ta.selectionStart === ta.value.length) {
              const nextIdx = blockStart + ta.value.split('\n').length + 2;
              if (nextIdx < state.lines.length) {
                e.preventDefault();
                focusLine(nextIdx, 0);
              }
            } else if (e.key === 'ArrowUp' && ta.selectionStart === 0 && blockStart > startLine) {
              e.preventDefault();
              focusLine(blockStart - 1, state.lines[blockStart - 1].length);
            }
          });
          ta.addEventListener('blur', () => {
            setTimeout(() => {
              if (document.activeElement !== ta) {
                if (state.activeLine >= blockStart && state.activeLine <= blockEnd) {
                  state.activeLine = -1;
                  renderDocument(-1);
                }
              }
            }, 40);
          });
          wrap.appendChild(ta);
          elementToFocus = { el: ta, isTextarea: true };
        } else {
          const pre = document.createElement('pre');
          pre.className = 'codeblock-pre';
          pre.innerHTML = highlightCode(bodyLines.join('\n'), lang);
          pre.addEventListener('click', () => {
            if (state.readOnly) return;
            state.activeLine = blockStart + 1;
            renderDocument(blockStart + 1);
          });
          wrap.appendChild(pre);
        }

        docEl.appendChild(wrap);
        i = end + 1;
        continue;
      }

      // 2. Callout Card > [!NOTE|TIP|IMPORTANT|WARNING|CAUTION]
      const calloutMatch = line.match(/^>\s*\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*(.*)$/i);
      if (calloutMatch && focusLineIdx !== i) {
        let end = i + 1;
        while (end < state.lines.length && /^>\s?/.test(state.lines[end])) end++;
        const isEditingCallout = focusLineIdx >= i && focusLineIdx < end;
        if (!isEditingCallout) {
          const kind = calloutMatch[1].toUpperCase();
          const style = calloutStyle(kind);
          const title = calloutMatch[2].trim() || style.title;
          const bodyLines = state.lines.slice(i + 1, end).map(l => l.replace(/^>\s?/, ''));
          const card = document.createElement('div');
          card.className = 'md-callout';
          card.style.setProperty('--callout-color', style.color);
          const bodyHtml = bodyLines.map(l => `<p>${renderInline(l, false) || '&nbsp;'}</p>`).join('');
          card.innerHTML = `<div class="callout-header">${style.icon}<span>${escapeHtml(title)}</span></div><div class="callout-body">${bodyHtml}</div>`;
          const callStart = i;
          card.addEventListener('click', (e) => {
            if (handleInlineClick(e)) return;
            if (!state.readOnly) focusLine(callStart, state.lines[callStart].length);
          });
          docEl.appendChild(card);
          i = end;
          continue;
        }
      }

      // 3. Interactive GFM Table
      if (line.includes('|') && i + 1 < state.lines.length && isTableSeparator(state.lines[i + 1])) {
        let end = i + 2;
        while (end < state.lines.length && state.lines[end].includes('|') && state.lines[end].trim() !== '') end++;
        const tableStart = i;
        const tableEnd = end;
        const headers = splitTableRow(state.lines[tableStart]);
        const aligns = splitTableRow(state.lines[tableStart + 1]).map(c => {
          if (c.startsWith(':') && c.endsWith(':')) return 'center';
          if (c.endsWith(':')) return 'right';
          return 'left';
        });
        const bodyRows = state.lines.slice(tableStart + 2, tableEnd).map(splitTableRow);

        const wrap = document.createElement('div');
        wrap.className = 'md-table-wrap';
        const tbl = document.createElement('table');
        tbl.className = 'md-table';

        function setupTableCell(cellEl, rawValue, rowLineIdx, colIdx, minCols) {
          cellEl.dataset.raw = rawValue;
          cellEl.innerHTML = renderInline(rawValue, false) || '';
          if (state.readOnly) return;
          cellEl.contentEditable = 'true';
          cellEl.addEventListener('focus', () => {
            cellEl.textContent = cellEl.dataset.raw || '';
          });
          cellEl.addEventListener('input', () => {
            pushUndo();
            const val = cellEl.textContent || '';
            cellEl.dataset.raw = val;
            const cols = splitTableRow(state.lines[rowLineIdx]);
            while (cols.length < Math.max(minCols, colIdx + 1)) cols.push('');
            cols[colIdx] = val;
            state.lines[rowLineIdx] = buildTableRow(cols);
            scheduleSave();
          });
          cellEl.addEventListener('blur', () => {
            cellEl.innerHTML = renderInline(cellEl.dataset.raw || '', false) || '';
          });
          cellEl.addEventListener('click', (e) => { handleInlineClick(e); });
        }

        const thead = document.createElement('thead');
        const htr = document.createElement('tr');
        headers.forEach((cellText, colIdx) => {
          const th = document.createElement('th');
          th.style.textAlign = aligns[colIdx] || 'left';
          setupTableCell(th, cellText, tableStart, colIdx, headers.length);
          htr.appendChild(th);
        });
        thead.appendChild(htr);
        tbl.appendChild(thead);

        const tbody = document.createElement('tbody');
        bodyRows.forEach((cells, rIdx) => {
          const tr = document.createElement('tr');
          const lineIdx = tableStart + 2 + rIdx;
          const colCount = Math.max(headers.length, cells.length);
          for (let cIdx = 0; cIdx < colCount; cIdx++) {
            const td = document.createElement('td');
            td.style.textAlign = aligns[cIdx] || 'left';
            setupTableCell(td, cells[cIdx] || '', lineIdx, cIdx, colCount);
            tr.appendChild(td);
          }
          tbody.appendChild(tr);
        });
        tbl.appendChild(tbody);
        wrap.appendChild(tbl);

        if (!state.readOnly) {
          const bar = document.createElement('div');
          bar.className = 'table-actions';
          const addRowBtn = document.createElement('button');
          addRowBtn.className = 'table-action-btn';
          addRowBtn.textContent = '+ Row';
          addRowBtn.addEventListener('click', () => {
            pushUndo();
            const emptyRow = buildTableRow(headers.map(() => ''));
            state.lines.splice(tableEnd, 0, emptyRow);
            commitAndRender(-1);
          });
          const addColBtn = document.createElement('button');
          addColBtn.className = 'table-action-btn';
          addColBtn.textContent = '+ Column';
          addColBtn.addEventListener('click', () => {
            pushUndo();
            const hCols = splitTableRow(state.lines[tableStart]); hCols.push('Column');
            state.lines[tableStart] = buildTableRow(hCols);
            const sCols = splitTableRow(state.lines[tableStart + 1]); sCols.push('---');
            state.lines[tableStart + 1] = buildTableRow(sCols);
            for (let r = tableStart + 2; r < tableEnd; r++) {
              const rc = splitTableRow(state.lines[r]); rc.push('');
              state.lines[r] = buildTableRow(rc);
            }
            commitAndRender(-1);
          });
          bar.appendChild(addRowBtn);
          bar.appendChild(addColBtn);
          wrap.appendChild(bar);
        }

        docEl.appendChild(wrap);
        i = tableEnd;
        continue;
      }

      // 4. Horizontal Rule --- / ***
      if (/^\s*([-*_])\1{2,}\s*$/.test(line) && focusLineIdx !== i) {
        const hr = document.createElement('div');
        hr.className = 'md-hr';
        const idxCopy = i;
        hr.addEventListener('click', () => { if (!state.readOnly) focusLine(idxCopy, line.length); });
        docEl.appendChild(hr);
        i++; continue;
      }

      // 5. Inline Image ![alt](src) — strictly local verified data: attachments (never auto-fetch remote URLs)
      const imgMatch = parseImageLine(line);
      if (imgMatch && focusLineIdx !== i) {
        const resolved = state.images[imgMatch.src] || null;
        if (resolved && resolved.startsWith('data:')) {
          const wrap = document.createElement('div');
          wrap.className = 'md-img-wrap';
          wrap.innerHTML = `<img src="${escapeHtml(resolved)}" alt="${escapeHtml(imgMatch.alt)}" />${imgMatch.alt ? `<div class="md-img-caption">${escapeHtml(imgMatch.alt)}</div>` : ''}`;
          const idxCopy = i;
          wrap.addEventListener('dblclick', () => { if (!state.readOnly) focusLine(idxCopy, line.length); });
          docEl.appendChild(wrap);
          i++; continue;
        }
      }

      // 6. Standard Interactive Line (Heading, Task, Bullet, Ordered, Blockquote, Paragraph)
      const lineIdx = i;
      const isEditing = !state.readOnly && (focusLineIdx === lineIdx);
      const heading = parseHeadingLine(line);
      const task = parseTaskLine(line);
      const bullet = !task ? parseBulletLine(line) : null;
      const ordered = !task && !bullet ? parseOrderedLine(line) : null;
      const isQuote = !heading && !task && !bullet && !ordered && /^>\s?/.test(line);

      const el = document.createElement('div');
      el.className = 'md-line';
      el.dataset.line = String(lineIdx);
      if (line === '') el.classList.add('empty-line');

      if (heading) {
        el.classList.add('h' + heading.level);
        if (!isEditing) {
          const folded = state.foldedHeadings.has(lineIdx);
          const foldBtn = document.createElement('button');
          foldBtn.className = 'fold-btn' + (folded ? ' folded' : '');
          foldBtn.title = folded ? 'Expand section' : 'Collapse section';
          foldBtn.innerHTML = '<svg viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><polyline points="2.5 4.2 6 7.8 9.5 4.2"/></svg>';
          foldBtn.addEventListener('click', (e) => {
            e.stopPropagation();
            if (state.foldedHeadings.has(lineIdx)) state.foldedHeadings.delete(lineIdx);
            else state.foldedHeadings.add(lineIdx);
            renderDocument(-1);
          });
          el.appendChild(foldBtn);

          const textSpan = document.createElement('span');
          const prefix = state.markupMode === 'hide' ? '' : `<span class="md-syn">${escapeHtml(heading.hashes)} </span>`;
          textSpan.innerHTML = prefix + renderInline(heading.text, false);
          el.appendChild(textSpan);

          if (folded) {
            const cnt = foldCounts.get(lineIdx) || 0;
            const pill = document.createElement('span');
            pill.className = 'folded-pill';
            pill.textContent = cnt > 0 ? `··· ${cnt} line${cnt === 1 ? '' : 's'}` : '···';
            pill.addEventListener('click', (e) => {
              e.stopPropagation();
              state.foldedHeadings.delete(lineIdx);
              renderDocument(-1);
            });
            el.appendChild(pill);
          }
          attachInactiveLineClick(el, lineIdx);
        } else {
          setupEditableLine(el, lineIdx, line);
          elementToFocus = { el, caretCol };
        }
      } else if (task) {
        el.classList.add('task-line');
        if (task.checked) el.classList.add('checked');
        const indentPx = Math.floor(task.indent.replace(/\t/g, '  ').length / 2) * 22;
        if (indentPx > 0) el.style.paddingLeft = `${indentPx}px`;

        const cbBtn = document.createElement('button');
        cbBtn.className = 'task-check-btn' + (task.checked ? ' checked' : '');
        cbBtn.type = 'button';
        cbBtn.title = task.checked ? 'Mark incomplete' : 'Complete task';
        cbBtn.innerHTML = '<svg viewBox="0 0 20 20"><circle class="task-circle" cx="10" cy="10" r="8"/><polyline class="task-tick" points="6.2 10.3 8.8 12.9 14.0 7.5"/></svg>';
        cbBtn.addEventListener('mousedown', (e) => e.preventDefault());
        cbBtn.addEventListener('click', (e) => {
          e.stopPropagation();
          toggleTaskAtLine(lineIdx);
        });
        el.appendChild(cbBtn);

        const content = document.createElement('div');
        content.className = 'task-content';
        if (isEditing) {
          setupEditableTaskContent(content, lineIdx, task);
          elementToFocus = { el: content, caretCol: caretCol !== null ? Math.max(0, caretCol - (task.indent.length + 6)) : null };
        } else {
          content.innerHTML = renderInline(task.text, false) || '&nbsp;';
          attachInactiveLineClick(content, lineIdx, task.indent.length + 6);
        }
        el.appendChild(content);
      } else if (bullet && !isEditing) {
        el.classList.add('bullet-line');
        const depth = Math.floor(bullet.indent.replace(/\t/g, '  ').length / 2);
        if (depth > 0) el.style.paddingLeft = `${depth * 22}px`;
        const dot = document.createElement('span');
        dot.className = 'bullet-dot';
        dot.textContent = depth % 2 === 1 ? '◦' : '•';
        el.appendChild(dot);

        const content = document.createElement('div');
        content.className = 'list-content';
        content.innerHTML = renderInline(bullet.text, false) || '&nbsp;';
        attachInactiveLineClick(content, lineIdx, bullet.indent.length + 2);
        el.appendChild(content);
      } else if (ordered && !isEditing) {
        el.classList.add('ordered-line');
        const depth = Math.floor(ordered.indent.replace(/\t/g, '  ').length / 2);
        if (depth > 0) el.style.paddingLeft = `${depth * 22}px`;
        const num = document.createElement('span');
        num.className = 'ordered-num';
        num.textContent = `${ordered.num}${ordered.delim}`;
        el.appendChild(num);

        const content = document.createElement('div');
        content.className = 'list-content';
        content.innerHTML = renderInline(ordered.text, false) || '&nbsp;';
        attachInactiveLineClick(content, lineIdx, ordered.indent.length + ordered.num.length + 2);
        el.appendChild(content);
      } else if (isQuote && !isEditing) {
        el.classList.add('quote-line');
        const inner = line.replace(/^>\s?/, '');
        const prefix = state.markupMode === 'hide' ? '' : '<span class="md-syn">&gt; </span>';
        el.innerHTML = prefix + (renderInline(inner, false) || '&nbsp;');
        attachInactiveLineClick(el, lineIdx, 2);
      } else if (isEditing) {
        if (isQuote) el.classList.add('quote-line');
        setupEditableLine(el, lineIdx, line);
        elementToFocus = { el, caretCol };
      } else {
        el.innerHTML = renderInline(line, false) || '&nbsp;';
        attachInactiveLineClick(el, lineIdx);
      }

      docEl.appendChild(el);
      i++;
    }

    if (elementToFocus) {
      const { el, isTextarea, caretCol: col } = elementToFocus;
      el.focus({ preventScroll: true });
      if (isTextarea) {
        el.selectionStart = el.selectionEnd = el.value.length;
      } else {
        placeCaret(el, col !== null ? col : (el.textContent || '').length);
      }
    }
  }

  function handleInlineClick(e) {
    const tagEl = e.target.closest('.md-tag');
    if (tagEl && tagEl.dataset.tag) {
      e.preventDefault();
      e.stopPropagation();
      postSwift({ type: 'tagClick', tag: tagEl.dataset.tag });
      return true;
    }
    const wikiEl = e.target.closest('.md-wiki');
    if (wikiEl && wikiEl.dataset.wiki) {
      e.preventDefault();
      e.stopPropagation();
      postSwift({ type: 'wikiClick', target: wikiEl.dataset.wiki, heading: wikiEl.dataset.heading || '' });
      return true;
    }
    const linkEl = e.target.closest('.md-link');
    if (linkEl && linkEl.dataset.url) {
      e.preventDefault();
      e.stopPropagation();
      postSwift({ type: 'linkClick', url: linkEl.dataset.url });
      return true;
    }
    return false;
  }

  function attachInactiveLineClick(el, lineIdx, prefixOffset = 0) {
    el.addEventListener('click', (e) => {
      if (handleInlineClick(e)) return;
      if (state.readOnly) return;
      // Approximate caret offset from click coordinates
      let clickCol = state.lines[lineIdx].length;
      try {
        const range = document.caretRangeFromPoint(e.clientX, e.clientY);
        if (range && el.contains(range.startContainer)) {
          const pre = document.createRange();
          pre.selectNodeContents(el);
          pre.setEnd(range.startContainer, range.startOffset);
          const visOffset = pre.toString().length;
          clickCol = Math.min(state.lines[lineIdx].length, visOffset + prefixOffset);
        }
      } catch (_) {}
      focusLine(lineIdx, clickCol);
    });
  }

  function setupEditableLine(el, lineIdx, rawText) {
    el.classList.add('editing');
    el.contentEditable = 'true';
    el.spellcheck = true;
    el.textContent = rawText;

    el.addEventListener('input', () => {
      pushUndo();
      const val = (el.textContent || '').replace(/\u00A0/g, ' ');
      state.lines[lineIdx] = val;
      updateAutocomplete(el, lineIdx, getCaretOffset(el));
      scheduleSave();
    });

    el.addEventListener('keydown', (e) => handleEditableKeydown(e, el, lineIdx, null));
    el.addEventListener('paste', (e) => handlePaste(e, el, lineIdx, null));
    el.addEventListener('blur', () => {
      setTimeout(() => {
        if (state.activeLine === lineIdx && document.activeElement !== el && !acEl.contains(document.activeElement)) {
          hideAutocomplete();
          state.activeLine = -1;
          renderDocument(-1);
        }
      }, 60);
    });
  }

  function setupEditableTaskContent(el, lineIdx, task) {
    el.classList.add('editing');
    el.contentEditable = 'true';
    el.spellcheck = true;
    el.textContent = task.text;

    const prefix = `${task.indent}${task.bullet} [${task.checked ? 'x' : ' '}] `;

    el.addEventListener('input', () => {
      pushUndo();
      const val = (el.textContent || '').replace(/\u00A0/g, ' ');
      state.lines[lineIdx] = prefix + val;
      updateAutocomplete(el, lineIdx, prefix.length + getCaretOffset(el));
      scheduleSave();
    });

    el.addEventListener('keydown', (e) => handleEditableKeydown(e, el, lineIdx, prefix));
    el.addEventListener('paste', (e) => handlePaste(e, el, lineIdx, prefix));
    el.addEventListener('blur', () => {
      setTimeout(() => {
        if (state.activeLine === lineIdx && document.activeElement !== el && !acEl.contains(document.activeElement)) {
          hideAutocomplete();
          state.activeLine = -1;
          renderDocument(-1);
        }
      }, 60);
    });
  }

  function focusLine(lineIdx, caretCol = null) {
    const fm = parseFrontMatter(state.lines);
    const minLine = fm ? fm.end + 1 : 0;
    const clamped = Math.max(minLine, Math.min(lineIdx, state.lines.length - 1));
    state.activeLine = clamped;
    renderDocument(clamped, caretCol);
  }

  function getCaretOffset(el) {
    const sel = window.getSelection();
    if (!sel || sel.rangeCount === 0) return (el.textContent || '').length;
    const range = sel.getRangeAt(0);
    if (!el.contains(range.startContainer)) return (el.textContent || '').length;
    const pre = document.createRange();
    pre.selectNodeContents(el);
    pre.setEnd(range.startContainer, range.startOffset);
    return pre.toString().length;
  }

  function getSelectionOffsets(el) {
    const sel = window.getSelection();
    if (!sel || sel.rangeCount === 0) {
      const len = (el.textContent || '').length;
      return { start: len, end: len };
    }
    const range = sel.getRangeAt(0);
    if (!el.contains(range.startContainer)) {
      const len = (el.textContent || '').length;
      return { start: len, end: len };
    }
    const sPre = document.createRange();
    sPre.selectNodeContents(el);
    sPre.setEnd(range.startContainer, range.startOffset);
    const ePre = document.createRange();
    ePre.selectNodeContents(el);
    ePre.setEnd(range.endContainer, range.endOffset);
    return { start: sPre.toString().length, end: ePre.toString().length };
  }

  function placeCaret(el, offset) {
    const text = el.textContent || '';
    const target = Math.max(0, Math.min(offset, text.length));
    const sel = window.getSelection();
    const range = document.createRange();
    if (!el.firstChild) {
      range.setStart(el, 0);
      range.collapse(true);
    } else {
      const node = el.firstChild;
      const len = node.nodeType === 3 ? node.length : 0;
      range.setStart(node, Math.min(target, len));
      range.collapse(true);
    }
    sel.removeAllRanges();
    sel.addRange(range);
  }

  // ===== INTERACTIVE CHECKBOX TOGGLE & AUTO-SORT =====
  function toggleTaskAtLine(lineIdx) {
    if (state.readOnly) return;
    const line = state.lines[lineIdx];
    const t = parseTaskLine(line);
    pushUndo();
    let checkedNow = false;
    if (t) {
      checkedNow = !t.checked;
      state.lines[lineIdx] = `${t.indent}${t.bullet} [${checkedNow ? 'x' : ' '}] ${t.text}`;
    } else {
      const b = parseBulletLine(line);
      if (b) state.lines[lineIdx] = `${b.indent}- [ ] ${b.text}`;
      else {
        const indent = (line.match(/^(\s*)/) || ['',''])[1];
        state.lines[lineIdx] = `${indent}- [ ] ${line.slice(indent.length)}`;
      }
    }
    if (state.autoSortTodos && checkedNow && t) {
      sortTaskGroupAround(lineIdx, t.indent);
    }
    commitAndRender(-1);
  }

  function sortTaskGroupAround(lineIdx, baseIndent) {
    let start = lineIdx;
    while (start > 0) {
      const p = parseTaskLine(state.lines[start - 1]);
      if (!p || p.indent !== baseIndent) break;
      start--;
    }
    let end = lineIdx;
    while (end + 1 < state.lines.length) {
      const n = parseTaskLine(state.lines[end + 1]);
      if (!n || n.indent !== baseIndent) break;
      end++;
    }
    const slice = state.lines.slice(start, end + 1);
    const open = slice.filter(l => !parseTaskLine(l).checked);
    const done = slice.filter(l => parseTaskLine(l).checked);
    state.lines.splice(start, slice.length, ...open, ...done);
  }

  // ===== SMART KEYBOARD HANDLING =====
  function handleEditableKeydown(e, el, lineIdx, taskPrefix) {
    // Autocomplete keyboard control first
    if (state.acState && state.acState.items.length > 0) {
      if (e.key === 'ArrowDown') {
        e.preventDefault();
        state.acState.selectedIdx = (state.acState.selectedIdx + 1) % state.acState.items.length;
        renderAutocompleteMenu();
        return;
      }
      if (e.key === 'ArrowUp') {
        e.preventDefault();
        state.acState.selectedIdx = (state.acState.selectedIdx - 1 + state.acState.items.length) % state.acState.items.length;
        renderAutocompleteMenu();
        return;
      }
      if (e.key === 'Enter' || e.key === 'Tab') {
        e.preventDefault();
        acceptAutocomplete(state.acState.selectedIdx);
        return;
      }
      if (e.key === 'Escape') {
        e.preventDefault();
        hideAutocomplete();
        return;
      }
    }

    const ctrl = e.ctrlKey || e.metaKey;

    // Undo / Redo
    if (ctrl && !e.altKey && e.key.toLowerCase() === 'z') {
      e.preventDefault();
      if (e.shiftKey) performRedo();
      else performUndo();
      return;
    }
    if (ctrl && !e.altKey && e.key.toLowerCase() === 'y') {
      e.preventDefault();
      performRedo();
      return;
    }

    // Inline formatting shortcuts
    if (ctrl && !e.altKey) {
      const k = e.key.toLowerCase();
      if (k === 'b' && !e.shiftKey) { e.preventDefault(); wrapSelection(el, lineIdx, taskPrefix, '**', '**'); return; }
      if (k === 'i' && !e.shiftKey) { e.preventDefault(); wrapSelection(el, lineIdx, taskPrefix, '*', '*'); return; }
      if (k === 'u' && !e.shiftKey) { e.preventDefault(); wrapSelection(el, lineIdx, taskPrefix, '~', '~'); return; }
      if (k === 'e' && !e.shiftKey) { e.preventDefault(); wrapSelection(el, lineIdx, taskPrefix, '`', '`'); return; }
      if (k === 'm' && e.shiftKey) { e.preventDefault(); wrapSelection(el, lineIdx, taskPrefix, '==', '=='); return; }
      if (k === 'l' && e.shiftKey) { e.preventDefault(); wrapSelection(el, lineIdx, taskPrefix, '~~', '~~'); return; }
      if (k === 't' && !e.shiftKey) { e.preventDefault(); toggleTaskAtLine(lineIdx); return; }
      if (k === 'k' && !e.shiftKey) { e.preventDefault(); wrapSelection(el, lineIdx, taskPrefix, '[', '](https://)'); return; }
    }

    // Ctrl+Alt+1..6 headings
    if (ctrl && e.altKey && /^[0-6]$/.test(e.key)) {
      e.preventDefault();
      applyBlockFormat('h' + e.key, lineIdx);
      return;
    }

    // Alt+Up / Alt+Down move line
    if (e.altKey && (e.key === 'ArrowUp' || e.key === 'ArrowDown')) {
      e.preventDefault();
      const dir = e.key === 'ArrowUp' ? -1 : 1;
      const target = lineIdx + dir;
      if (target >= 0 && target < state.lines.length) {
        pushUndo();
        const tmp = state.lines[lineIdx];
        state.lines[lineIdx] = state.lines[target];
        state.lines[target] = tmp;
        scheduleSave();
        focusLine(target, getCaretOffset(el) + (taskPrefix ? taskPrefix.length : 0));
      }
      return;
    }

    // Tab / Shift+Tab indent/outdent
    if (e.key === 'Tab') {
      e.preventDefault();
      pushUndo();
      const cur = state.lines[lineIdx];
      let delta = 0;
      if (e.shiftKey) {
        if (cur.startsWith('  ')) { state.lines[lineIdx] = cur.slice(2); delta = -2; }
        else if (cur.startsWith('\t') || cur.startsWith(' ')) { state.lines[lineIdx] = cur.slice(1); delta = -1; }
      } else {
        state.lines[lineIdx] = '  ' + cur;
        delta = 2;
      }
      scheduleSave();
      const col = Math.max(0, getCaretOffset(el) + (taskPrefix ? taskPrefix.length : 0) + delta);
      focusLine(lineIdx, col);
      return;
    }

    // Smart Enter
    if (e.key === 'Enter') {
      e.preventDefault();
      hideAutocomplete();
      pushUndo();
      const localCol = getCaretOffset(el);
      const raw = state.lines[lineIdx];
      const fullCol = taskPrefix ? taskPrefix.length + localCol : localCol;
      const before = raw.slice(0, fullCol);
      const after = raw.slice(fullCol);

      // Exit empty task/bullet/ordered/quote item
      const t = parseTaskLine(raw);
      if (t && t.text.trim() === '' && after.trim() === '') {
        state.lines[lineIdx] = '';
        scheduleSave();
        focusLine(lineIdx, 0);
        return;
      }
      const b = !t ? parseBulletLine(raw) : null;
      if (b && b.text.trim() === '' && after.trim() === '') {
        state.lines[lineIdx] = '';
        scheduleSave();
        focusLine(lineIdx, 0);
        return;
      }
      const o = !t && !b ? parseOrderedLine(raw) : null;
      if (o && o.text.trim() === '' && after.trim() === '') {
        state.lines[lineIdx] = '';
        scheduleSave();
        focusLine(lineIdx, 0);
        return;
      }
      if (/^>\s*$/.test(raw)) {
        state.lines[lineIdx] = '';
        scheduleSave();
        focusLine(lineIdx, 0);
        return;
      }

      let nextPrefix = '';
      if (!e.shiftKey) {
        if (t) nextPrefix = `${t.indent}${t.bullet} [ ] `;
        else if (b) nextPrefix = `${b.indent}${b.bullet} `;
        else if (o) nextPrefix = `${o.indent}${parseInt(o.num, 10) + 1}${o.delim} `;
        else if (/^>\s?/.test(raw)) nextPrefix = '> ';
      }

      state.lines[lineIdx] = before;
      state.lines.splice(lineIdx + 1, 0, nextPrefix + after);
      scheduleSave();
      focusLine(lineIdx + 1, nextPrefix.length);
      return;
    }

    // Backspace at start of line merges with previous line (or removes task prefix first)
    if (e.key === 'Backspace') {
      const sel = getSelectionOffsets(el);
      if (sel.start === 0 && sel.end === 0) {
        e.preventDefault();
        hideAutocomplete();
        if (taskPrefix) {
          // Strip `- [ ] ` prefix cleanly first
          pushUndo();
          state.lines[lineIdx] = state.lines[lineIdx].slice(taskPrefix.length);
          scheduleSave();
          focusLine(lineIdx, 0);
          return;
        }
        const fm = parseFrontMatter(state.lines);
        const minLine = fm ? fm.end + 1 : 0;
        if (lineIdx > minLine) {
          pushUndo();
          const prevLen = state.lines[lineIdx - 1].length;
          state.lines[lineIdx - 1] += state.lines[lineIdx];
          state.lines.splice(lineIdx, 1);
          scheduleSave();
          focusLine(lineIdx - 1, prevLen);
        }
        return;
      }
    }

    // ArrowUp / ArrowDown across lines
    if (e.key === 'ArrowUp' && !e.shiftKey) {
      const col = getCaretOffset(el);
      if (col === 0 || isCaretOnFirstVisualLine(el)) {
        const fm = parseFrontMatter(state.lines);
        const minLine = fm ? fm.end + 1 : 0;
        if (lineIdx > minLine) {
          e.preventDefault();
          focusLine(lineIdx - 1, Math.min(col, state.lines[lineIdx - 1].length));
        }
      }
    } else if (e.key === 'ArrowDown' && !e.shiftKey) {
      const col = getCaretOffset(el);
      const len = (el.textContent || '').length;
      if (col === len || isCaretOnLastVisualLine(el)) {
        if (lineIdx + 1 < state.lines.length) {
          e.preventDefault();
          focusLine(lineIdx + 1, Math.min(col, state.lines[lineIdx + 1].length));
        }
      }
    } else if (e.key === 'Escape') {
      e.preventDefault();
      state.activeLine = -1;
      renderDocument(-1);
    }
  }

  function isCaretOnFirstVisualLine(el) {
    const sel = window.getSelection();
    if (!sel || sel.rangeCount === 0) return true;
    const rect = sel.getRangeAt(0).getBoundingClientRect();
    const elRect = el.getBoundingClientRect();
    if (rect.height === 0) return true;
    return (rect.top - elRect.top) < rect.height * 0.9;
  }

  function isCaretOnLastVisualLine(el) {
    const sel = window.getSelection();
    if (!sel || sel.rangeCount === 0) return true;
    const rect = sel.getRangeAt(0).getBoundingClientRect();
    const elRect = el.getBoundingClientRect();
    if (rect.height === 0) return true;
    return (elRect.bottom - rect.bottom) < rect.height * 0.9;
  }

  // ===== SMART PASTE (Multi-line Markdown + Paste URL onto Selection) =====
  function handlePaste(e, el, lineIdx, taskPrefix) {
    const text = (e.clipboardData || window.clipboardData).getData('text/plain');
    if (!text) return;
    e.preventDefault();
    pushUndo();

    const sel = getSelectionOffsets(el);
    const localText = el.textContent || '';
    const prefix = taskPrefix || '';

    // Paste URL directly onto selected text -> [selection](url)
    if (sel.end > sel.start && /^https?:\/\/\S+$/.test(text.trim())) {
      const selected = localText.slice(sel.start, sel.end);
      const inserted = `[${selected}](${text.trim()})`;
      const updated = localText.slice(0, sel.start) + inserted + localText.slice(sel.end);
      state.lines[lineIdx] = prefix + updated;
      scheduleSave();
      focusLine(lineIdx, prefix.length + sel.start + inserted.length);
      return;
    }

    const pastedLines = text.replace(/\r\n/g, '\n').split('\n');
    const before = prefix + localText.slice(0, sel.start);
    const after = localText.slice(sel.end);

    if (pastedLines.length === 1) {
      state.lines[lineIdx] = before + pastedLines[0] + after;
      scheduleSave();
      focusLine(lineIdx, before.length + pastedLines[0].length);
    } else {
      const first = before + pastedLines[0];
      const middle = pastedLines.slice(1, -1);
      const last = pastedLines[pastedLines.length - 1] + after;
      state.lines.splice(lineIdx, 1, first, ...middle, last);
      scheduleSave();
      focusLine(lineIdx + pastedLines.length - 1, pastedLines[pastedLines.length - 1].length);
    }
  }

  // ===== INLINE & BLOCK FORMATTING API (called by shortcuts & Format Popover) =====
  function wrapSelection(el, lineIdx, taskPrefix, open, close) {
    pushUndo();
    const sel = getSelectionOffsets(el);
    const local = el.textContent || '';
    const prefix = taskPrefix || '';
    const chosen = local.slice(sel.start, sel.end);
    let updated, newCol;
    if (chosen.startsWith(open) && chosen.endsWith(close) && chosen.length >= open.length + close.length) {
      const unwrapped = chosen.slice(open.length, chosen.length - close.length);
      updated = local.slice(0, sel.start) + unwrapped + local.slice(sel.end);
      newCol = prefix.length + sel.start + unwrapped.length;
    } else {
      updated = local.slice(0, sel.start) + open + chosen + close + local.slice(sel.end);
      newCol = prefix.length + sel.start + open.length + chosen.length;
    }
    state.lines[lineIdx] = prefix + updated;
    scheduleSave();
    focusLine(lineIdx, newCol);
  }

  function applyBlockFormat(kind, targetLineIdx) {
    if (state.readOnly) return;
    const idx = targetLineIdx >= 0 ? targetLineIdx : Math.max(0, state.activeLine >= 0 ? state.activeLine : state.lines.length - 1);
    pushUndo();
    const raw = state.lines[idx] || '';

    if (/^h[0-6]$/.test(kind)) {
      const level = parseInt(kind[1], 10);
      const stripped = raw.replace(/^#{1,6}\s+/, '');
      state.lines[idx] = level === 0 ? stripped : `${'#'.repeat(level)} ${stripped}`;
      scheduleSave();
      focusLine(idx, state.lines[idx].length);
      return;
    }
    if (kind === 'task') { toggleTaskAtLine(idx); return; }
    if (kind === 'bullet') {
      state.lines[idx] = raw.startsWith('- ') ? raw.slice(2) : `- ${raw.replace(/^(\d+[.)]\s+|>\s+|-\s+\[[ xX]\]\s+)/, '')}`;
      scheduleSave(); focusLine(idx, state.lines[idx].length); return;
    }
    if (kind === 'ordered') {
      state.lines[idx] = /^\d+\.\s+/.test(raw) ? raw.replace(/^\d+\.\s+/, '') : `1. ${raw.replace(/^([-*+]\s+|>\s+)/, '')}`;
      scheduleSave(); focusLine(idx, state.lines[idx].length); return;
    }
    if (kind === 'quote') {
      state.lines[idx] = raw.startsWith('> ') ? raw.slice(2) : `> ${raw}`;
      scheduleSave(); focusLine(idx, state.lines[idx].length); return;
    }
    if (kind === 'callout') {
      state.lines.splice(idx + 1, 0, '> [!NOTE] Note', '> Write callout details here');
      commitAndRender(-1); return;
    }
    if (kind === 'codeblock') {
      state.lines.splice(idx + 1, 0, '```', '', '```');
      scheduleSave(); focusLine(idx + 2, 0); return;
    }
    if (kind === 'table') {
      state.lines.splice(idx + 1, 0, '| Column 1 | Column 2 |', '| --- | --- |', '| Value 1 | Value 2 |');
      commitAndRender(-1); return;
    }
    if (kind === 'hr') {
      state.lines.splice(idx + 1, 0, '---', '');
      commitAndRender(idx + 2); return;
    }
  }

  // ===== AUTOCOMPLETE ([[Wiki-Links]] & #tags) =====
  function updateAutocomplete(el, lineIdx, fullCol) {
    const line = state.lines[lineIdx] || '';
    const before = line.slice(0, fullCol);

    const wikiM = before.match(/\[\[([^\]|\[]*)$/);
    if (wikiM) {
      const q = wikiM[1].toLowerCase();
      const items = state.noteTitles
        .filter(t => t && t.toLowerCase().includes(q))
        .slice(0, 8);
      if (items.length > 0) {
        state.acState = { kind: 'wiki', lineIdx, startCol: fullCol - wikiM[0].length, endCol: fullCol, items, selectedIdx: 0 };
        positionAutocomplete(el);
        renderAutocompleteMenu();
        return;
      }
    }

    const tagM = before.match(/(?:^|\s)#([A-Za-z0-9_\-/]*)$/);
    if (tagM) {
      const q = tagM[1].toLowerCase();
      const items = state.tags
        .filter(t => t && t.toLowerCase().includes(q))
        .slice(0, 8);
      if (items.length > 0) {
        const hashLen = tagM[1].length + 1;
        state.acState = { kind: 'tag', lineIdx, startCol: fullCol - hashLen, endCol: fullCol, items, selectedIdx: 0 };
        positionAutocomplete(el);
        renderAutocompleteMenu();
        return;
      }
    }

    hideAutocomplete();
  }

  function positionAutocomplete(el) {
    let rect = el.getBoundingClientRect();
    const sel = window.getSelection();
    if (sel && sel.rangeCount > 0) {
      const r = sel.getRangeAt(0).getBoundingClientRect();
      if (r.height > 0) rect = r;
    }
    acEl.style.left = `${Math.max(12, Math.min(rect.left, window.innerWidth - 260))}px`;
    acEl.style.top = `${Math.min(rect.bottom + 6, window.innerHeight - 250)}px`;
  }

  function renderAutocompleteMenu() {
    if (!state.acState || state.acState.items.length === 0) { hideAutocomplete(); return; }
    acEl.innerHTML = '';
    const isTag = state.acState.kind === 'tag';
    state.acState.items.forEach((item, idx) => {
      const row = document.createElement('div');
      row.className = 'ac-item' + (idx === state.acState.selectedIdx ? ' active' : '');
      row.innerHTML = `<span class="ac-badge">${isTag ? '#' : '↗'}</span><span>${escapeHtml(item)}</span>`;
      row.addEventListener('mousedown', (e) => {
        e.preventDefault();
        acceptAutocomplete(idx);
      });
      acEl.appendChild(row);
    });
    acEl.classList.add('visible');
  }

  function acceptAutocomplete(idx) {
    if (!state.acState) return;
    const { kind, lineIdx, startCol, endCol, items } = state.acState;
    const chosen = items[idx];
    if (!chosen) return;
    pushUndo();
    const line = state.lines[lineIdx] || '';
    const insertion = kind === 'wiki' ? `[[${chosen}]]` : `#${chosen} `;
    state.lines[lineIdx] = line.slice(0, startCol) + insertion + line.slice(endCol);
    hideAutocomplete();
    scheduleSave();
    focusLine(lineIdx, startCol + insertion.length);
  }

  function hideAutocomplete() {
    state.acState = null;
    acEl.classList.remove('visible');
  }

  // ===== UNDO / REDO & SAVING =====
  function pushUndo() {
    const now = Date.now();
    const snap = state.lines.join('\n');
    if (state.undoStack.length > 0 && state.undoStack[state.undoStack.length - 1] === snap) return;
    if (now - state.lastUndoAt < 450 && state.undoStack.length > 0) return;
    state.undoStack.push(snap);
    if (state.undoStack.length > 100) state.undoStack.shift();
    state.redoStack = [];
    state.lastUndoAt = now;
  }

  function performUndo() {
    if (state.undoStack.length === 0) return;
    state.redoStack.push(state.lines.join('\n'));
    state.lines = state.undoStack.pop().split('\n');
    commitAndRender(-1);
  }

  function performRedo() {
    if (state.redoStack.length === 0) return;
    state.undoStack.push(state.lines.join('\n'));
    state.lines = state.redoStack.pop().split('\n');
    commitAndRender(-1);
  }

  function commitAndRender(nextFocusLine) {
    scheduleSave();
    state.activeLine = nextFocusLine;
    renderDocument(nextFocusLine);
  }

  function scheduleSave() {
    state.isDirty = true;
    if (state.saveTimer) clearTimeout(state.saveTimer);
    state.saveTimer = setTimeout(() => {
      state.saveTimer = null;
      if (state.noteId && state.isDirty) {
        state.isDirty = false;
        postSwift({ type: 'bodyChanged', noteId: state.noteId, body: state.lines.join('\n') });
      }
    }, 180);
  }

  // Clicking blank area below last line focuses last line cleanly
  document.getElementById('canvas').addEventListener('click', (e) => {
    if (e.target === document.getElementById('canvas') || e.target === docEl) {
      if (state.readOnly) return;
      focusLine(state.lines.length - 1, state.lines[state.lines.length - 1].length);
    }
  });

  // ===== SWIFT -> JS BRIDGE API =====
  window.engram = {
    setTheme(vars) {
      const root = document.documentElement;
      for (const [k, v] of Object.entries(vars)) {
        root.style.setProperty(k, v);
      }
    },

    setSettings(opts) {
      if (opts.markupMode) state.markupMode = opts.markupMode;
      if (typeof opts.autoSortTodos === 'boolean') state.autoSortTodos = opts.autoSortTodos;
      renderDocument(state.activeLine);
    },

    setCompletions(titles, tags) {
      state.noteTitles = titles || [];
      state.tags = tags || [];
    },

    loadNote(payload) {
      if (state.saveTimer) { clearTimeout(state.saveTimer); state.saveTimer = null; }
      state.noteId = payload.id;
      state.lines = (payload.body || '').replace(/\r\n/g, '\n').split('\n');
      if (state.lines.length === 0) state.lines = [''];
      state.readOnly = !!payload.readOnly;
      state.isDirty = false;
      state.images = payload.images || {};
      state.foldedHeadings.clear();
      state.undoStack = [];
      state.redoStack = [];
      hideAutocomplete();
      window.scrollTo(0, 0);
      if (payload.focusEditor && !state.readOnly) {
        const fm = parseFrontMatter(state.lines);
        const target = fm ? Math.min(fm.end + 1, state.lines.length - 1) : 0;
        state.activeLine = target;
        renderDocument(target, state.lines[target].length);
      } else {
        state.activeLine = -1;
        renderDocument(-1);
      }
    },

    clearDocument() {
      if (state.saveTimer) { clearTimeout(state.saveTimer); state.saveTimer = null; }
      state.noteId = null;
      state.lines = [''];
      state.readOnly = true;
      state.isDirty = false;
      state.images = {};
      state.foldedHeadings.clear();
      state.undoStack = [];
      state.redoStack = [];
      state.activeLine = -1;
      hideAutocomplete();
      propsBarEl.innerHTML = '';
      propsBarEl.classList.remove('visible');
      docEl.innerHTML = '';
    },

    applyFormat(cmd) {
      if (state.readOnly) return;
      const activeEl = docEl.querySelector('.editing');
      const idx = state.activeLine >= 0 ? state.activeLine : 0;
      const task = parseTaskLine(state.lines[idx] || '');
      const taskPrefix = task ? `${task.indent}${task.bullet} [${task.checked ? 'x' : ' '}] ` : null;

      const inlineMap = {
        bold: ['**', '**'],
        italic: ['*', '*'],
        underline: ['~', '~'],
        strike: ['~~', '~~'],
        code: ['`', '`'],
        'hl-yellow': ['==', '=='],
        'hl-green': ['=={green}', '=='],
        'hl-blue': ['=={blue}', '=='],
        'hl-pink': ['=={pink}', '=='],
        'hl-violet': ['=={violet}', '=='],
        link: ['[', '](https://)'],
        wiki: ['[[', ']]']
      };
      if (inlineMap[cmd]) {
        const [o, c] = inlineMap[cmd];
        if (activeEl) {
          wrapSelection(activeEl, idx, taskPrefix, o, c);
        } else {
          pushUndo();
          state.lines[idx] = (state.lines[idx] || '') + o + c;
          scheduleSave();
          focusLine(idx, state.lines[idx].length - c.length);
        }
        return;
      }
      if (cmd === 'add-property') {
        addPropertyPrompt();
        return;
      }
      applyBlockFormat(cmd, idx);
    },

    scrollToLine(lineIndex) {
      state.foldedHeadings.clear();
      renderDocument(-1);
      const el = docEl.querySelector(`[data-line="${lineIndex}"]`);
      if (el) {
        el.scrollIntoView({ behavior: 'smooth', block: 'center' });
      }
    },

    flushNow() {
      if (state.saveTimer) {
        clearTimeout(state.saveTimer);
        state.saveTimer = null;
      }
      if (state.noteId && state.isDirty) {
        state.isDirty = false;
        postSwift({ type: 'bodyChanged', noteId: state.noteId, body: state.lines.join('\n') });
      }
    }
  };

  postSwift({ type: 'ready' });
})();
</script>
</body>
</html>
"""#
}
