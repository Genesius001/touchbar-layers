# Chip detection shared by build-app.sh and install.sh (sourced, not run).
#
# hw.optional.arm64 is 1 on Apple Silicon even when the shell runs under Rosetta
# (where `uname -m` would wrongly say x86_64); the key does not exist on Intel Macs.
host_arch() {
  if [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = "1" ]; then echo arm64; else echo x86_64; fi
}

# True when the app bundle at $1 contains code for this Mac's chip.
app_runs_here() {
  local bin="$1/Contents/MacOS/TouchBarLayers"
  [ -f "$bin" ] && lipo -archs "$bin" 2>/dev/null | tr ' ' '\n' | grep -qx "$(host_arch)"
}
