#!/bin/bash
# Run this on your Mac after copying everything onto the drive, and again after any update.
#   bash system/prepare-drive-mac.sh /Volumes/VAULT
#
# It: checks the drive is exFAT, stops Spotlight from writing to it, strips macOS quarantine flags,
# removes the hidden ._ files macOS leaves on exFAT, makes the launchers executable,
# and writes SHA256SUMS.txt so you can check later that nothing was corrupted or changed.

set -euo pipefail
DRIVE="${1:-}"
if [ -z "$DRIVE" ] || [ ! -d "$DRIVE" ]; then
  echo "Usage: bash prepare-drive-mac.sh /Volumes/YOUR_DRIVE"; exit 1
fi
cd "$DRIVE"

FS=$(diskutil info "$DRIVE" | awk -F: '/File System Personality/ {gsub(/^ +/, "", $2); print $2}')
echo "File system: ${FS:-unknown}"
case "$FS" in
  *ExFAT*|*exFAT*) ;;
  *) echo "WARNING: the drive should be exFAT so it works on both Mac and Windows (and holds files over 4 GB)." ;;
esac

echo "Turning off Spotlight indexing on the drive..."
touch .metadata_never_index
sudo mdutil -i off "$DRIVE" >/dev/null 2>&1 || true

echo "Removing quarantine flags and other extended attributes..."
xattr -cr "$DRIVE" 2>/dev/null || true

echo "Removing macOS ._ files..."
dot_clean -m "$DRIVE" 2>/dev/null || true
find "$DRIVE" -name '._*' -type f -delete 2>/dev/null || true

echo "Making launchers executable..."
chmod +x START-Mac.command START-Linux.sh bin/llamafile.exe bin/mac-*/* bin/linux-*/* 2>/dev/null || true

echo "Writing SHA256SUMS.txt (this reads every file, so it takes a while on a full drive)..."
find . -type f \
  ! -name SHA256SUMS.txt ! -path './system/state.js' ! -name '.metadata_never_index' \
  ! -path './.Spotlight-V100/*' ! -path './.fseventsd/*' ! -path './.Trashes/*' \
  -print0 | sort -z | xargs -0 shasum -a 256 > SHA256SUMS.txt
echo "  $(wc -l < SHA256SUMS.txt | tr -d ' ') files listed."

echo
echo "Done. To check the drive later:"
echo "  Mac:     cd \"$DRIVE\" && shasum -a 256 -c --quiet SHA256SUMS.txt"
echo "  Windows: right-click system\\verify-windows.ps1 > Run with PowerShell"
echo "Eject the drive from Finder before unplugging it."
