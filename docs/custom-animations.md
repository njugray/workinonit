# Custom Animations

**workin’ on it** supports installing multiple local animation packages. Open **Settings…** from the menu bar and select your active animation from the **Animation** dropdown. Your choice persists across restarts and renders across every connected display.

## Creating and Installing a Package

1. Copy the built-in [orbits](../Resources/BuiltInAnimations/orbits) folder, or create a new folder containing `manifest.json` and `index.html`.
2. Give your animation a display `name` and a unique `id` in `manifest.json`.
   - `id` must contain only lowercase ASCII letters (`a-z`), digits (`0-9`), dots (`.`), and hyphens (`-`), starting and ending with a letter or digit, up to 100 characters.
   - `name` must be a non-empty single-line string.
   - `formatVersion` must be `1`.
   - Optional metadata fields: `apiVersion` (default `1`), `supportsStatus` (`boolean`), `supportsMultiDisplay` (`boolean`), `description`, and `previewDefaults.scenario`.
   - The built-in Orbits animation reserves `app.saver.orbits`.
3. Build your fullscreen looping animation in `index.html` using relative paths for any bundled CSS, JavaScript, fonts, or images.
4. Open **Settings… → Install…** from the menu bar and select the animation folder. Once installed, it becomes active immediately.

```json
{
  "formatVersion": 1,
  "id": "my-saver.night-sky",
  "name": "Night Sky",
  "apiVersion": 1,
  "supportsStatus": true,
  "supportsMultiDisplay": true,
  "description": "Starfield that brightens as agents work across displays.",
  "previewDefaults": {
    "scenario": "working-multi"
  }
}
```

Installed packages are copied into `~/Library/Application Support/workinonit/animations/<id>`. To update an existing animation, install the updated folder with the same `id` and confirm **Replace**.

## Live Status & Multi-Display API (`window.workinOnIt`)

The host injects a read-only, deeply frozen `window.workinOnIt` object **before your `<script>` tags run** (at document start). Older animations that ignore `window.workinOnIt` continue to work with zero changes.

### Display Geometry (`screen` and `displays`)

All display coordinates are normalized by the host into a unified **Web top-left virtual desktop coordinate space** (`(0, 0)` at top-left, `+Y` downward) in logical points (`pt`), making multi-monitor canvas alignment effortless:

- `window.workinOnIt.screen`: Geometry of the display rendering this window (`id`, `index`, `isPrimary`, `x`, `y`, `width`, `height`, `scale`, `pixelWidth`, `pixelHeight`, `aspectRatio`, `orientation`: `"landscape" | "portrait"`, `normalizedBounds`: `{ x, y, width, height }` in `0..1`).
- `window.workinOnIt.displays`: Full multi-display topology (`count`, `primaryIndex`, `bounds`: `{ width, height }`, `items`: array of all display geometries).

```js
const { screen, displays } = window.workinOnIt;

// Example: draw across all connected monitors in one unified coordinate space
ctx.save();
ctx.translate(-screen.x, -screen.y);
drawContinuousWave(ctx, displays.bounds.width, displays.bounds.height);
ctx.restore();
```

### Live Agent Status (`getStatus()` / `subscribe()`)

- `window.workinOnIt.getStatus()` synchronously returns the latest frozen `AgentStatusSnapshot`.
- `window.workinOnIt.subscribe(listener, { immediate: true })` subscribes to live updates and returns an `unsubscribe()` function.
- A standard `workinonit:status` `CustomEvent` is also dispatched on `window` with `event.detail` set to the snapshot.

Key snapshot fields (`schemaVersion: 1`):
- `summary.overallState`: `"no_source" | "idle" | "completed" | "working" | "waiting" | "error"`
- `summary.needsAttention`: `boolean`
- `summary.intensity`: `0.0` to `1.0`
- `summary.counts`: `{ working, waiting, completed, error, idle }`
- `sessions`: Array of active/recent sessions (`id`, `tool`, `surface`, `displayName`, `state`, `activity`, `toolCategory`, `projectLabel`, `subagentCount`, `startedAt`, `stateChangedAt`, `updatedAt`, `expiresAt`, `signalOrigin`).

## Previewing in a Browser (No Xcode Required)

Use the zero-dependency Node 22 preview server to test your animation against simulated agent states and 1/2/3-display topologies directly in Safari or Chrome:

```bash
node Scripts/preview-animation.mjs ./Resources/BuiltInAnimations/orbits
```

The preview server validates `manifest.json` and rejects symlinks using the same rules as the macOS app, enforces an equivalent strict CSP, and provides a floating preview controller (`Ctrl+Shift+D`).

## Package Sandbox & Responsibilities

- **Layout**: Use responsive relative units (`vmin`, `%`, `svh`) or `window.workinOnIt.screen` / `displays` so your animation adapts cleanly from laptop panels to ultrawide and portrait monitors.
- **Local-only assets**: Bundle all fonts, scripts, styles, and media inside your package folder. Remote network requests, navigations away from `index.html`, and symlinks are blocked.
- **Separation of concerns**: Animation packages are strictly read-only renderers. Screen overlays, display-awake assertions, focus restoration, hotkeys, and agent status collection are managed exclusively by the host app.
