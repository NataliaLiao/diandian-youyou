#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo '用法：scripts/publish.sh 1.0.1' >&2; exit 1; }
[[ -z "$(git status --porcelain)" ]] || { echo '请先提交所有修改。' >&2; exit 1; }
REPO=tomato-tmd/diandian-youyou
[[ "$(gh repo view "$REPO" --json visibility --jq .visibility)" == PRIVATE ]]
TAG="v$VERSION"
if git rev-parse --verify "refs/tags/$TAG" >/dev/null 2>&1; then
  echo "版本 $TAG 已存在，请使用新版本号。" >&2
  exit 1
fi
./scripts/test.sh
./scripts/test-sync.sh
./scripts/test-short-pairing.sh
APP_VERSION="$VERSION" scripts/build-app.sh --universal
git push origin HEAD:main
git tag "$TAG"
git push origin "$TAG"
ASSETS=(dist/PetDuo-macOS-universal.zip dist/SHA256SUMS.txt dist/install.sh)
if [[ -f dist/点点与悠悠.dmg ]]; then ASSETS+=(dist/点点与悠悠.dmg); fi
gh release create "$TAG" --repo "$REPO" --verify-tag --draft --title "点点与悠悠 $TAG" \
  --notes 'macOS 13+；Apple Silicon / Intel。首次打开请查看 README。' \
  "${ASSETS[@]}"
gh release edit "$TAG" --repo "$REPO" --draft=false --latest
