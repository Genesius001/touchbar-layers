Codex and Claude limits on your MacBook's Touch Bar, plus Status and Apps layers. The stock Touch Bar stays as it is: a small TBL button in the Control Strip opens a panel and cycles its layers (the x returns to normal). The app no longer changes any macOS Touch Bar or Fn setting, and the Fn Quick Actions are gone. When upgrading, the installer undoes the old changes once; run `sudo pkill TouchBarServer` afterwards for the restored settings to apply.

The AI layer now shows only the tools that are available: one with its limits, or several as icons that open their limits on tap. Cursor is new and opt-in: choose Connect Cursor… in the menu bar item.

**Install** (Terminal):

```bash
cd ~/Downloads
curl -fLO https://github.com/Genesius001/touchbar-layers/releases/latest/download/touchbar-layers.zip
unzip -oq touchbar-layers.zip && cd touchbar-layers && ./scripts/install.sh
```

The zip contains the source and a prebuilt `TouchBarLayers.app` (Apple Silicon, macOS 15), so no Swift build is needed. The app is ad‑hoc signed, not notarized. See the README for requirements, the one‑time setup steps and uninstall.
