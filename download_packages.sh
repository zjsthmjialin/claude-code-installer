#!/usr/bin/env bash
# =============================================================================
# download_packages.sh — 离线安装包预下载脚本
# 在有网络的机器上运行一次，将所有平台安装包下载到 offline_packages/ 目录。
# 之后将整个文件夹（脚本 + offline_packages/）复制到目标机器执行离线安装。
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PKG_DIR="$SCRIPT_DIR/offline_packages"
LOG="$SCRIPT_DIR/download.log"
mkdir -p "$PKG_DIR"

R='\033[0;31m' G='\033[0;32m' Y='\033[1;33m' B='\033[0;34m' W='\033[1m' N='\033[0m'
ts()   { date '+%Y-%m-%d %H:%M:%S'; }
raw()  { echo "[$(ts)] $*" >> "$LOG"; }
log()  { echo -e "${B}[INFO]${N}  $*"; raw "INFO  $*"; }
ok()   { echo -e "${G}[ OK ]${N}  $*"; raw "OK    $*"; }
warn() { echo -e "${Y}[WARN]${N}  $*"; raw "WARN  $*"; }
step() { echo -e "\n${W}━━━ $* ━━━${N}"; raw ">>> $*"; }
fail() { echo -e "${R}❌ 失败：$*${N}"; raw "FAIL $*"; exit 1; }

dl() {
  local url="$1" dest="$2"
  local name; name="$(basename "$dest")"
  if [ -f "$dest" ] && [ -s "$dest" ]; then ok "已存在，跳过：$name"; return; fi
  log "下载：$name"
  curl -fsSL --retry 3 --retry-delay 2 --max-time 300 \
    --progress-bar -o "$dest" "$url" 2>>"$LOG" || fail "下载失败：$url"
  local sz; sz=$(du -sh "$dest" 2>/dev/null | cut -f1)
  ok "完成：$name ($sz)"
  raw "DOWNLOADED $name $sz"
}

# ──────────────────────────────────────────────────────────────────────────────
# 获取 Node.js 最新 LTS 版本号
# ──────────────────────────────────────────────────────────────────────────────
step "获取 Node.js 最新 LTS 版本"
NODE_VER="$(curl -fsSL https://nodejs.org/dist/index.json 2>>"$LOG" \
  | python3 -c "import json,sys; d=json.load(sys.stdin); print(next(x['version'] for x in d if x['lts']))" \
  2>/dev/null)" || NODE_VER="v22.3.0"
log "Node.js LTS：$NODE_VER"

# 保存版本号供离线脚本读取
echo "$NODE_VER" > "$PKG_DIR/node_version.txt"

# ──────────────────────────────────────────────────────────────────────────────
# Node.js 各平台安装包
# ──────────────────────────────────────────────────────────────────────────────
step "Node.js 安装包"
BASE="https://nodejs.org/dist/${NODE_VER}"
dl "$BASE/node-${NODE_VER}-darwin-arm64.pkg"   "$PKG_DIR/node-${NODE_VER}-darwin-arm64.pkg"
dl "$BASE/node-${NODE_VER}-darwin-x64.pkg"     "$PKG_DIR/node-${NODE_VER}-darwin-x64.pkg"
dl "$BASE/node-${NODE_VER}-linux-x64.tar.xz"   "$PKG_DIR/node-${NODE_VER}-linux-x64.tar.xz"
dl "$BASE/node-${NODE_VER}-linux-arm64.tar.xz" "$PKG_DIR/node-${NODE_VER}-linux-arm64.tar.xz"
dl "$BASE/node-${NODE_VER}-x64.msi"            "$PKG_DIR/node-${NODE_VER}-x64.msi"

# SHASUMS（用于完整性校验）
dl "$BASE/SHASUMS256.txt" "$PKG_DIR/SHASUMS256.txt"

# ──────────────────────────────────────────────────────────────────────────────
# Git（Windows 用）
# ──────────────────────────────────────────────────────────────────────────────
step "Git for Windows"
GIT_REL="$(curl -fsSL -H "User-Agent: download-script" \
  https://api.github.com/repos/git-for-windows/git/releases/latest 2>>"$LOG")"
GIT_EXE_URL="$(echo "$GIT_REL" | python3 -c "
import json,sys
d=json.load(sys.stdin)
url=next((a['browser_download_url'] for a in d['assets']
          if '64-bit.exe' in a['name'] and 'Portable' not in a['name']),'')
print(url)")"
[ -n "$GIT_EXE_URL" ] && dl "$GIT_EXE_URL" "$PKG_DIR/$(basename "$GIT_EXE_URL")" \
  || warn "Git for Windows 下载链接获取失败"

# ──────────────────────────────────────────────────────────────────────────────
# Claude Code npm 包
# ──────────────────────────────────────────────────────────────────────────────
step "Claude Code npm 包"
if ! command -v npm &>/dev/null; then
  warn "npm 未找到，Claude Code 包将在目标机器上通过 Node.js 安装后补打"
  warn "也可在有 npm 的机器上运行：cd $PKG_DIR && npm pack @anthropic-ai/claude-code"
