#!/bin/zsh
set -euo pipefail
PROJECT_ROOT="${0:A:h:h}"
LAUNCHER_PATH="${PROJECT_ROOT:h}/启动 Sono macOS.app"
LAUNCHER_TARGET="${PROJECT_ROOT:t}/build/SONO MUSIC.app"

if [[ -L "$LAUNCHER_PATH" && "$(readlink "$LAUNCHER_PATH")" == "$LAUNCHER_TARGET" ]]; then
    print -r -- "启动入口已存在：$LAUNCHER_PATH"
elif [[ -e "$LAUNCHER_PATH" || -L "$LAUNCHER_PATH" ]]; then
    print -u2 -r -- "拒绝覆盖已有文件：$LAUNCHER_PATH"
    exit 1
else
    ln -s "$LAUNCHER_TARGET" "$LAUNCHER_PATH"
    print -r -- "已创建启动入口：$LAUNCHER_PATH"
fi
if [[ ! -x "$PROJECT_ROOT/build/SONO MUSIC.app/Contents/MacOS/SonoPlayer" ]]; then
    print -r -- "请先在原生仓库运行 zsh scripts/build.sh 构建开发应用。"
fi
