#!/bin/bash
# Builds a drag-to-install DMG with built-in tools only: the app on the left, an
# Applications link on the right, and a background arrow between them. Finder lays the
# window out (it writes the volume's .DS_Store), so the first run may ask to let this
# terminal control Finder. Finder draws an icon about 45 pt below the position it is given,
# so positions here sit that much above the arrow in Scripts/DMGBackground/main.swift.
set -euo pipefail

die() { echo "error: $*" >&2; exit 1; }
[[ $# -eq 3 ]] || die "usage: $0 <App.app> <background.tiff> <out.dmg>"
APP=$1 BACKGROUND=$2 OUT=$3
[[ -d $APP && -f $BACKGROUND ]] || die "missing $APP or $BACKGROUND"
NAME=$(basename "$APP" .app)

WORK=$(mktemp -d "${TMPDIR:-/tmp}/make-dmg.XXXXXX")
# Resolved (/var -> /private/var) so it compares equal to the path Finder reports.
WORK=$(cd "$WORK" && pwd -P)
# Mounted here rather than under /Volumes, so a volume of the same name already mounted
# can't be mistaken for this one. Finder names the disk after this folder, so it carries
# the volume name the layout (and its background reference) is saved under.
MOUNT="$WORK/$NAME"
# Asks the system rather than tracking a flag, so an interrupt mid-attach is covered too.
# WORK is removed only once it is known not to hold a mount; any doubt keeps it.
cleanup() {
    local mounts keep=""
    if ! mounts=$(mount); then
        keep="could not list mounts"
    # Matched inside bash: a failing grep or here-string would read as "not mounted".
    elif [[ $mounts == *" on $MOUNT ("* ]]; then
        hdiutil detach "$MOUNT" -quiet -force || keep="$MOUNT is still mounted"
    fi
    if [[ -n $keep ]]; then
        echo "warning: $keep; left $WORK in place" >&2
        return
    fi
    [[ -n $WORK && -d $WORK ]] && rm -rf -- "$WORK"
}
trap cleanup EXIT

mkdir "$WORK/stage" "$WORK/stage/.background" "$MOUNT"
ditto "$APP" "$WORK/stage/$NAME.app"
ln -s /Applications "$WORK/stage/Applications"
cp "$BACKGROUND" "$WORK/stage/.background/background.tiff"
# The dot alone doesn't hide it from people who show hidden files in Finder. It is left
# where Finder puts it: positioning it anywhere moves Finder's view origin off the background.
chflags hidden "$WORK/stage/.background"

hdiutil create -quiet -srcfolder "$WORK/stage" -volname "$NAME" -fs HFS+ -format UDRW -ov "$WORK/rw.dmg"
hdiutil attach "$WORK/rw.dmg" -readwrite -noverify -noautoopen -nobrowse -mountpoint "$MOUNT" -quiet

# Built separately: `use framework` in the Finder script breaks iterating Finder's disks.
MOUNT_URL=$(osascript -l JavaScript -e 'function run(a) { return $.NSURL.fileURLWithPathIsDirectory(a[0], true).absoluteString.js }' "$MOUNT")

osascript - "$MOUNT_URL" "$NAME.app" <<'APPLESCRIPT'
on run argv
    set mountURL to item 1 of argv
    set appName to item 2 of argv
    tell application "Finder"
        -- Finder resolves disks by name, so with two volumes of this name it may lay out
        -- the wrong one. Refuse instead.
        set diskName to text 1 thru -5 of appName
        if (count of (every disk whose name is diskName)) is not 1 then ¬
            error "eject the other volume named " & diskName & " and run again"
        set theDisk to disk diskName
        if URL of theDisk is not mountURL then error "Finder doesn't see " & mountURL
        tell theDisk
            open
            set current view of container window to icon view
            set toolbar visible of container window to false
            set statusbar visible of container window to false
            set bounds of container window to {200, 120, 740, 520}
            set opts to icon view options of container window
            set arrangement of opts to not arranged
            set icon size of opts to 128
            set text size of opts to 13
            set background picture of opts to file ".background:background.tiff"
            set position of item appName of container window to {140, 135}
            set position of item "Applications" of container window to {400, 135}
            close
            open
            update without registering applications
            delay 1
            close
        end tell
    end tell
end run
APPLESCRIPT

sync
hdiutil detach "$MOUNT" -quiet
hdiutil convert -quiet "$WORK/rw.dmg" -format UDZO -imagekey zlib-level=9 -ov -o "$OUT"
echo "dmg: $OUT"
