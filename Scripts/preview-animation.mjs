#!/usr/bin/env node
/**
 * Zero-dependency local browser preview server for workin' on it animation packages.
 * Usage: node Scripts/preview-animation.mjs <path-to-animation-folder> [--port 4173]
 */

import fs from "node:fs";
import http from "node:http";
import path from "node:path";

const VALID_ID = /^[a-z0-9]+([.-][a-z0-9]+)*$/;
const MIME_TYPES = {
  ".html": "text/html; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".js": "application/javascript; charset=utf-8",
  ".mjs": "application/javascript; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".svg": "image/svg+xml",
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".webp": "image/webp",
  ".gif": "image/gif",
  ".woff2": "font/woff2",
  ".woff": "font/woff",
  ".ttf": "font/ttf",
  ".mp4": "video/mp4",
  ".webm": "video/webm",
};

const CSP = [
  "default-src 'none'",
  "script-src 'unsafe-inline' 'self'",
  "style-src 'unsafe-inline' 'self'",
  "img-src 'self' data: blob:",
  "font-src 'self' data:",
  "media-src 'self' data: blob:",
  "worker-src blob:",
  "base-uri 'none'",
  "form-action 'none'",
].join("; ");

function parseArgs(argv) {
  let dir = null;
  let port = 4173;
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === "--port" || arg === "-p") {
      port = Number(argv[++i]);
    } else if (!arg.startsWith("-")) {
      dir = arg;
    }
  }
  if (!dir) {
    console.error("Usage: node Scripts/preview-animation.mjs <animation-folder> [--port 4173]");
    process.exit(1);
  }
  return { dir: path.resolve(dir), port };
}

function validatePackage(rootDir) {
  const stat = fs.lstatSync(rootDir);
  if (!stat.isDirectory() || stat.isSymbolicLink()) {
    throw new Error("Target path must be a regular directory (not a symlink).");
  }
  const stack = [rootDir];
  while (stack.length > 0) {
    const current = stack.pop();
    for (const entry of fs.readdirSync(current, { withFileTypes: true })) {
      const full = path.join(current, entry.name);
      const lstat = fs.lstatSync(full);
      if (lstat.isSymbolicLink()) {
        throw new Error(`Symlinks are not allowed inside animation packages: ${path.relative(rootDir, full)}`);
      }
      if (lstat.isDirectory()) {
        stack.push(full);
      } else if (!lstat.isFile()) {
        throw new Error(`Unsupported file type: ${path.relative(rootDir, full)}`);
      }
    }
  }

  const manifestPath = path.join(rootDir, "manifest.json");
  if (!fs.existsSync(manifestPath)) throw new Error("Missing manifest.json");
  const manifest = JSON.parse(fs.readFileSync(manifestPath, "utf8"));
  if (manifest.formatVersion !== 1) throw new Error("manifest.formatVersion must be 1");
  if (typeof manifest.id !== "string" || manifest.id.length > 100 || !VALID_ID.test(manifest.id)) {
    throw new Error(`Invalid manifest.id: ${manifest.id}`);
  }
  if (typeof manifest.name !== "string" || !manifest.name.trim() || /\r|\n/.test(manifest.name)) {
    throw new Error("manifest.name must be a non-empty single-line string");
  }
  if (!fs.existsSync(path.join(rootDir, "index.html"))) {
    throw new Error("Missing index.html");
  }
  return manifest;
}

