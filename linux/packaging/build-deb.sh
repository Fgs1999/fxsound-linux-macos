#!/usr/bin/env bash
# Build the Debian 13 ARM64 package (fxsound-linux-arm64.deb).
#
# Usage:
#   linux/packaging/build-deb.sh [BUILD_DIR] [OUTPUT_DEB]
#
# BUILD_DIR defaults to <repo>/linux/build-release and must contain the
# native AArch64 binaries produced by CMake:
#   fxsound_pipewire
#   fxsound_linux_ui_artefacts/Release/FxSound Linux
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BUILD_DIR="${1:-$ROOT/linux/build-release}"
OUTPUT_DEB="${2:-$ROOT/dist/fxsound-linux-arm64.deb}"
DEBIAN_DIR="$ROOT/debian"

DAEMON="$BUILD_DIR/fxsound_pipewire"
UI="$BUILD_DIR/fxsound_linux_ui_artefacts/Release/FxSound Linux"
RT_HELPER="$ROOT/linux/fxsound-rt-priority.sh"
PRESET_SRC="$ROOT/linux/factory-presets"

die() { echo "ERROR: $*" >&2; exit 1; }

host_arch="$(uname -m)"
deb_arch="$(dpkg --print-architecture)"
[[ "$host_arch" == "aarch64" ]] || die "native AArch64 host required, got uname -m=$host_arch"
[[ "$deb_arch" == "arm64" ]] || die "dpkg architecture must be arm64, got $deb_arch"

[[ -x "$DAEMON" ]] || die "missing daemon build: $DAEMON"
[[ -x "$UI" ]] || die "missing UI build: $UI"
[[ -x "$RT_HELPER" ]] || die "missing RT helper: $RT_HELPER"
[[ -d "$PRESET_SRC" ]] || die "missing factory presets: $PRESET_SRC"

for binary in "$DAEMON" "$UI"; do
    readelf -h "$binary" | grep -q "Machine:.*AArch64" \
        || die "$binary is not an AArch64 ELF binary"
done

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
STAGE="$WORK/pkgroot"
mkdir -p "$STAGE/DEBIAN" \
    "$STAGE/usr/libexec/fxsound-linux" \
    "$STAGE/usr/bin" \
    "$STAGE/usr/share/fxsound-linux/presets" \
    "$STAGE/usr/share/applications" \
    "$STAGE/usr/share/icons/hicolor/256x256/apps" \
    "$STAGE/usr/share/doc/fxsound-linux" \
    "$STAGE/usr/lib/systemd/user" \
    "$STAGE/etc/fxsound-linux"

install -m 0755 "$DAEMON" "$STAGE/usr/libexec/fxsound-linux/fxsoundd"
install -m 0755 "$UI" "$STAGE/usr/libexec/fxsound-linux/fxsound-ui"
install -m 0755 "$RT_HELPER" "$STAGE/usr/libexec/fxsound-linux/fxsound-rt-priority"
install -m 0755 "$DEBIAN_DIR/fxsound-linux" "$STAGE/usr/bin/fxsound-linux"
install -m 0644 "$DEBIAN_DIR/fxsound-linux.service" "$STAGE/usr/lib/systemd/user/fxsound-linux.service"
install -m 0644 "$DEBIAN_DIR/fxsound-linux.desktop" "$STAGE/usr/share/applications/fxsound-linux.desktop"
install -m 0644 "$DEBIAN_DIR/fxsound-linux.conf" "$STAGE/etc/fxsound-linux/fxsound-linux.conf"
install -m 0644 "$ROOT/fxsound/Images/fxsound.png" "$STAGE/usr/share/icons/hicolor/256x256/apps/fxsound-linux.png"
install -m 0644 "$DEBIAN_DIR/copyright" "$STAGE/usr/share/doc/fxsound-linux/copyright"
install -m 0644 "$ROOT/LICENSE" "$STAGE/usr/share/doc/fxsound-linux/LICENSE"
install -m 0644 "$ROOT/linux/README.md" "$STAGE/usr/share/doc/fxsound-linux/README.linux.md"

