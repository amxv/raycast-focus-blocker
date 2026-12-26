#!/bin/bash
# Safe, offline installer test. Only writes beneath a throwaway HOME.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP="$(mktemp -d "${TMPDIR:-/tmp}/focus-blocker-smoke.XXXXXXXX")"
trap 'rm -rf "$TEMP"' EXIT

STAGE="$TEMP/stage"
RELEASES="$TEMP/releases"
FAKE_HOME="$TEMP/user-home"
mkdir -p "$STAGE/bin" "$STAGE/raycast-extension" "$STAGE/browser-extension" "$STAGE/defaults" "$RELEASES" "$FAKE_HOME"

cp "$ROOT/defaults/state.json" "$STAGE/defaults/state.json"
grep -q '"rules": \[\]' "$STAGE/defaults/state.json"
cp "$ROOT/browser-extension/manifest.json" "$STAGE/browser-extension/manifest.json"
printf '{"name":"focus-blocker"}\n' > "$STAGE/raycast-extension/package.json"
touch "$STAGE/raycast-extension/manage.js" "$STAGE/raycast-extension/toggle.js"

printf '#!/bin/sh\necho "fake bridge arm64"\n' > "$STAGE/bin/focus-blocker-bridge"
chmod 755 "$STAGE/bin/focus-blocker-bridge"
tar -czf "$RELEASES/focus-blocker-macos-arm64.tar.gz" -C "$STAGE" .
(cd "$RELEASES" && shasum -a 256 focus-blocker-macos-*.tar.gz > SHA256SUMS.txt)

# The chip as the system reports it: 1 on Apple silicon, also under Rosetta.
mkdir -p "$TEMP/bin"
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "$FAKE_ARM64"\n' > "$TEMP/bin/sysctl"
chmod 755 "$TEMP/bin/sysctl"
export PATH="$TEMP/bin:$PATH" FAKE_ARM64=1

# An Intel Mac is refused before anything is written.
if HOME="$FAKE_HOME" FAKE_ARM64=0 FOCUS_BLOCKER_TEST_ARCH=x86_64 FOCUS_BLOCKER_SKIP_LAUNCHD=1 \
  FOCUS_BLOCKER_RELEASE_BASE_URL="file://$RELEASES" bash "$ROOT/install.sh" > "$TEMP/intel.log" 2>&1; then
  echo 'FAIL: installed on an Intel Mac' >&2
  exit 1
fi
grep -q 'needs a Mac with Apple silicon' "$TEMP/intel.log"
test -z "$(ls -A "$FAKE_HOME")"
echo 'PASS: an Intel Mac is refused and nothing changes'

# x86_64 with an Apple chip is a terminal under Rosetta.
for arch in arm64 x86_64; do
  HOME="$FAKE_HOME" \
  FOCUS_BLOCKER_TEST_ARCH="$arch" \
  FOCUS_BLOCKER_SKIP_LAUNCHD=1 \
  FOCUS_BLOCKER_RELEASE_BASE_URL="file://$RELEASES" \
  bash "$ROOT/install.sh" > "$TEMP/install-$arch.log" 2>&1

  test "$("$FAKE_HOME/.local/bin/focus-blocker-bridge")" = "fake bridge arm64"
  test -f "$FAKE_HOME/.local/share/focus-blocker/raycast-extension/manage.js"
  test -f "$FAKE_HOME/.local/share/focus-blocker/browser-extension/manifest.json"
  test -f "$FAKE_HOME/.config/focus-blocker/state.json"
  grep -q '"rules": \[\]' "$FAKE_HOME/.config/focus-blocker/state.json"
  plutil -lint "$FAKE_HOME/Library/LaunchAgents/xyz.ashray.focus-blocker-bridge.plist" >/dev/null
  echo "PASS: on $arch the arm64 release is selected, verified, and installed"
done

# An Intel Mac that already has it keeps its copy.
printf '#!/bin/sh\necho "intel copy"\n' > "$FAKE_HOME/.local/bin/focus-blocker-bridge"
HOME="$FAKE_HOME" FAKE_ARM64=0 FOCUS_BLOCKER_TEST_ARCH=x86_64 FOCUS_BLOCKER_SKIP_LAUNCHD=1 \
FOCUS_BLOCKER_RELEASE_BASE_URL="file://$RELEASES" bash "$ROOT/install.sh" > "$TEMP/intel-upgrade.log" 2>&1
grep -q 'No newer version is available for Intel Macs' "$TEMP/intel-upgrade.log"
test "$("$FAKE_HOME/.local/bin/focus-blocker-bridge")" = "intel copy"
echo 'PASS: an installed copy on an Intel Mac is left alone'

# An upgrade must never reset the user's blocklist, including a rule that
# happens to be an example shown in the public README.
cat > "$FAKE_HOME/.config/focus-blocker/state.json" <<'EOF'
{
  "version": 1,
  "revision": 222,
  "enabled": true,
  "rules": [
    {
      "id": "youtube-shorts",
      "pattern": "https://www.youtube.com/shorts/*",
      "regex": "^https:\\/\\/www\\.youtube\\.com/shorts/.*",
      "enabled": true
    }
  ]
}
EOF
HOME="$FAKE_HOME" FOCUS_BLOCKER_SKIP_LAUNCHD=1 \
FOCUS_BLOCKER_RELEASE_BASE_URL="file://$RELEASES" bash "$ROOT/install.sh" > "$TEMP/reinstall.log" 2>&1
grep -q '"revision": 222' "$FAKE_HOME/.config/focus-blocker/state.json"
grep -q '"id": "youtube-shorts"' "$FAKE_HOME/.config/focus-blocker/state.json"
echo 'PASS: upgrade preserves an existing custom YouTube Shorts rule'

# Corrupted assets are rejected before installation.
printf 'tampered\n' >> "$RELEASES/focus-blocker-macos-arm64.tar.gz"
if HOME="$FAKE_HOME" FOCUS_BLOCKER_SKIP_LAUNCHD=1 FOCUS_BLOCKER_TEST_ARCH=arm64 \
  FOCUS_BLOCKER_RELEASE_BASE_URL="file://$RELEASES" bash "$ROOT/install.sh" > "$TEMP/tampered.log" 2>&1; then
  echo 'FAIL: tampered release was accepted' >&2
  exit 1
fi
grep -q 'SHA-256 mismatch' "$TEMP/tampered.log"
echo 'PASS: invalid SHA-256 is rejected'
