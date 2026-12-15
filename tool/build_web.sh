#!/usr/bin/env bash
# Builds the browser version of Saarthi and copies it into courier-web, whose nginx serves it at /app/.
#
#   tool/build_web.sh ../courier-web
#
# No API_BASE_URL: in the browser the app calls the server it was opened from, so the same build works on dev and
# production. The graphics engine (canvaskit) is loaded from Google's CDN, so it is not copied (saves ~36 MB).
set -euo pipefail

web_repo="${1:?usage: tool/build_web.sh <path to courier-web>}"
dest="$web_repo/mobile-web"
flutter="${FLUTTER:-flutter}"

"$flutter" build web --release --base-href /app/ --dart-define=APP_ENV=prod

rm -rf "$dest"
mkdir -p "$dest"
rsync -a --exclude canvaskit build/web/ "$dest/"
git rev-parse --short HEAD > "$dest/REVISION"
echo "Copied $(du -sh "$dest" | cut -f1) to $dest (app revision $(cat "$dest/REVISION"))"
