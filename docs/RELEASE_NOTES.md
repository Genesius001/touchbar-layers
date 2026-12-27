Codex and Claude limits on your MacBook's Touch Bar, plus Status, Apps, System Controls and Native layers.

## What's new in 0.2.0

- **Intel Macs.** The download is now a universal app that runs on both Apple Silicon and Intel. Building from source picks your chip automatically. Thanks to @hamza10abc for the change and @MuhammadJazab for testing it on a real Intel MacBook Pro.
- **Claude limits no longer cost anything.** They are read from Claude Code's own `/usage` command every 5 minutes instead of a background request to the model, and they now include your usage on claude.ai and other devices. The old 10-minute check is removed when you update. Thanks to @saadtahir-dev.
- **Clear sign-in message.** If your Claude Code sign-in expires, the Claude tile says "Sign in to Claude Code" instead of quietly going grey. Run `~/.local/bin/claude auth login` to fix it.
- **Brightness and volume stay after quitting.** Quitting the app now restores your own Touch Bar settings instead of a mode without the Control Strip. Thanks to @saadtahir-dev for finding this.
- **Honest installer.** If the app is installed but cannot start, the installer now says so, with launchd's exit code, instead of printing "done". Thanks to @MuhammadJazab.
- **English everywhere.** The installer, uninstaller, menu, location prompt and the Claude Code status line (`5h 80% · 7d 60%`) are now in English.
- Fixed: the weekly reset countdown was blank when Claude wrote the date with a year.

## Install or update (Terminal)

```bash
cd ~/Downloads
curl -fLO https://github.com/Genesius001/touchbar-layers/releases/latest/download/touchbar-layers.zip
unzip -oq touchbar-layers.zip && cd touchbar-layers && ./scripts/install.sh
```

Running the installer over 0.1.0 updates everything in place and keeps your layout, settings and Fn checkboxes. For Claude limits, sign in to Claude Code once: `~/.local/bin/claude auth login`.

The zip contains the source and a prebuilt universal `TouchBarLayers.app` (macOS 15), so no Swift build is needed. The app is ad‑hoc signed, not notarized. See the README for requirements, the one‑time setup steps and uninstall.
