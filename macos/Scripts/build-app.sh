#!/usr/bin/env bash
set -euo pipefail

# Builds self-contained C# MacBridge + SwiftUI DiscImageStudio.app + optional DMG.
# Usage:
#   ./macos/Scripts/build-app.sh [--rid osx-arm64|osx-x64] [--sign-identity "Developer ID Application: ..."] [--dmg]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
MACOS_DIR="${REPO_ROOT}/macos"
DIST_DIR="${MACOS_DIR}/dist"

RID="osx-arm64"
SIGN_IDENTITY="-"
MAKE_DMG="false"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --rid) RID="$2"; shift 2 ;;
        --sign-identity) SIGN_IDENTITY="$2"; shift 2 ;;
        --dmg) MAKE_DMG="true"; shift ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done

echo "==> [1/4] Publishing self-contained DiscImageStudio.MacBridge (${RID})..."
BRIDGE_PUBLISH_DIR="${DIST_DIR}/bridge-${RID}"
rm -rf "${BRIDGE_PUBLISH_DIR}"
dotnet publish "${REPO_ROOT}/src/DiscImageStudio.MacBridge/DiscImageStudio.MacBridge.csproj" \
    -c Release \
    -r "${RID}" \
    --self-contained true \
    -p:PublishSingleFile=true \
    -p:IncludeNativeLibrariesForSelfExtract=true \
    -o "${BRIDGE_PUBLISH_DIR}" \
    --nologo

echo "==> [2/4] Building native SwiftUI DiscImageStudio executable..."
SWIFT_ARCH="arm64"
if [[ "${RID}" == "osx-x64" ]]; then
    SWIFT_ARCH="x86_64"
fi
swift build --package-path "${MACOS_DIR}" -c release --arch "${SWIFT_ARCH}"
SWIFT_BIN="$(swift build --package-path "${MACOS_DIR}" -c release --arch "${SWIFT_ARCH}" --show-bin-path)/DiscImageStudio"

echo "==> [3/4] Assembling DiscImageStudio.app bundle..."
APP_BUNDLE="${DIST_DIR}/DiscImageStudio.app"
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS"
mkdir -p "${APP_BUNDLE}/Contents/Resources/Bridge"

cp "${SWIFT_BIN}" "${APP_BUNDLE}/Contents/MacOS/DiscImageStudio"
cp "${MACOS_DIR}/Sources/DiscImageStudioApp/Resources/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"
cp "${BRIDGE_PUBLISH_DIR}/disc-image-studio-bridge" "${APP_BUNDLE}/Contents/Resources/Bridge/disc-image-studio-bridge"
chmod +x "${APP_BUNDLE}/Contents/MacOS/DiscImageStudio" "${APP_BUNDLE}/Contents/Resources/Bridge/disc-image-studio-bridge"

echo "==> [4/4] Signing app bundle (identity=${SIGN_IDENTITY})..."
if [[ "${SIGN_IDENTITY}" == "-" ]]; then
    codesign --force --sign - --entitlements "${MACOS_DIR}/Entitlements/Bridge.entitlements" \
        "${APP_BUNDLE}/Contents/Resources/Bridge/disc-image-studio-bridge"
    codesign --force --sign - "${APP_BUNDLE}"
else
    codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" \
        --entitlements "${MACOS_DIR}/Entitlements/Bridge.entitlements" \
        "${APP_BUNDLE}/Contents/Resources/Bridge/disc-image-studio-bridge"
    codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}"
fi

if [[ "${MAKE_DMG}" == "true" ]]; then
    DMG_STAGE="${DIST_DIR}/dmg-stage"
    DMG_OUT="${DIST_DIR}/DiscImageStudio-${RID}.dmg"
    rm -rf "${DMG_STAGE}" "${DMG_OUT}"
    mkdir -p "${DMG_STAGE}"
    cp -R "${APP_BUNDLE}" "${DMG_STAGE}/"
    ln -s /Applications "${DMG_STAGE}/Applications"
    hdiutil create -volname "Disc Image Studio" -srcfolder "${DMG_STAGE}" -ov -format UDZO "${DMG_OUT}"
    if [[ "${SIGN_IDENTITY}" != "-" ]]; then
        codesign --force --timestamp --sign "${SIGN_IDENTITY}" "${DMG_OUT}"
    fi
    echo "==> Created DMG: ${DMG_OUT}"
fi

echo "==> Done! App bundle ready at: ${APP_BUNDLE}"