function makeDevBridgeScript(defaultScenario) {
  return `(() => {
  "use strict";
  if (Object.prototype.hasOwnProperty.call(window, "workinOnIt")) return;

  const params = new URLSearchParams(window.location.search);
  const displayPreset = params.get("displayPreset") || "three";
  const requestedScreen = Number(params.get("screenIndex") || "0");
  const requestedHero = Number(params.get("heroIndex") || "0");
  const customHeadline = (params.get("headline") || "").trim();
  const initialScenario = params.get("scenario") || ${JSON.stringify(defaultScenario || "working-multi")};

  function buildTopology(preset, heroIdx) {
    const raw = preset === "single"
      ? [{ id: "display-1", x: 0, y: 0, width: 1440, height: 900, scale: 2 }]
      : preset === "dual"
        ? [
            { id: "display-1", x: 0, y: 0, width: 1440, height: 900, scale: 2 },
            { id: "display-2", x: 1440, y: 0, width: 2560, height: 1440, scale: 2 }
          ]
        : [
            { id: "display-1", x: 0, y: 360, width: 1440, height: 900, scale: 2 },
            { id: "display-2", x: 1440, y: 0, width: 2560, height: 1440, scale: 2 },
            { id: "display-3", x: 4000, y: 0, width: 1120, height: 1440, scale: 2 }
          ];
    const maxW = Math.max(...raw.map((r) => r.x + r.width));
    const maxH = Math.max(...raw.map((r) => r.y + r.height));
    const safeHero = Math.max(0, Math.min(heroIdx, raw.length - 1));
    const items = raw.map((r, index) => ({
      id: r.id,
      index,
      isPrimary: index === 0,
      isHeroDisplay: index === safeHero,
      x: r.x,
      y: r.y,
      width: r.width,
      height: r.height,
      scale: r.scale,
      pixelWidth: Math.round(r.width * r.scale),
      pixelHeight: Math.round(r.height * r.scale),
      aspectRatio: r.width / r.height,
      orientation: r.width >= r.height ? "landscape" : "portrait",
      normalizedBounds: {
        x: r.x / maxW,
        y: r.y / maxH,
        width: r.width / maxW,
        height: r.height / maxH
      }
    }));
    return { count: items.length, primaryIndex: 0, heroIndex: safeHero, bounds: { width: maxW, height: maxH }, items };
  }

  function deepFreeze(value) {
    if (value === null || typeof value !== "object") return value;
    if (Object.isFrozen(value)) return value;
    for (const key of Object.getOwnPropertyNames(value)) deepFreeze(value[key]);
    return Object.freeze(value);
  }

  function makeScenario(name, revision) {
    const now = new Date().toISOString();
    const baseSources = {
      hasConfiguredSource: name !== "no-source",
      items: name === "no-source" ? [] : [
        { tool: "claude", displayName: "Claude Code", status: "passive_only", mode: "passive" },
        { tool: "codex", displayName: "Codex", status: "passive_only", mode: "passive" },
        { tool: "antigravity", displayName: "Antigravity", status: "passive_only", mode: "passive" }
      ]
    };

    const presets = {
      "no-source": {
        overallState: "no_source", needsAttention: false, intensity: 0, activeCount: 0,
        counts: { working: 0, waiting: 0, completed: 0, error: 0, idle: 0 }, activeTools: [], sessions: []
      },
      "idle": {
        overallState: "idle", needsAttention: false, intensity: 0, activeCount: 0,
        counts: { working: 0, waiting: 0, completed: 0, error: 0, idle: 0 }, activeTools: [], sessions: []
      },
      "working-single": {
        overallState: "working", needsAttention: false, intensity: 0.45, activeCount: 1,
        counts: { working: 1, waiting: 0, completed: 0, error: 0, idle: 0 }, activeTools: ["claude"],
        sessions: [
          {
            id: "s_11aa22bb33cc", tool: "claude", surface: "cli", displayName: "Claude Code",
            state: "working", activity: "tool_use", toolCategory: "edit", projectLabel: null,
            subagentCount: 1, startedAt: now, stateChangedAt: now, updatedAt: now, expiresAt: null, signalOrigin: "passive"
          }
        ]
      },
      "working-multi": {
        overallState: "working", needsAttention: false, intensity: 0.9, activeCount: 3,
        counts: { working: 3, waiting: 0, completed: 0, error: 0, idle: 0 },
        activeTools: ["antigravity", "claude", "codex"],
        sessions: [
          {
            id: "s_11aa22bb33cc", tool: "claude", surface: "cli", displayName: "Claude Code",
            state: "working", activity: "tool_use", toolCategory: "edit", projectLabel: null,
            subagentCount: 2, startedAt: now, stateChangedAt: now, updatedAt: now, expiresAt: null, signalOrigin: "passive"
          },
          {
            id: "s_44dd55ee66ff", tool: "codex", surface: "desktop", displayName: "Codex",
            state: "working", activity: "tool_use", toolCategory: "shell", projectLabel: null,
            subagentCount: 0, startedAt: now, stateChangedAt: now, updatedAt: now, expiresAt: null, signalOrigin: "passive"
          },
          {
            id: "s_77aa88bb99cc", tool: "antigravity", surface: "cli", displayName: "Antigravity",
            state: "working", activity: "thinking", toolCategory: null, projectLabel: null,
            subagentCount: 1, startedAt: now, stateChangedAt: now, updatedAt: now, expiresAt: null, signalOrigin: "passive"
          }
        ]
      },
      "waiting": {
        overallState: "waiting", needsAttention: true, intensity: 0.6, activeCount: 2,
        counts: { working: 1, waiting: 1, completed: 0, error: 0, idle: 0 },
        activeTools: ["claude", "codex"],
        sessions: [
          {
            id: "s_44dd55ee66ff", tool: "codex", surface: "desktop", displayName: "Codex",
            state: "waiting", activity: "waiting_input", toolCategory: "other", projectLabel: null,
            subagentCount: 0, startedAt: now, stateChangedAt: now, updatedAt: now, expiresAt: null, signalOrigin: "passive"
          },
          {
            id: "s_11aa22bb33cc", tool: "claude", surface: "cli", displayName: "Claude Code",
            state: "working", activity: "tool_use", toolCategory: "edit", projectLabel: null,
            subagentCount: 0, startedAt: now, stateChangedAt: now, updatedAt: now, expiresAt: null, signalOrigin: "passive"
          }
        ]
      },
      "completed": {
        overallState: "completed", needsAttention: false, intensity: 0.1, activeCount: 0,
        counts: { working: 0, waiting: 0, completed: 2, error: 0, idle: 0 }, activeTools: [],
        sessions: [
          {
            id: "s_11aa22bb33cc", tool: "claude", surface: "cli", displayName: "Claude Code",
            state: "completed", activity: "turn_completed", toolCategory: null, projectLabel: null,
            subagentCount: 0, startedAt: now, stateChangedAt: now, updatedAt: now, expiresAt: null, signalOrigin: "passive"
          },
          {
            id: "s_44dd55ee66ff", tool: "codex", surface: "desktop", displayName: "Codex",
            state: "completed", activity: "turn_completed", toolCategory: null, projectLabel: null,
            subagentCount: 0, startedAt: now, stateChangedAt: now, updatedAt: now, expiresAt: null, signalOrigin: "passive"
          }
        ]
      },
      "error": {
        overallState: "error", needsAttention: true, intensity: 0.35, activeCount: 0,
        counts: { working: 0, waiting: 0, completed: 0, error: 1, idle: 0 }, activeTools: [],
        sessions: [
          {
            id: "s_44dd55ee66ff", tool: "codex", surface: "cli", displayName: "Codex",
            state: "error", activity: "failed", toolCategory: "shell", projectLabel: null,
            subagentCount: 0, startedAt: now, stateChangedAt: now, updatedAt: now, expiresAt: null, signalOrigin: "passive"
          }
        ]
      }
    };

    const chosen = presets[name] || presets["working-multi"];
    return deepFreeze({
      schemaVersion: 1,
      revision,
      updatedAt: now,
      privacyLevel: "strict",
      summary: {
        overallState: chosen.overallState,
        needsAttention: chosen.needsAttention,
        intensity: chosen.intensity,
        activeCount: chosen.activeCount,
        counts: chosen.counts,
        activeTools: chosen.activeTools
      },
      sources: baseSources,
      sessions: chosen.sessions
    });
  }

  const topology = deepFreeze(buildTopology(displayPreset, requestedHero));
  const safeIndex = Math.max(0, Math.min(requestedScreen, topology.items.length - 1));
  const screenInfo = topology.items[safeIndex];
  const defaultHeadline = "My agents are still workin’ on it.";
  const preferencesInfo = deepFreeze({
    headlineText: customHeadline || defaultHeadline,
    defaultHeadline,
    isCustomHeadline: Boolean(customHeadline)
  });

  let revision = 1;
  let currentStatus = makeScenario(initialScenario, revision);
  const listeners = new Set();

  function publish(snapshot) {
    currentStatus = deepFreeze(snapshot);
    for (const fn of Array.from(listeners)) {
      try { fn(currentStatus); } catch (_) {}
    }
    window.dispatchEvent(new CustomEvent("workinonit:status", { detail: currentStatus }));
  }

  const api = Object.freeze({
    version: 1,
    hostVersion: "preview",
    isDevPreview: true,
    screen: screenInfo,
    displays: topology,
    preferences: preferencesInfo,
    getStatus() { return currentStatus; },
    subscribe(listener, options) {
      if (typeof listener !== "function") throw new TypeError("subscribe expects a function");
      listeners.add(listener);
      if (!options || options.immediate !== false) {
        try { listener(currentStatus); } catch (_) {}
      }
      let active = true;
      return () => { if (active) { active = false; listeners.delete(listener); } };
    }
  });

  Object.defineProperty(window, "workinOnIt", {
    value: api, writable: false, configurable: false, enumerable: true
  });

  window.__workinOnItDev = {
    setScenario(name) { publish(makeScenario(name, ++revision)); },
    pushSnapshot(snapshot) { publish({ ...snapshot, revision: ++revision }); }
  };

  window.addEventListener("DOMContentLoaded", () => {
    const host = document.createElement("div");
    host.style.cssText = "position:fixed;top:12px;right:12px;z-index:2147483647;";
    const shadow = host.attachShadow({ mode: "open" });
    const panel = document.createElement("div");
    panel.style.cssText = "background:rgba(12,16,24,.92);color:#e5eef7;border:1px solid rgba(255,255,255,.16);border-radius:10px;padding:10px 12px;font:12px/1.4 -apple-system,BlinkMacSystemFont,sans-serif;width:250px;box-shadow:0 12px 32px rgba(0,0,0,.45);";

    const scenarios = ["no-source", "idle", "working-single", "working-multi", "waiting", "completed", "error"];
    panel.innerHTML = \`
      <div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:8px;">
        <strong>workin’ on it · Dev Preview</strong>
        <span style="opacity:.6">Ctrl+Shift+D</span>
      </div>
      <div style="margin-bottom:8px;opacity:.78;">
        Display \${screenInfo.index + 1}/\${topology.count} (\${screenInfo.isPrimary ? "Primary" : "Secondary"}) · \${screenInfo.width}×\${screenInfo.height} @\${screenInfo.scale}x
      </div>
      <label style="display:block;margin-bottom:6px;">Scenario
        <select id="sc" style="width:100%;margin-top:3px;background:#1a2232;color:#fff;border:1px solid #334155;border-radius:6px;padding:4px;">
          \${scenarios.map((s) => \`<option value="\${s}" \${s === initialScenario ? "selected" : ""}>\${s}</option>\`).join("")}
        </select>
      </label>
      <div style="display:flex;gap:6px;margin-bottom:8px;">
        <select id="dp" style="flex:1;background:#1a2232;color:#fff;border:1px solid #334155;border-radius:6px;padding:4px;">
          <option value="single" \${displayPreset === "single" ? "selected" : ""}>1 Display</option>
          <option value="dual" \${displayPreset === "dual" ? "selected" : ""}>2 Displays</option>
          <option value="three" \${displayPreset === "three" ? "selected" : ""}>3 Displays</option>
        </select>
        <select id="si" style="width:86px;background:#1a2232;color:#fff;border:1px solid #334155;border-radius:6px;padding:4px;">
          \${topology.items.map((d) => \`<option value="\${d.index}" \${d.index === safeIndex ? "selected" : ""}>Screen \${d.index + 1}</option>\`).join("")}
        </select>
      </div>
      <button id="loop" style="width:100%;background:#2563eb;color:#fff;border:none;border-radius:6px;padding:5px 8px;cursor:pointer;">Play Loop</button>
    \`;

    shadow.appendChild(panel);
    document.body.appendChild(host);

    const sc = shadow.getElementById("sc");
    const dp = shadow.getElementById("dp");
    const si = shadow.getElementById("si");
    const loopBtn = shadow.getElementById("loop");
    let timer = null;

    sc.addEventListener("change", () => window.__workinOnItDev.setScenario(sc.value));
    function reloadDisplays() {
      const next = new URL(window.location.href);
      next.searchParams.set("displayPreset", dp.value);
      next.searchParams.set("screenIndex", si.value);
      next.searchParams.set("scenario", sc.value);
      window.location.href = next.toString();
    }
    dp.addEventListener("change", () => { si.value = "0"; reloadDisplays(); });
    si.addEventListener("change", reloadDisplays);

    loopBtn.addEventListener("click", () => {
      if (timer) {
        clearInterval(timer);
        timer = null;
        loopBtn.textContent = "Play Loop";
        return;
      }
      const seq = ["idle", "working-single", "working-multi", "waiting", "completed", "error"];
      let idx = 0;
      loopBtn.textContent = "Stop Loop";
      timer = setInterval(() => {
        const name = seq[idx++ % seq.length];
        sc.value = name;
        window.__workinOnItDev.setScenario(name);
      }, 2500);
    });

    window.addEventListener("keydown", (e) => {
      if (e.ctrlKey && e.shiftKey && e.key.toLowerCase() === "d") {
        host.style.display = host.style.display === "none" ? "block" : "none";
      }
    });
  });
})();`;
}