else
  cd "$PKG_DIR"
  rm -f anthropic-ai-claude-code-*.tgz 2>/dev/null || true
  log "打包 @anthropic-ai/claude-code..."
  npm pack @anthropic-ai/claude-code >>"$LOG" 2>&1 || fail "npm pack 失败，请检查网络"
  ok "Claude Code 包已打包"
  cd "$SCRIPT_DIR"
fi

# ──────────────────────────────────────────────────────────────────────────────
# CC Switch 各平台安装包
# ──────────────────────────────────────────────────────────────────────────────
step "CC Switch 安装包"
CC_REL="$(curl -fsSL -H "User-Agent: download-script" \
  https://api.github.com/repos/farion1231/cc-switch/releases/latest 2>>"$LOG")" \
  || { warn "GitHub API 失败，跳过 CC Switch 下载"; CC_REL=''; }

if [ -n "$CC_REL" ]; then
  CC_TAG="$(echo "$CC_REL" | python3 -c "import json,sys; print(json.load(sys.stdin)['tag_name'])" 2>/dev/null || echo '')"
  log "CC Switch：$CC_TAG"
  echo "$CC_TAG" > "$PKG_DIR/ccswitch_version.txt"

  get_asset() {
    echo "$CC_REL" | python3 -c "
import json,sys,re
d=json.load(sys.stdin)
pat=re.compile('$1')
hits=[a['browser_download_url'] for a in d['assets'] if pat.search(a['name'])]
print(hits[0] if hits else '')" 2>/dev/null
  }

  for pattern in '\.dmg$' '\.deb$' '\.rpm$' '\.AppImage$' '\.msi$'; do
    u="$(get_asset "$pattern")"
    [ -n "$u" ] && dl "$u" "$PKG_DIR/$(basename "$u")" || true
  done
  # Windows .exe (setup)
  u="$(get_asset 'setup.*\.exe$|_.*\.exe$')"
  [ -n "$u" ] && dl "$u" "$PKG_DIR/$(basename "$u")" || true
fi

# ──────────────────────────────────────────────────────────────────────────────
# nvm 安装脚本（离线备用）
# ──────────────────────────────────────────────────────────────────────────────
step "nvm 安装脚本"
dl "https://raw.githubusercontent.com/nvm-sh/nvm/v0.39.7/install.sh" \
   "$PKG_DIR/nvm-install.sh"

# ──────────────────────────────────────────────────────────────────────────────
# SHA256 校验（Node.js 包）
# ──────────────────────────────────────────────────────────────────────────────
step "校验 Node.js 包完整性"
if [ -f "$PKG_DIR/SHASUMS256.txt" ] && command -v sha256sum &>/dev/null; then
  cd "$PKG_DIR"
  # 只校验已下载的 node 包
  grep -E "node-${NODE_VER}-(darwin|linux|x64)" SHASUMS256.txt | \
    while IFS= read -r line; do
      fname="$(echo "$line" | awk '{print $2}' | sed 's|^./||')"
      [ -f "$fname" ] && echo "$line" | sha256sum -c - 2>>"$LOG" && ok "校验通过：$fname" || warn "校验失败或文件不存在：$fname"
    done
  cd "$SCRIPT_DIR"
elif command -v shasum &>/dev/null && [ -f "$PKG_DIR/SHASUMS256.txt" ]; then
  cd "$PKG_DIR"
  grep -E "node-${NODE_VER}-(darwin|linux|x64)" SHASUMS256.txt | \
    while IFS= read -r line; do
      fname="$(echo "$line" | awk '{print $2}' | sed 's|^./||')"
      [ -f "$fname" ] && shasum -a 256 -c <(echo "$line") 2>>"$LOG" && ok "校验通过：$fname" || warn "校验失败或文件不存在：$fname"
    done
  cd "$SCRIPT_DIR"
else
  warn "未找到 sha256sum/shasum，跳过完整性校验"
fi

# ──────────────────────────────────────────────────────────────────────────────
# 汇总
# ──────────────────────────────────────────────────────────────────────────────
step "下载完成"
echo ""
echo -e "${W}已下载文件列表：${N}"
ls -lh "$PKG_DIR" | awk 'NR>1{printf "  %-50s %s\n", $NF, $5}'
echo ""
TOTAL="$(du -sh "$PKG_DIR" | cut -f1)"
echo -e "${G}✅ 总大小：${TOTAL}${N}"
echo ""
echo "下一步："
echo "  1. 将整个文件夹（脚本 + offline_packages/）复制到目标机器"
echo "  2. macOS/Linux：bash install_offline.sh"
echo "  3. Windows：powershell -ExecutionPolicy Bypass -File install_offline.ps1"
echo ""
echo "📄 下载日志：$LOG"