# Original upstream factory presets, installed under the names used by the
# daemon and the desktop UI.
PRESET_MAP=(
    "1.fac:General.fac"
    "2.fac:Music.fac"
    "3.fac:Voice.fac"
    "4.fac:Volume_Boost.fac"
    "5.fac:Gaming.fac"
    "6.fac:Classic_Processing.fac"
    "7.fac:Light_Processing.fac"
    "8.fac:Bass_Boost.fac"
    "9.fac:Streaming_Video.fac"
    "10.fac:Movies.fac"
    "11.fac:TV.fac"
    "12.fac:Transcription.fac"
    "Default.fac:Default.fac"
)
for pair in "${PRESET_MAP[@]}"; do
    src="$PRESET_SRC/${pair%%:*}"
    dst="$STAGE/usr/share/fxsound-linux/presets/${pair##*:}"
    [[ -s "$src" ]] || die "missing or empty preset: $src"
    install -m 0644 "$src" "$dst"
done

# Debian version derived from VERSION (0.2.2-alpha -> 0.2.2~alpha-1).
RAW_VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
DEB_VERSION="${RAW_VERSION//-/\~}"
[[ "$DEB_VERSION" == *-* ]] || DEB_VERSION="${DEB_VERSION}-1"

# Real shared-library dependencies from the built AArch64 binaries.
SHLIB_OUTPUT="$WORK/shlibdeps.out"
if ! (cd "$ROOT" && dpkg-shlibdeps -O \
        "$STAGE/usr/libexec/fxsound-linux/fxsoundd" \
        "$STAGE/usr/libexec/fxsound-linux/fxsound-ui") \
        >"$SHLIB_OUTPUT" 2>"$WORK/shlibdeps.err"; then
    cat "$WORK/shlibdeps.err" >&2
    die "dpkg-shlibdeps failed"
fi
SHLIB_DEPS="$(sed -n 's/^shlibs:Depends=//p' "$SHLIB_OUTPUT" | head -n 1)"
[[ -n "$SHLIB_DEPS" ]] || die "dpkg-shlibdeps returned no dependencies"

INSTALLED_SIZE="$(du -sk "$STAGE" | cut -f1)"

cat > "$STAGE/DEBIAN/control" <<EOF
Package: fxsound-linux
Version: ${DEB_VERSION}
Architecture: arm64
Maintainer: FxSound Linux ARM64 Maintainers <fxsound-linux-arm64@users.noreply.github.com>
Installed-Size: ${INSTALLED_SIZE}
Depends: ${SHLIB_DEPS}, pipewire
Recommends: wireplumber | pipewire-media-session
Suggests: rtkit
Section: sound
Priority: optional
Homepage: https://github.com/harshitethic/fxsound-linux-macos
Description: FxSound real-time audio enhancer (Linux ARM64 port)
 Unofficial native Linux port of the open-source FxSound audio enhancer.
 It preserves the upstream DfxDsp processing engine and original factory
 presets and exposes a PipeWire virtual sink named "FxSound".
 .
 Applications play into the virtual FxSound sink, the real upstream DfxDsp
 engine processes 48 kHz stereo float32 audio, and the result is routed to
 the selected PipeWire output. The package includes the per-user daemon,
 the JUCE desktop UI, factory presets, a systemd user unit and a desktop
 entry. The daemon runs as a normal user and needs no root privileges.
EOF
chmod 0644 "$STAGE/DEBIAN/control"

install -m 0755 "$DEBIAN_DIR/postinst" "$STAGE/DEBIAN/postinst"
install -m 0755 "$DEBIAN_DIR/prerm" "$STAGE/DEBIAN/prerm"
install -m 0755 "$DEBIAN_DIR/postrm" "$STAGE/DEBIAN/postrm"
printf '%s\n' "/etc/fxsound-linux/fxsound-linux.conf" > "$STAGE/DEBIAN/conffiles"
chmod 0644 "$STAGE/DEBIAN/conffiles"

(
    cd "$STAGE"
    find . -path ./DEBIAN -prune -o -type f -print0 \
        | sort -z \
        | xargs -0 md5sum \
        | sed 's|  \./|  |' \
        > DEBIAN/md5sums
)
chmod 0644 "$STAGE/DEBIAN/md5sums"

mkdir -p "$(dirname "$OUTPUT_DEB")"
rm -f "$OUTPUT_DEB"
dpkg-deb --build --root-owner-group "$STAGE" "$OUTPUT_DEB"

PACKAGE_ARCH="$(dpkg-deb --field "$OUTPUT_DEB" Architecture)"
[[ "$PACKAGE_ARCH" == "arm64" ]] \
    || die "built package architecture is '$PACKAGE_ARCH', expected arm64"

echo "Built: $OUTPUT_DEB"
echo "Version: $DEB_VERSION"
echo "Architecture: $PACKAGE_ARCH"
echo "Depends: ${SHLIB_DEPS}, pipewire"
