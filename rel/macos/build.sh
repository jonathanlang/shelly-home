#!/bin/sh
# Build "Shelly Home.app" for macOS.
#
#   rel/macos/build.sh              # Apple Silicon (macos_arm)
#   rel/macos/build.sh macos_intel  # Intel Macs
#
# Needs Elixir, xz and Zig in exactly the version Burrito asks for. If the
# default `zig` is a different version, a versioned Homebrew keg such as
# zig@0.16 (`brew install zig@0.16`) is used instead.
# The Erlang runtime that ends up in the app is Burrito's universal macOS
# build of OTP $OTP_VERSION (see mix.exs). It is downloaded once into .otp/ and
# also used to compile the release, so bytecode and runtime always match.
#
# Result: dist/Shelly Home.app and dist/Shelly-Home-<target>.zip
set -eu
cd "$(dirname "$0")/../.."

TARGET="${1:-macos_arm}"
VERSION="$(grep -m1 '@version "' mix.exs | sed -E 's/.*"([^"]+)".*/\1/')"
# unique per build, so Burrito unpacks the new payload instead of reusing the
# one of an earlier build with the same version (see release_version/0 in mix.exs)
export SHELLY_HOME_BUILD="$(date +%Y%m%d%H%M%S)"
OTP_VERSION="$(grep -m1 '@packaged_otp' mix.exs | sed -E 's/.*"([^"]+)".*/\1/')"
OTP_TARBALL="$PWD/.otp/otp_${OTP_VERSION}_macos_universal.tar.gz"
OTP_DIR="$PWD/.otp/$OTP_VERSION"
OTP_URL="https://beam-machine-universal.b-cdn.net/OTP-$OTP_VERSION/macos/universal/otp_${OTP_VERSION}_macos_universal.tar.gz"
APP="dist/Shelly Home.app"
BIN="burrito_out/shelly_home_${TARGET}"

if [ ! -x "$OTP_DIR/bin/erl" ]; then
  echo "==> fetching OTP $OTP_VERSION (macOS universal) into .otp/"
  mkdir -p "$OTP_DIR"
  [ -f "$OTP_TARBALL" ] || curl -fL -o "$OTP_TARBALL" "$OTP_URL?please-respect-my-bandwidth-costs=thank-you"
  # entries look like ./otp_universal_apple_darwin_<v>/..., hence two components
  tar xzf "$OTP_TARBALL" -C "$OTP_DIR" --strip-components=2
  (cd "$OTP_DIR" && ./Install -minimal "$OTP_DIR" >/dev/null)
fi
export PATH="$OTP_DIR/bin:$PATH"
export SHELLY_HOME_ERTS="$OTP_TARBALL"

# Burrito refuses any Zig but the one it pins
ZIG_WANT="$(sed -nE 's/.*@zig_version_expected %Version\{major: ([0-9]+), minor: ([0-9]+), patch: ([0-9]+)\}.*/\1.\2.\3/p' deps/burrito/lib/burrito.ex)"
if [ "$(zig version 2>/dev/null || true)" != "$ZIG_WANT" ]; then
  ZIG_KEG="zig@${ZIG_WANT%.*}"
  for prefix in /opt/homebrew /usr/local; do
    if [ "$("$prefix/opt/$ZIG_KEG/bin/zig" version 2>/dev/null || true)" = "$ZIG_WANT" ]; then
      export PATH="$prefix/opt/$ZIG_KEG/bin:$PATH"
      break
    fi
  done
fi
if [ "$(zig version 2>/dev/null || true)" != "$ZIG_WANT" ]; then
  echo "Burrito needs Zig $ZIG_WANT; install it with: brew install zig@${ZIG_WANT%.*}" >&2
  exit 1
fi
echo "==> using Zig $ZIG_WANT from $(command -v zig)"
echo "==> using $(erl -noshell -eval 'io:format("OTP ~s (erts ~s)",[erlang:system_info(otp_release), erlang:system_info(version)]), halt().') from $OTP_DIR"

echo "==> compiling with the packaged runtime"
MIX_ENV=prod mix deps.compile --force >/dev/null
# the app must be compiled before assets.deploy: esbuild bundles the
# colocated LiveView hooks that compilation writes to _build/prod
MIX_ENV=prod mix compile >/dev/null
MIX_ENV=prod mix assets.deploy >/dev/null

echo "==> building release + burrito binary (${TARGET})"
MIX_ENV=prod BURRITO_TARGET="$TARGET" mix release --overwrite
test -x "$BIN" || { echo "expected $BIN to exist" >&2; exit 1; }

echo "==> building the native launcher"
# compile and link in two steps under fixed names: the binary, and with it
# the Mach-O UUID macOS uses for the Local Network permission, stays the same
# from build to build as long as launcher.c and the toolchain do not change
LAUNCHER_DIR="_build/macos-launcher"
mkdir -p "$LAUNCHER_DIR"
clang -O2 -Wall -Wextra -arch arm64 -arch x86_64 -mmacosx-version-min=12.0 \
  -c rel/macos/launcher.c -o "$LAUNCHER_DIR/launcher.o"
clang -arch arm64 -arch x86_64 -mmacosx-version-min=12.0 -Wl,-S -Wl,-x \
  "$LAUNCHER_DIR/launcher.o" -o "$LAUNCHER_DIR/ShellyHome"

echo "==> assembling ${APP}"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$LAUNCHER_DIR/ShellyHome" "$APP/Contents/MacOS/ShellyHome"
cp "$BIN" "$APP/Contents/MacOS/shelly_home"
chmod +x "$APP/Contents/MacOS/ShellyHome" "$APP/Contents/MacOS/shelly_home"
sed "s/__VERSION__/$VERSION/g" rel/macos/Info.plist > "$APP/Contents/Info.plist"
python3 assets/favicon/generate_rasters.py --icns "$APP/Contents/Resources/AppIcon.icns"

# A stable identity keeps macOS' "Local Network" permission across builds
# (see rel/macos/signing-setup.sh); without one, fall back to ad hoc, which
# Apple Silicon needs at the very least.
SIGNING_DIR="${SHELLY_HOME_SIGNING_DIR:-$HOME/Library/Application Support/Shelly Home Build}"
KEYCHAIN="$SIGNING_DIR/signing.keychain-db"
IDENTITY=""
if [ -f "$KEYCHAIN" ] && [ -f "$SIGNING_DIR/keychain-password" ]; then
  security unlock-keychain -p "$(cat "$SIGNING_DIR/keychain-password")" "$KEYCHAIN"
  IDENTITY="$(security find-identity -p codesigning "$KEYCHAIN" | awk '/"Shelly Home/ {print $2; exit}')"
  test -n "$IDENTITY" || { echo "no Shelly Home identity in $KEYCHAIN" >&2; exit 1; }
  echo "==> signing with \"Shelly Home (self-signed)\" ($IDENTITY)"
else
  echo "==> ad-hoc signing (run rel/macos/signing-setup.sh once to keep the"
  echo "    Local Network permission across builds)"
fi
sign() {
  if [ -n "$IDENTITY" ]; then
    codesign --force --timestamp=none --keychain "$KEYCHAIN" --sign "$IDENTITY" "$1"
  else
    codesign --force --sign - "$1"
  fi
}
# inside out: nested executables first, then the bundle
sign "$APP/Contents/MacOS/shelly_home"
sign "$APP"
codesign --verify --strict "$APP"
codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => /    identity: /p'

echo "==> zipping"
rm -f "dist/Shelly-Home-${TARGET}.zip"
ditto -c -k --keepParent "$APP" "dist/Shelly-Home-${TARGET}.zip"
ls -la "dist/Shelly-Home-${TARGET}.zip"
echo "done: open \"$APP\""
