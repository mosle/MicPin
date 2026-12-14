#!/bin/bash
# Release steps for `make release` / `make publish`. Signing and notarization run on this
# Mac only, so the Developer ID never sits in CI. publish tags exactly the commit that
# `release` built, checked against a manifest, so a tag can't point at other code.
set -euo pipefail

APP=MicPin
BUNDLE=build/$APP.app
MANIFEST=build/release.env
SIGN=${RELEASE_SIGN:-Developer ID Application}
PROFILE=${NOTARY_PROFILE:-MicPin-notary}

die() { echo "error: $*" >&2; exit 1; }

version() {
    local v
    v=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist) \
        || die "can't read CFBundleShortVersionString"
    [[ $v =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || die "CFBundleShortVersionString '$v' is not like 1.2 or 1.2.3"
    echo "$v"
}

require_clean() {
    local status
    status=$(git status --porcelain) || die "git status failed"
    [[ -z $status ]] || die "commit or stash changes first"
}

# Sets TAG_COMMIT to the commit a tag points at, or to "" when there is no such tag.
# Called directly (not in $(...)) so die stops the script; a tag that exists but can't be
# resolved to a commit is an error, never treated as missing.
resolve_tag() {
    git rev-parse --git-dir >/dev/null || die "not a git repository"
    local status=0
    git show-ref --verify --quiet "refs/tags/$1" || status=$?
    case $status in
        0) TAG_COMMIT=$(git rev-parse --verify "refs/tags/$1^{commit}") || die "tag $1 doesn't resolve to a commit" ;;
        1) TAG_COMMIT="" ;;
        *) die "can't check tag $1 (git show-ref exited $status)" ;;
    esac
}

sha256() {
    local out
    out=$(shasum -a 256 "$1") || die "can't hash $1"
    out=${out%% *}
    [[ $out =~ ^[0-9a-f]{64}$ ]] || die "bad hash for $1"
    echo "$out"
}

# Drag-to-install DMG around the stapled app, itself signed, notarized and stapled.
make_dmg() {
    local dmg=$1
    swiftc -O Scripts/DMGBackground/main.swift -o build/dmg/make-background
    build/dmg/make-background build/dmg
    tiffutil -cathidpicheck build/dmg/background.png build/dmg/background@2x.png -out build/dmg/background.tiff
    # hdiutil appends .dmg to an output name without it, so the temporary name keeps it.
    local tmp="${dmg%.dmg}.new.dmg"
    Scripts/make-dmg.sh "$BUNDLE" build/dmg/background.tiff "$tmp"
    mv -f "$tmp" "$dmg"
    codesign --force --timestamp --sign "$SIGN" "$dmg"
    xcrun notarytool submit "$dmg" --keychain-profile "$PROFILE" --wait
    xcrun stapler staple "$dmg"
    spctl --assess --type open --context context:primary-signature --verbose "$dmg"
}

build() {
    local v head zip dmg notarize hash dmg_hash
    mkdir -p build
    # A manifest from an earlier run must not survive a failed one and be published.
    [[ ! -e $MANIFEST ]] || mv -f "$MANIFEST" "$MANIFEST.stale"
    v=$(version)
    require_clean
    head=$(git rev-parse HEAD) || die "no HEAD"
    resolve_tag "v$v"
    [[ -z $TAG_COMMIT ]] || die "v$v is already tagged; bump CFBundleShortVersionString"
    zip="build/$APP-$v.zip"
    dmg="build/$APP-$v.dmg"
    mkdir -p build/dmg
    # notarytool reads the format from the extension, so this one must end in .zip too.
    notarize="build/notarize/$APP-$v.zip"
    mkdir -p build/notarize

    make bundle SIGN="$SIGN" ARCHS="arm64 x86_64"
    # One arch per call: some lipo versions reject several after -verify_arch.
    for arch in arm64 x86_64; do
        lipo "$BUNDLE/Contents/MacOS/$APP" -verify_arch "$arch" || die "binary lacks $arch"
    done
    ditto -c -k --keepParent "$BUNDLE" "$notarize"
    xcrun notarytool submit "$notarize" --keychain-profile "$PROFILE" --wait
    xcrun stapler staple "$BUNDLE"
    spctl --assess --type execute --verbose "$BUNDLE"
    ditto -c -k --keepParent "$BUNDLE" "$zip.new"
    mv -f "$zip.new" "$zip"
    make_dmg "$dmg"

    [[ $(git rev-parse HEAD) == "$head" ]] || die "HEAD moved during the build"
    require_clean
    hash=$(sha256 "$zip")
    dmg_hash=$(sha256 "$dmg")
    printf 'VERSION=%s\nCOMMIT=%s\nZIP=%s\nSHA256=%s\nDMG=%s\nDMG_SHA256=%s\n' \
        "$v" "$head" "$zip" "$hash" "$dmg" "$dmg_hash" > "$MANIFEST.tmp"
    mv -f "$MANIFEST.tmp" "$MANIFEST"
    echo "ready: $dmg and $zip ($head). Publish with: make publish"
}

publish() {
    [[ -f $MANIFEST ]] || die "run make release first"
    # shellcheck disable=SC1090
    source "$MANIFEST"
    [[ $VERSION == "$(version)" ]] || die "Info.plist version changed since make release"
    [[ $(git rev-parse HEAD) == "$COMMIT" ]] || die "HEAD is not the released commit $COMMIT"
    require_clean
    [[ ${SHA256:-} =~ ^[0-9a-f]{64}$ && ${DMG_SHA256:-} =~ ^[0-9a-f]{64}$ && -f $ZIP && -f ${DMG:-} ]] \
        || die "manifest is incomplete; run make release again"
    local hash
    hash=$(sha256 "$ZIP")
    [[ $hash == "$SHA256" ]] || die "$ZIP differs from the one released"
    hash=$(sha256 "$DMG")
    [[ $hash == "$DMG_SHA256" ]] || die "$DMG differs from the one released"
    gh auth status >/dev/null 2>&1 || die "gh is not signed in (gh auth login)"

    local tag="v$VERSION"
    resolve_tag "$tag"
    if [[ -z $TAG_COMMIT ]]; then
        git tag -a "$tag" -m "$APP $VERSION" "$COMMIT"
    elif [[ $TAG_COMMIT != "$COMMIT" ]]; then
        die "$tag already points at $TAG_COMMIT"
    fi
    git push origin "refs/tags/$tag"
    if gh release view "$tag" >/dev/null 2>&1; then
        die "release $tag already exists on GitHub; upload with: gh release upload $tag $DMG $ZIP --clobber"
    fi
    gh release create "$tag" "$DMG" "$ZIP" --verify-tag --title "$APP $VERSION" --generate-notes
}

case ${1:-} in
    build) build ;;
    publish) publish ;;
    *) die "usage: $0 build|publish" ;;
esac