const { dir, port } = parseArgs(process.argv.slice(2));
const manifest = validatePackage(dir);
const bridgeScript = makeDevBridgeScript(manifest.previewDefaults?.scenario);

const server = http.createServer((req, res) => {
  const url = new URL(req.url || "/", `http://127.0.0.1:${port}`);
  if (url.pathname === "/__workinonit/dev-bridge.js") {
    res.writeHead(200, { "Content-Type": "application/javascript; charset=utf-8" });
    res.end(bridgeScript);
    return;
  }

  const rel = url.pathname === "/" ? "/index.html" : decodeURIComponent(url.pathname);
  const resolved = path.resolve(dir, "." + rel);
  if (!resolved.startsWith(dir + path.sep) || !fs.existsSync(resolved) || !fs.statSync(resolved).isFile()) {
    res.writeHead(404, { "Content-Type": "text/plain; charset=utf-8" });
    res.end("Not found");
    return;
  }

  const ext = path.extname(resolved).toLowerCase();
  const mime = MIME_TYPES[ext] || "application/octet-stream";

  if (resolved === path.join(dir, "index.html")) {
    let html = fs.readFileSync(resolved, "utf8");
    const injectTag = '<script src="/__workinonit/dev-bridge.js"></script>';
    html = /<head[^>]*>/i.test(html)
      ? html.replace(/<head[^>]*>/i, (m) => `${m}\n  ${injectTag}`)
      : `${injectTag}\n${html}`;
    res.writeHead(200, { "Content-Type": mime, "Content-Security-Policy": CSP });
    res.end(html);
    return;
  }

  res.writeHead(200, { "Content-Type": mime, "Content-Security-Policy": CSP });
  fs.createReadStream(resolved).pipe(res);
});

server.listen(port, "127.0.0.1", () => {
  console.log(`Previewing "${manifest.name}" (${manifest.id})`);
  console.log(`URL: http://127.0.0.1:${port}/`);
  console.log("Press Ctrl+Shift+D in the browser to toggle the Dev Preview panel.");
});
