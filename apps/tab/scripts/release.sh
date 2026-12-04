#!/bin/zsh
# Publishes Grove <version> to GitHub Releases as a notarized Grove.dmg.
# Needs a Developer ID certificate and notary credentials saved by `xcrun notarytool store-credentials grove`.
set -euo pipefail
cd "$(dirname "$0")/.."
version=${1:?usage: scripts/release.sh <version>, for example 0.1.0}
profile=${GROVE_NOTARY_PROFILE:-grove}
team=$(security find-identity -v -p codesigning | sed -n 's/.*Developer ID Application: .*(\([A-Z0-9]*\)).*/\1/p' | head -1)
if ! xcrun notarytool history --keychain-profile "$profile" >/dev/null 2>&1; then
  if [[ ! -t 0 ]]; then
    echo "No notary credentials yet. Run this script in a terminal once to save them."
    exit 1
  fi
  echo "First release on this Mac: Apple needs your Apple ID and an app-specific password"
  echo "(make one at https://account.apple.com, Sign-In and Security, App-Specific Passwords)."
  read "apple_id?Apple ID email: "
  xcrun notarytool store-credentials "$profile" --apple-id "$apple_id" --team-id "$team"
fi
if [[ -n "$(git status --porcelain -- . ../../README.md)" ]]; then
  echo "Commit your changes first: the release is tagged on the pushed commit."
  exit 1
fi
# Apple's notary, ticket and timestamp services time out now and then; each step is retried with a growing wait.
retry() {
  for attempt in 1 2 3 4 5 6; do
    "$@" && return 0
    (( attempt == 6 )) && return 1
    echo "Retrying in $((attempt * 10)) s"
    sleep $((attempt * 10))
  done
}

notarize() {
  local log=$work/notary-${1:t}.log
  retry xcrun notarytool submit "$1" --keychain-profile "$profile" --wait 2>&1 | tee "$log"
  if ! grep -q "status: Accepted" "$log"; then
    echo "Apple did not accept ${1:t}. See: xcrun notarytool log <id> --keychain-profile $profile"
    exit 1
  fi
}

GROVE_VERSION=$version scripts/bundle.sh
identity=$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')
work=.build/release-$version
rm -rf "$work" && mkdir -p "$work/disk"

ditto -c -k --keepParent .build/Grove.app "$work/Grove.zip"
notarize "$work/Grove.zip"
retry xcrun stapler staple .build/Grove.app

cp -R .build/Grove.app "$work/disk/Grove.app"
ln -s /Applications "$work/disk/Applications"
hdiutil create -volname Grove -srcfolder "$work/disk" -ov -format UDZO "$work/Grove.dmg"
retry codesign --force --timestamp --sign "$identity" "$work/Grove.dmg"
notarize "$work/Grove.dmg"
retry xcrun stapler staple "$work/Grove.dmg"

spctl --assess --type execute -vv .build/Grove.app
spctl --assess --type open --context context:primary-signature -vv "$work/Grove.dmg"

git push origin HEAD
gh release create "v$version" "$work/Grove.dmg" --target "$(git rev-parse HEAD)" --title "Grove $version" --notes "Download Grove.dmg, open it, and drag Grove to Applications. Then open Grove: it walks you through the rest.

Requires macOS 26 and a signed-in Claude Code."
echo "https://github.com/$(gh repo view --json nameWithOwner -q .nameWithOwner)/releases/tag/v$version"
