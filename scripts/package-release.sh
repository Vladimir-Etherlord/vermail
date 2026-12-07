#!/usr/bin/env bash
# Builds and signs the detached checksum used by Vermail's update verifier.
set -euo pipefail
cd "$(dirname "$0")/.."

version="${1:?usage: scripts/package-release.sh VERSION}"
key="${VERMAIL_UPDATE_SIGNING_KEY:-${HOME}/Library/Application Support/Vermail Release/update-signing-private-key}"
out="${PWD}/build/release-${version}"
products="${out}/products"

if [[ ! -f "${key}" ]]; then
    echo "error: update signing key not found at ${key}" >&2
    exit 1
fi

rm -rf "${out}"
mkdir -p "${products}"
xcodegen generate --quiet
oauth_settings=()
if [[ -n "${VERMAIL_GMAIL_OAUTH_CLIENT_ID:-}" ]]; then
    oauth_settings+=("VERMAIL_GMAIL_OAUTH_CLIENT_ID=${VERMAIL_GMAIL_OAUTH_CLIENT_ID}")
fi
if [[ -n "${VERMAIL_GMAIL_OAUTH_CLIENT_SECRET:-}" ]]; then
    oauth_settings+=("VERMAIL_GMAIL_OAUTH_CLIENT_SECRET=${VERMAIL_GMAIL_OAUTH_CLIENT_SECRET}")
fi
if [[ -n "${VERMAIL_OUTLOOK_OAUTH_CLIENT_ID:-}" ]]; then
    oauth_settings+=("VERMAIL_OUTLOOK_OAUTH_CLIENT_ID=${VERMAIL_OUTLOOK_OAUTH_CLIENT_ID}")
fi
if [[ -n "${VERMAIL_OUTLOOK_OAUTH_CLIENT_SECRET:-}" ]]; then
    oauth_settings+=("VERMAIL_OUTLOOK_OAUTH_CLIENT_SECRET=${VERMAIL_OUTLOOK_OAUTH_CLIENT_SECRET}")
fi
xcodebuild \
    -project Vermail.xcodeproj \
    -scheme Vermail \
    -configuration Release \
    -destination 'generic/platform=macOS' \
    ARCHS='arm64 x86_64' \
    ONLY_ACTIVE_ARCH=NO \
    CONFIGURATION_BUILD_DIR="${products}" \
    "${oauth_settings[@]}" \
    build | xcbeautify --quiet

app="${products}/Vermail.app"
zip="${out}/Vermail-macos.zip"
checksum="${zip}.sha256"
signature="${checksum}.sig"

codesign --verify --deep --strict "${app}"
verify_embedded_setting() {
    local key="$1"
    local expected="$2"
    local embedded
    embedded="$(plutil -extract "${key}" raw "${app}/Contents/Info.plist" 2>/dev/null || true)"
    if [[ "${embedded}" != "${expected}" ]]; then
        echo "error: ${key} was not embedded in the release" >&2
        exit 1
    fi
}
if [[ -n "${VERMAIL_GMAIL_OAUTH_CLIENT_ID:-}" ]]; then
    verify_embedded_setting VermailGmailOAuthClientID "${VERMAIL_GMAIL_OAUTH_CLIENT_ID}"
fi
if [[ -n "${VERMAIL_GMAIL_OAUTH_CLIENT_SECRET:-}" ]]; then
    verify_embedded_setting VermailGmailOAuthClientSecret "${VERMAIL_GMAIL_OAUTH_CLIENT_SECRET}"
fi
if [[ -n "${VERMAIL_OUTLOOK_OAUTH_CLIENT_ID:-}" ]]; then
    verify_embedded_setting VermailOutlookOAuthClientID "${VERMAIL_OUTLOOK_OAUTH_CLIENT_ID}"
fi
if [[ -n "${VERMAIL_OUTLOOK_OAUTH_CLIENT_SECRET:-}" ]]; then
    verify_embedded_setting VermailOutlookOAuthClientSecret "${VERMAIL_OUTLOOK_OAUTH_CLIENT_SECRET}"
fi
ditto -c -k --keepParent "${app}" "${zip}"
digest="$(shasum -a 256 "${zip}" | awk '{print $1}')"
printf '%s  Vermail-macos.zip\n' "${digest}" > "${checksum}"

swift -e '
import CryptoKit
import Foundation

let privateData = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let payload = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
let key = try Curve25519.Signing.PrivateKey(rawRepresentation: privateData)
let signature = try key.signature(for: payload)
try signature.write(to: URL(fileURLWithPath: CommandLine.arguments[3]), options: .atomic)
' "${key}" "${checksum}" "${signature}"

echo "${out}"
