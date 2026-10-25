#!/bin/sh
# Build "Shelly Home.app" for macOS.
#
#   rel/macos/build.sh              # Apple Silicon (macos_arm)
#   rel/macos/build.sh macos_intel  # Intel Macs
#
# Needs Elixir, Zig (the version Burrito asks for, `brew install zig`) and xz.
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

echo "==> assembling ${APP}"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/shelly_home"
cp rel/macos/launch "$APP/Contents/MacOS/launch"
chmod +x "$APP/Contents/MacOS/launch" "$APP/Contents/MacOS/shelly_home"
sed "s/__VERSION__/$VERSION/g" rel/macos/Info.plist > "$APP/Contents/Info.plist"
python3 assets/favicon/generate_rasters.py --icns "$APP/Contents/Resources/AppIcon.icns"

echo "==> ad-hoc signing (Apple Silicon refuses unsigned binaries)"
codesign --force --deep --sign - "$APP"

echo "==> zipping"
rm -f "dist/Shelly-Home-${TARGET}.zip"
ditto -c -k --keepParent "$APP" "dist/Shelly-Home-${TARGET}.zip"
ls -la "dist/Shelly-Home-${TARGET}.zip"
echo "done: open \"$APP\""
