#!/usr/bin/env bash
# M1：在 CI 上拉取 librime 预编译 xcframework（来源 imfuxiao/Hamster，MIT/BSD 等各自许可）与万象拼音 mini 方案（CC BY 4.0），
# 组装成：
#   ios/ChatCopilot/Rime/Frameworks/*.xcframework
#   ios/ChatCopilot/Rime/RimeShared/  （基础 yaml + opencc 词典 + 方案文件）
# 这些大文件不入库，每次 CI 构建前下载。
set -euo pipefail

RIME_DIR="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d)"

echo "[rime] clone Hamster (sparse: Frameworks + Resources/SharedSupport)"
git clone --depth 1 --filter=blob:none --sparse https://github.com/imfuxiao/Hamster.git "$WORK/hamster" -q
( cd "$WORK/hamster" && git sparse-checkout set Frameworks Resources/SharedSupport >/dev/null )

rm -rf "$RIME_DIR/Frameworks"
mkdir -p "$RIME_DIR/Frameworks"
cp -R "$WORK/hamster/Frameworks"/*.xcframework "$RIME_DIR/Frameworks/"
ls -la "$RIME_DIR/Frameworks"

echo "[rime] build RimeShared"
SH="$RIME_DIR/RimeShared"
rm -rf "$SH"; mkdir -p "$SH"

# 1) opencc 词典（来自 librime 官方依赖包）
cd "$WORK"
curl -fL --retry 3 -o rime-deps.tar.bz2 "https://github.com/rime/librime/releases/download/1.18.0/rime-deps-1.18.0-macOS-universal.tar.bz2"
mkdir deps && tar -xjf rime-deps.tar.bz2 -C deps
if [ -d deps/share/opencc ]; then cp -R deps/share/opencc "$SH/opencc"; fi

# 2) 基础共享配置（default.yaml / key_bindings.yaml / punctuation.yaml / symbols.yaml）
git clone --depth 1 https://github.com/imfuxiao/rime-base-shared-support.git "$WORK/base" -q
cp "$WORK/base"/*.yaml "$SH/" || true

# 3) hamster.yaml
if [ -f "$WORK/hamster/Resources/SharedSupport/hamster.yaml" ]; then
  cp "$WORK/hamster/Resources/SharedSupport/hamster.yaml" "$SH/"
fi

# 4) 万象拼音 mini 方案（含词典；zip 可能带一层目录，统一摊平到根）
curl -fL --retry 3 -o "$WORK/wanxiang-mini.zip" "https://github.com/imfuxiao/wanxiang-mini/releases/latest/download/wanxiang-mini.zip"
mkdir -p "$WORK/wx"
unzip -q -o "$WORK/wanxiang-mini.zip" -d "$WORK/wx"
( cd "$WORK/wx" && find . -type f \( -name '*.yaml' -o -name '*.lua' -o -name '*.txt' -o -name '*.dict' -o -name '*.db' \) -exec cp {} "$SH/" \; )

echo "[rime] RimeShared contents:"
ls -la "$SH" | head -50

# 5) 兜底检查
SCHEMA=$(ls "$SH"/*.schema.yaml 2>/dev/null | head -1 || true)
if [ -z "$SCHEMA" ]; then echo "[rime] 没有找到任何 .schema.yaml"; exit 1; fi
echo "[rime] schema file: $SCHEMA"
if [ ! -d "$SH/opencc" ]; then echo "[rime] 缺少 opencc 词典目录"; exit 1; fi
if ! ls "$SH"/wanxiang*.schema.yaml >/dev/null 2>&1; then
  echo "[rime] 警告：未找到 wanxiang*.schema.yaml，将使用现有方案"
fi
echo "[rime] done"
