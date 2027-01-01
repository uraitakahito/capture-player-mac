#!/bin/bash
# Viewer/ が、取り込んだ時のままかを見る:
# - file の sha256 が SHA256SUMS と合う（手で触った file を止める）
# - 置いてある file が、一覧の物と lock・SHA256SUMS だけ
# - __version のバージョンが lock の tag と同じで、revision が lock の commit の頭
# - NOTICE.md が、同じ tag の build とソースの在処を言っている（取り込み直した時の直し忘れを止める）
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root/Viewer"

shasum -a 256 -c SHA256SUMS --quiet

expected=$( (cut -c67- SHA256SUMS; echo SHA256SUMS; echo viewer.lock.json) | sort)
actual=$(ls -A | sort)
if [[ "$expected" != "$actual" ]]; then
  echo "Viewer/ の file が一覧と違う:" >&2
  diff <(echo "$expected") <(echo "$actual") >&2 || true
  exit 1
fi

tag=$(sed -n 's/.*"tag": "\([^"]*\)".*/\1/p' viewer.lock.json)
version=$(sed -n 's/.*"version":"\([^"]*\)".*/\1/p' __version)
if [[ -z "$tag" || "$tag" != "$version" ]]; then
  echo "viewer.lock.json の tag '$tag' と __version のバージョン '$version' が違う" >&2
  exit 1
fi
commit=$(sed -n 's/.*"commit": "\([^"]*\)".*/\1/p' viewer.lock.json)
revision=$(sed -n 's/.*"revision":"\([^"]*\)".*/\1/p' __version)
if [[ ${#revision} -lt 7 || "$commit" != "$revision"* ]]; then
  echo "viewer.lock.json の commit '$commit' と __version の revision '$revision' が違う" >&2
  exit 1
fi
# -F: tag の中の「.」を、式でなく字として照らす
if ! grep -qF "capture-player $tag |" ../NOTICE.md || ! grep -qF "capture-player/tree/$tag>" ../NOTICE.md \
  || ! grep -qF "capture-player/blob/$tag/NOTICE.md" ../NOTICE.md; then
  echo "NOTICE.md が capture-player $tag を指していない（取り込み直したら、NOTICE.md のバージョンも直す）" >&2
  exit 1
fi
echo "Viewer/ は capture-player $tag の取り込みのまま"
