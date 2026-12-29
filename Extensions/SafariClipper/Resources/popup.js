(() => {
  "use strict";

  const extAPI = typeof browser !== "undefined" ? browser : chrome;
  const NATIVE_APP_ID = "com.zfleeman.engram";

  const titleInput = document.getElementById("title-input");
  const tagsInput = document.getElementById("tags-input");
  const bodyInput = document.getElementById("body-input");
  const saveBtn = document.getElementById("save-btn");
  const statusEl = document.getElementById("status");
  const selectionBtn = document.getElementById("selection-btn");
  const modeButtons = Array.from(document.querySelectorAll(".mode-btn"));

  let extracted = {
    title: "",
    url: "",
    hasSelection: false,
    articleMarkdown: "",
    selectionMarkdown: "",
    bookmarkMarkdown: "",
  };
  let activeMode = "article";

  function setStatus(message, isError = false) {
    statusEl.textContent = message;
    statusEl.classList.toggle("error", isError);
  }

  function applyMode(mode) {
    activeMode = mode;
    for (const btn of modeButtons) {
      btn.classList.toggle("active", btn.dataset.mode === mode);
    }
    if (mode === "selection" && extracted.selectionMarkdown) {
      bodyInput.value = extracted.selectionMarkdown;
    } else if (mode === "bookmark") {
      bodyInput.value = extracted.bookmarkMarkdown;
    } else {
      bodyInput.value = extracted.articleMarkdown;
    }
  }

  async function extractActiveTab() {
    setStatus("Reading page…");
    try {
      const tabs = await extAPI.tabs.query({ active: true, currentWindow: true });
      const tab = tabs?.[0];
      if (!tab?.id) {
        setStatus("No active tab found.", true);
        return;
      }

      let clip = null;
      try {
        clip = await extAPI.tabs.sendMessage(tab.id, { type: "engram:extract" });
      } catch {
        // Fallback: inject content.js dynamically on tabs opened prior to enabling extension
        if (extAPI.scripting?.executeScript) {
          await extAPI.scripting.executeScript({
            target: { tabId: tab.id },
            files: ["content.js"],
          });
          clip = await extAPI.tabs.sendMessage(tab.id, { type: "engram:extract" });
        }
      }

      if (!clip) {
        const fallbackTitle = tab.title || "Web Clip";
        const fallbackURL = tab.url || "";
        clip = {
          title: fallbackTitle,
          url: fallbackURL,
          hasSelection: false,
          articleMarkdown: fallbackURL ? `Source: [${fallbackTitle}](${fallbackURL})` : "",
          selectionMarkdown: "",
          bookmarkMarkdown: fallbackURL ? `Source: [${fallbackTitle}](${fallbackURL})` : "",
        };
      }

      extracted = clip;
      titleInput.value = clip.title || "";
      selectionBtn.disabled = !clip.hasSelection;
      applyMode(clip.hasSelection ? "selection" : "article");
      setStatus("");
    } catch (err) {
      setStatus(err?.message || "Could not read this page.", true);
    }
  }

  function parseTags(raw) {
    return raw
      .split(",")
      .map((t) => t.replace(/^[#\s]+|[#\s]+$/g, ""))
      .filter((t) => t.length > 0);
  }

  function buildEngramCreateURL(title, text, tags) {
    const params = new URLSearchParams();
    if (title) params.set("title", title);
    if (text) params.set("text", text);
    if (tags.length > 0) params.set("tags", tags.join(","));
    return `engram://create?${params.toString()}`;
  }

  async function saveClip() {
    const title = titleInput.value.trim();
    const text = bodyInput.value.trim();
    const tags = parseTags(tagsInput.value);

    if (!title && !text) {
      setStatus("Nothing to save.", true);
      return;
    }

    saveBtn.disabled = true;
    setStatus("Sending to Engram…");

    const payload = {
      action: "clip",
      title,
      text,
      url: extracted.url || "",
      tags,
    };

    try {
      if (extAPI.runtime?.sendNativeMessage) {
        const reply = await extAPI.runtime.sendNativeMessage(NATIVE_APP_ID, payload);
        if (reply && reply.ok) {
          setStatus("Saved to Engram.");
          window.setTimeout(() => window.close(), 550);
          return;
        }
        throw new Error(reply?.error || "Engram did not confirm the clip.");
      }

      // Direct URL-scheme fallback when native messaging is unavailable
      const fallbackURL = buildEngramCreateURL(title, text, tags);
      await extAPI.tabs.create({ url: fallbackURL });
      setStatus("Opened in Engram.");
      window.setTimeout(() => window.close(), 450);
    } catch (err) {
      setStatus(err?.message || "Could not reach Engram.", true);
      saveBtn.disabled = false;
    }
  }

  for (const btn of modeButtons) {
    btn.addEventListener("click", () => {
      if (!btn.disabled) applyMode(btn.dataset.mode);
    });
  }

  saveBtn.addEventListener("click", saveClip);
  document.addEventListener("keydown", (event) => {
    if ((event.metaKey || event.ctrlKey) && event.key === "Enter") {
      event.preventDefault();
      saveClip();
    }
  });

  extractActiveTab();
})();
