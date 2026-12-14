#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
echo "🐾 正在使用 SwiftPM 编译并启动「点点与悠悠」原生 macOS 桌宠..."
swift run PetDuo
