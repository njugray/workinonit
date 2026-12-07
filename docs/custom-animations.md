# Custom Animations

**workin’ on it** supports installing multiple local animation packages. Open **Settings…** from the menu bar and select your active animation from the **Animation** dropdown. Your choice persists across restarts and renders across every connected display.

## Creating and Installing a Package

1. Copy the built-in [orbits](../Resources/BuiltInAnimations/orbits) folder, or create a new folder containing `manifest.json` and `index.html`.
2. Give your animation a display `name` and a unique `id` in `manifest.json`.
   - `id` must contain only lowercase ASCII letters (`a-z`), digits (`0-9`), dots (`.`), and hyphens (`-`), starting and ending with a letter or digit, up to 100 characters.
   - `name` must be a non-empty single-line string.
   - `formatVersion` must be `1`.
   - The built-in Orbits animation reserves `app.saver.orbits`.
3. Build your fullscreen looping animation in `index.html` using relative paths for any bundled CSS, JavaScript, fonts, or images.
4. Open **Settings… → Install…** from the menu bar and select the animation folder. Once installed, it becomes active immediately.

```json
{
  "formatVersion": 1,
  "id": "my-saver.night-sky",
  "name": "Night Sky"
}
```

Installed packages are copied into `~/Library/Application Support/workinonit/animations/<id>`. To update an existing animation, install the updated folder with the same `id` and confirm **Replace**. Packages with different IDs can coexist side by side.

## Package Sandbox & Responsibilities

- **Layout**: Use responsive relative units (`vmin`, `%`, `svh`) so the animation fills everything from a laptop display to ultrawide external monitors.
- **Local-only assets**: Bundle all fonts, scripts, styles, and media inside your package folder. Remote network requests, navigations away from `index.html`, and symlinks are blocked.
- **Separation of concerns**: Animation packages are strictly responsible for rendering visuals. Screen overlays, display-awake assertions, focus restoration, and hotkeys are managed exclusively by the host app.
- **Adding built-in animations**: Place a valid animation package folder under `Resources/BuiltInAnimations/` and rebuild the app with `Scripts/build-app.sh`.
