#!/bin/bash
# capture-player のビューア（build の成果の 6 file）を Viewer/ に取り込む。
#
#   scripts/update-viewer.sh <tag か、取る元の URL>
#   例: scripts/update-viewer.sh v0.7.0                  （その tag の GitHub の release に添えた build から）
#       scripts/update-viewer.sh http://127.0.0.1:8897   （動いている capture-player から）
#
# 取った物が「capture-player のその tag の build」だと言えない時は、何も書かずに止まる:
# - release の束の sha256 が、隣に添えた値と違う（tag で取る時）
# - release の束の中の file が、ふつうの file でない（tag で取る時）
# - __version のバージョンが、名指した tag と違う（tag で取る時）
# - __version のバージョンが vX.Y.Z の形でない（build の時に tag が渡らないと unknown になる）
# - __version の revision が、capture-player のその tag の commit と違う
# NOTICE.md が指すソースの在処（tag の URL）は、この照らしに依る。
# sha256 で分かるのは、壊れずに届いた事だけ（値も同じ release から取る）。誰が build したかは分からない。
# 作業の木が汚れた build かどうかまでは、バージョンの字からは分からない。
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
from=${1:?usage: scripts/update-viewer.sh <tag（vX.Y.Z）か capture-player の URL>}
repo=https://github.com/uraitakahito/capture-player
files=(index.html ui.js sw.js __version SOURCE.txt LICENSE)

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
if [[ "$from" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  archive="capture-player-viewer-$from.tar.gz"
  for f in "$archive" "$archive.sha256"; do
    curl -fsSL --max-time 60 -o "$tmp/$f" "$repo/releases/download/$from/$f"
  done
  (cd "$tmp" && shasum -a 256 -c "$archive.sha256")
  # 名を挙げて取り出す（1 つでも無ければ tar が落ちる。ほかの物が入っていても出さない）
  tar -xzf "$tmp/$archive" -C "$tmp" "${files[@]}"
  for f in "${files[@]}"; do
    if [[ -L "$tmp/$f" || ! -f "$tmp/$f" ]]; then
      echo "止めた: 束の中の $f が、ふつうの file でない" >&2
      exit 1
    fi
  done
else
  for f in "${files[@]}"; do
    curl -fsS --max-time 60 -o "$tmp/$f" "${from%/}/$f"
  done
fi

field() { sed -n "s/.*\"$1\":\"\([^\"]*\)\".*/\1/p" "$tmp/__version"; }
version=$(field version)
revision=$(field revision)
if [[ ! "$version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "止めた: __version のバージョンが tag の形でない: '$version'" >&2
  exit 1
fi
if [[ "$from" == v* && "$version" != "$from" ]]; then
  echo "止めた: $from を名指したが、__version のバージョンは '$version'" >&2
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
echo "取り込んだ: capture-player ${version} (${tagged:0:12}) → Viewer/。NOTICE.md のバージョンを合わせること"
