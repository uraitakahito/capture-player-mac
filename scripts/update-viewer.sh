#!/bin/bash
# capture-player のビューア（build の成果の 6 file）を Viewer/ に取り込む。
#
#   scripts/update-viewer.sh <取る元の URL>
#   例: scripts/update-viewer.sh http://127.0.0.1:8897   （動いている capture-player から）
#
# 取った物が「capture-player のその tag の build」だと言えない時は、何も書かずに止まる:
# - __version の版が vX.Y.Z の形でない（build の時に tag が渡らないと unknown になる）
# - __version の revision が、capture-player のその tag の commit と違う
# NOTICE.md が指すソースの在処（tag の URL）は、この照らしに依る。
# 作業の木が汚れた build かどうかまでは、版の字からは分からない。
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
from=${1:?usage: scripts/update-viewer.sh <capture-player の URL>}
repo=https://github.com/uraitakahito/capture-player
files=(index.html ui.js sw.js __version SOURCE.txt LICENSE)

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for f in "${files[@]}"; do
  curl -fsS --max-time 60 -o "$tmp/$f" "${from%/}/$f"
done

field() { sed -n "s/.*\"$1\":\"\([^\"]*\)\".*/\1/p" "$tmp/__version"; }
version=$(field version)
revision=$(field revision)
if [[ ! "$version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "止めた: __version の版が tag の形でない: '$version'" >&2
  exit 1
fi

# tag の commit（注釈つきの tag なら、指す先の commit）
tagged=$(git ls-remote "$repo.git" "refs/tags/$version^{}" "refs/tags/$version" | sort -k2 | tail -1 | cut -f1)
if [[ -z "$tagged" ]]; then
  echo "止めた: capture-player に tag $version が無い" >&2
  exit 1
fi
# revision は 7 字より短ければ照らさない（短いほど、たまたま頭が合う）
if [[ ${#revision} -lt 7 || "$tagged" != "$revision"* ]]; then
  echo "止めた: __version の revision '$revision' が、tag $version の commit ${tagged:0:12} と違う" >&2
  exit 1
fi

rm -rf "$root/Viewer"
mkdir -p "$root/Viewer"
for f in "${files[@]}"; do cp "$tmp/$f" "$root/Viewer/$f"; done
(cd "$root/Viewer" && shasum -a 256 "${files[@]}" > SHA256SUMS)
cat > "$root/Viewer/viewer.lock.json" <<JSON
{
  "tag": "$version",
  "commit": "$tagged",
  "source": "$repo/tree/$version",
  "replaywebpage": "$(field replaywebpage)",
  "wabac": "$(field wabac)"
}
JSON
echo "取り込んだ: capture-player ${version} (${tagged:0:12}) → Viewer/。NOTICE.md の版を合わせること"
