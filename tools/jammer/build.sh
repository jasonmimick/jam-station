#!/bin/bash
# ./build.sh              build + install to ~/Applications and ~/.local/bin
# ./build.sh --build-only assemble ./jammer.app in cwd only
set -euo pipefail
cd "$(dirname "$0")"

swiftc -O -o jammer-bin jammer.swift

APP="jammer.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp jammer-bin "$APP/Contents/MacOS/jammer"
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" >/dev/null 2>&1 || true

if [ "${1:-}" = "--build-only" ]; then
  echo "built: ./$APP"
  exit 0
fi

rm -rf "$HOME/Applications/jammer.app"
mkdir -p "$HOME/Applications"
cp -R "$APP" "$HOME/Applications/jammer.app"
mkdir -p "$HOME/.local/bin"
cat > "$HOME/.local/bin/jammer" <<'EOF'
#!/bin/bash
exec "$HOME/Applications/jammer.app/Contents/MacOS/jammer" "$@"
EOF
chmod +x "$HOME/.local/bin/jammer"
echo "installed: ~/Applications/jammer.app + ~/.local/bin/jammer"
