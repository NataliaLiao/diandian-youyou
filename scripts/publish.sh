#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo '用法：scripts/publish.sh 1.0.1' >&2; exit 1; }
[[ -z "$(git status --porcelain)" ]] || { echo '请先提交所有修改。' >&2; exit 1; }
REPO=NataliaLiao/diandian-youyou
case "$(git remote get-url --push origin)" in
  "https://github.com/$REPO"|"https://github.com/$REPO.git"|"git@github.com:$REPO.git") ;;
  *) echo "请确认 origin 指向 $REPO，已停止发布。" >&2; exit 1 ;;
esac
[[ "$(gh repo view "$REPO" --json visibility --jq .visibility)" == PUBLIC ]]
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
  --notes '支持 macOS 13 及以上。图片纸条需双方在线并安装图片版。安装和更新方法见仓库首页。' \
  "${ASSETS[@]}"
gh release edit "$TAG" --repo "$REPO" --draft=false --latest
