#!/usr/bin/env bash
# =============================================================================
# install_offline.sh — Claude Code + CC Switch 离线安装脚本
# 平台：macOS (arm64/x64) · Linux (x64/arm64)
#
# 前提条件：先在有网络的机器上执行 download_packages.sh，
#           将 offline_packages/ 目录一并拷贝到本机，再运行本脚本。
# 用法：bash install_offline.sh
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PKG_DIR="$SCRIPT_DIR/offline_packages"
LOG_FILE="$SCRIPT_DIR/install_offline.log"
PROGRESS_FILE="$SCRIPT_DIR/.install_progress_offline"
NPM_BACKUP="$SCRIPT_DIR/.npm_global_backup.json"
NODE_MIN=18

# ──────────────────────────────────────────────────────────────────────────────
# 颜色（非 TTY 时自动禁用）
# ──────────────────────────────────────────────────────────────────────────────
if [ -t 1 ]; then
  R='\033[0;31m' G='\033[0;32m' Y='\033[1;33m' B='\033[0;34m' W='\033[1m' N='\033[0m'
else
  R='' G='' Y='' B='' W='' N=''
fi

# ──────────────────────────────────────────────────────────────────────────────
# 日志
# ──────────────────────────────────────────────────────────────────────────────
_ts()  { date '+%Y-%m-%d %H:%M:%S'; }
_raw() { echo "[$(_ts)] $*" >> "$LOG_FILE"; }
log()  { echo -e "${B}[INFO]${N}  $*"; _raw "INFO  $*"; }
ok()   { echo -e "${G}[ OK ]${N}  $*"; _raw "OK    $*"; }
warn() { echo -e "${Y}[WARN]${N}  $*"; _raw "WARN  $*"; }
step() { echo -e "\n${W}━━━ $* ━━━${N}"; _raw ""; _raw ">>> STEP: $*"; }

fail() {
  local msg="$1"
  echo -e "\n${R}${W}❌ 安装失败：${msg}${N}" | tee -a "$LOG_FILE" >&2
  if [ -f "$LOG_FILE" ]; then
    echo -e "\n${Y}━━━ 日志末尾（最近 40 行）━━━${N}" >&2
    tail -40 "$LOG_FILE" >&2
    echo -e "\n${Y}━━━ 完整日志文件路径 ━━━${N}" >&2
    echo -e "${W}${LOG_FILE}${N}" >&2
  fi
  echo -e "\n${Y}提示：修复问题后可重新运行脚本，已完成的步骤将自动跳过。${N}" >&2
  exit 1
}

# ──────────────────────────────────────────────────────────────────────────────
# 进度追踪（续装支持）
# ──────────────────────────────────────────────────────────────────────────────
is_done()  { grep -q "^${1}=done$" "$PROGRESS_FILE" 2>/dev/null; }
mark_done() {
  { grep -v "^${1}=" "$PROGRESS_FILE" 2>/dev/null || true; echo "${1}=done"; } \
    > "${PROGRESS_FILE}.tmp" && mv "${PROGRESS_FILE}.tmp" "$PROGRESS_FILE"
  _raw "DONE  $1"
}

# ──────────────────────────────────────────────────────────────────────────────
# 即时验证
# ──────────────────────────────────────────────────────────────────────────────
verify() {
  local name="$1" cmd="$2" expect="${3:-}"
  local out
  out=$(eval "$cmd" 2>&1) || fail "验证失败：$name 安装后命令无法执行\n  命令：$cmd\n  输出：$out"
  if [ -n "$expect" ] && ! echo "$out" | grep -qE "$expect"; then
    fail "验证失败：$name 版本不满足要求\n  期望：$expect\n  实际：$out"
  fi
  ok "$name → $out"
  _raw "VERIFY OK  $name: $out"
}

# ──────────────────────────────────────────────────────────────────────────────
# 检测 OS / 架构
# ──────────────────────────────────────────────────────────────────────────────
OS="$(uname -s)"; ARCH="$(uname -m)"
case "$OS" in Darwin) PLATFORM=macos ;; Linux) PLATFORM=linux ;; *) fail "不支持的操作系统：$OS" ;; esac
case "$ARCH" in x86_64) ARCH_LABEL=x64 ;; arm64|aarch64) ARCH_LABEL=arm64 ;; *) fail "不支持的架构：$ARCH" ;; esac

# Rosetta2 检测：Intel shell 跑在 Apple Silicon 上
if [ "$PLATFORM" = macos ] && [ "$ARCH_LABEL" = x64 ]; then
  if sysctl -n hw.optional.arm64 2>/dev/null | grep -q 1; then
    ARCH_LABEL=arm64; log "检测到 Rosetta2，真实架构为 arm64"
  fi
fi

# ──────────────────────────────────────────────────────────────────────────────
# 辅助：版本比较
# ──────────────────────────────────────────────────────────────────────────────
ver_ge() { [ "$(printf '%s\n' "$1" "$2" | sort -V | head -1)" = "$2" ]; }

# ──────────────────────────────────────────────────────────────────────────────
# Node.js 来源检测
# ──────────────────────────────────────────────────────────────────────────────
detect_node_source() {
  local p; p=$(command -v node 2>/dev/null) || { echo none; return; }
  echo "$p" | grep -q '\.nvm'                             && { echo nvm;    return; }
  echo "$p" | grep -qiE 'homebrew|Cellar'                 && { echo brew;   return; }
  command -v dpkg &>/dev/null \
    && dpkg -s nodejs 2>/dev/null | grep -q 'installed'   && { echo apt;    return; }
  command -v rpm  &>/dev/null \
    && rpm -q nodejs 2>/dev/null | grep -q nodejs          && { echo rpm;    return; }
  echo manual
}

node_is_system_dep() {
  [ "$PLATFORM" = linux ] || return 1
  command -v apt-cache &>/dev/null || return 1
  local n; n=$(apt-cache rdepends nodejs 2>/dev/null | grep -vc 'nodejs\|Reverse' || echo 0)
  [ "$n" -gt 5 ]
}

load_nvm() {
  export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"
  [ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh" && return 0
  return 1
}

# ──────────────────────────────────────────────────────────────────────────────
# 初始化日志
# ──────────────────────────────────────────────────────────────────────────────
{ echo ""; echo "═══════════════════════════════════════════"; echo "  离线安装开始：$(_ts)"; \
  echo "  平台：${PLATFORM}/${ARCH_LABEL}  Shell：$(basename "${SHELL:-bash}")"; \
  echo "═══════════════════════════════════════════"; } >> "$LOG_FILE"

echo -e "${W}Claude Code & CC Switch 离线安装程序${N}"
echo -e "日志文件：${LOG_FILE}\n"

# ──────────────────────────────────────────────────────────────────────────────
# 预检查
# ──────────────────────────────────────────────────────────────────────────────
step "预检查"

# offline_packages 目录
if [ ! -d "$PKG_DIR" ]; then
  fail "未找到 offline_packages/ 目录：$PKG_DIR\n请先在有网络的机器上运行 download_packages.sh，然后将整个文件夹拷贝到本机"
fi
log "离线包目录：$PKG_DIR"

# 磁盘空间
AVAIL_MB=$(df -m "$HOME" 2>/dev/null | awk 'NR==2{print $4}' || echo 99999)
[ "${AVAIL_MB:-0}" -lt 512 ] && fail "磁盘空间不足：${AVAIL_MB}MB，请先清理磁盘"
[ "${AVAIL_MB:-0}" -lt 2048 ] && warn "磁盘可用空间较少（${AVAIL_MB}MB），建议保持 2GB 以上"
ok "磁盘空间：${AVAIL_MB}MB 可用"

# sudo
if [ "$PLATFORM" = macos ] || [ "$(id -u)" != "0" ]; then
  log "检查 sudo 权限..."
  if ! sudo -n true 2>/dev/null; then
    warn "需要 sudo 密码（输入后 15 分钟内不再提示）"
    sudo -v || fail "无法获取 sudo 权限"
  fi
  ok "sudo 权限正常"
fi

# GUI 检测（Linux headless 提示）
if [ "$PLATFORM" = linux ] && [ -z "${DISPLAY:-}" ] && [ -z "${WAYLAND_DISPLAY:-}" ]; then
  warn "未检测到图形界面；CC Switch 为桌面应用，在此环境可能无法运行"
fi

# ══════════════════════════════════════════════════════════════════════════════
#  STEP 1: Node.js（离线）
# ══════════════════════════════════════════════════════════════════════════════
step "Step 1/4 · Node.js（离线）"
if is_done nodejs; then ok "Node.js [已跳过]"; else
  load_nvm || true
  NODE_SRC="$(detect_node_source)"
  log "Node.js 来源：$NODE_SRC"

  NEED_NODE=true; OLD_VER=""
  if command -v node &>/dev/null; then
    OLD_VER="$(node -v | sed 's/v//')"
    OLD_MAJ="$(echo "$OLD_VER" | cut -d. -f1)"
    if ver_ge "$OLD_MAJ" "$NODE_MIN"; then
      ok "Node.js 已满足：v$OLD_VER"; NEED_NODE=false
    else
      warn "Node.js v$OLD_VER < v$NODE_MIN，需升级"
    fi
  fi

  if [ "$NEED_NODE" = true ]; then
    # 备份全局包
    if [ -n "$OLD_VER" ] && command -v npm &>/dev/null; then
      log "备份 npm 全局包清单..."
      npm list -g --depth=0 --json 2>/dev/null > "$NPM_BACKUP" || true
      ok "全局包已备份：$NPM_BACKUP"
    fi

    # 卸载旧版（系统依赖除外）
    if [ -n "$OLD_VER" ] && ! node_is_system_dep; then
      log "卸载旧版 Node.js（$NODE_SRC / v$OLD_VER）..."
      case "$NODE_SRC" in
        nvm)
          load_nvm
          nvm deactivate 2>/dev/null || true
          nvm uninstall "v$OLD_VER" >>"$LOG_FILE" 2>&1 || warn "nvm uninstall 未完成（继续）"
          ;;
        brew)
          brew uninstall --ignore-dependencies node >>"$LOG_FILE" 2>&1 || warn "brew uninstall 未完成（继续）"
          ;;
        apt)
          sudo apt-get remove -y nodejs npm >>"$LOG_FILE" 2>&1 || warn "apt remove 未完成（继续）"
          ;;
        rpm)
          sudo rpm -e nodejs >>"$LOG_FILE" 2>&1 || warn "rpm remove 未完成（继续）"
          ;;
        manual|*)
          for p in /usr/local/bin/node /usr/local/bin/npm /usr/bin/node /usr/bin/npm; do
            [ -f "$p" ] && sudo rm -f "$p" && log "已删除：$p"
          done
          ;;
      esac
      ok "旧版 Node.js 已处理"
    elif node_is_system_dep; then
      warn "Node.js 为系统级依赖（有 >5 个系统包依赖它），保留原版，新版覆盖 PATH"
    fi

    # 安装 Node.js（从离线包）
    install_node_offline() {
      if [ "$PLATFORM" = macos ]; then
        # 优先匹配架构，否则取第一个
        local pkg
        pkg="$(ls "$PKG_DIR"/node-*-darwin-${ARCH_LABEL}.pkg 2>/dev/null | head -1 \
             || ls "$PKG_DIR"/node-*-darwin-*.pkg 2>/dev/null | head -1 || true)"
        [ -z "$pkg" ] && fail "未找到 Node.js .pkg 包\n  目录：$PKG_DIR\n  期望：node-*-darwin-*.pkg"
        log "安装 Node.js 从 $(basename "$pkg")..."
        sudo installer -pkg "$pkg" -target / >> "$LOG_FILE" 2>&1 \
          || fail "Node.js .pkg 安装失败\n  包：$pkg"
        # 刷新 PATH
        export PATH="/usr/local/bin:/usr/bin:/bin:$PATH"

      elif [ "$PLATFORM" = linux ]; then
        local tar_file
        tar_file="$(ls "$PKG_DIR"/node-*-linux-${ARCH_LABEL}.tar.xz 2>/dev/null | head -1 \
                  || ls "$PKG_DIR"/node-*-linux-*.tar.xz 2>/dev/null | head -1 || true)"
        [ -z "$tar_file" ] && fail "未找到 Node.js tar.xz 包\n  目录：$PKG_DIR\n  期望：node-*-linux-*.tar.xz"
        log "解压 Node.js 从 $(basename "$tar_file")..."
        sudo tar -xf "$tar_file" -C /usr/local --strip-components=1 >> "$LOG_FILE" 2>&1 \
          || fail "Node.js tar 解压失败\n  包：$tar_file"
        # 修复 npm 全局包权限（避免 EACCES）
        sudo chown -R "$(id -u):$(id -g)" "$(npm config get prefix 2>/dev/null || echo /usr/local)" \
          2>/dev/null || true
      fi
    }

    install_node_offline

    # 如果 nvm 已存在，让 nvm 接管新版（以便后续 nvm use）
    if load_nvm 2>/dev/null; then
      nvm alias default "$(node -v)" >>"$LOG_FILE" 2>&1 || true
    fi

    # 恢复全局包（仅恢复非 Node 内置、非 claude-code 的包）
    if [ -f "$NPM_BACKUP" ] && command -v python3 &>/dev/null; then
      log "恢复原有 npm 全局包（跳过 Claude Code，稍后单独安装）..."
      python3 - <<'PYEOF' 2>>"$LOG_FILE" || warn "部分全局包恢复失败（不影响主要功能）"
import json, subprocess
try:
    import sys, os
    backup = os.environ.get('NPM_BACKUP_PATH', '')
    data = json.load(open(backup)) if backup else {}
    skip = {'npm', '@anthropic-ai/claude-code', 'corepack', 'npx'}
    pkgs = [k for k in data.get('dependencies', {}) if k not in skip]
    for p in pkgs:
        r = subprocess.run(['npm', 'install', '-g', p],
                           capture_output=True, timeout=120)
        print('恢复:' if r.returncode == 0 else '跳过(离线):', p, file=sys.stderr)
except Exception as e:
    print('恢复全局包时出现错误（已忽略）:', e, file=sys.stderr)
PYEOF
    fi
  fi  # end NEED_NODE

  # 即时验证
  hash -r 2>/dev/null || true
  verify "Node.js" "node -v" "^v[1-9][0-9]"
  NODE_MAJ=$(node -v | sed 's/v//' | cut -d. -f1)
  [ "$NODE_MAJ" -ge "$NODE_MIN" ] || fail "Node.js 版本仍不满足：$(node -v)，需要 v${NODE_MIN}+"
  verify "npm" "npm -v" "[0-9]"
  mark_done nodejs
fi

# ══════════════════════════════════════════════════════════════════════════════
#  STEP 2: Git（Git 在 macOS/Linux 离线包中不含，检查并给出提示）
# ══════════════════════════════════════════════════════════════════════════════
step "Step 2/4 · Git"
if is_done git; then ok "Git [已跳过]"; else
  if command -v git &>/dev/null; then
    ok "Git 已存在：$(git --version)"
  else
    warn "未找到 Git（离线包中不含 macOS/Linux 版 Git）"
    if [ "$PLATFORM" = macos ]; then
      warn "macOS 上可通过 Xcode Command Line Tools 安装 Git："
      warn "  xcode-select --install"
      warn "Claude Code 依赖 Git，请安装后重新运行本脚本"
      fail "Git 未安装，安装中止"
    else
      warn "请使用系统包管理器手动安装 Git，例如："
      warn "  Ubuntu/Debian：sudo apt-get install -y git"
      warn "  CentOS/RHEL：  sudo yum install -y git"
      warn "安装后重新运行本脚本"
      fail "Git 未安装，安装中止"
    fi
  fi
  mark_done git
fi

# ══════════════════════════════════════════════════════════════════════════════
#  STEP 3: Claude Code（离线，从 npm tgz）
# ══════════════════════════════════════════════════════════════════════════════
step "Step 3/4 · Claude Code（离线）"
if is_done claude; then ok "Claude Code [已跳过]"; else
  load_nvm || true
  hash -r 2>/dev/null || true

  CC_TGZ="$(ls "$PKG_DIR"/anthropic-ai-claude-code-*.tgz 2>/dev/null | head -1 || true)"
  [ -z "$CC_TGZ" ] && fail "未找到 Claude Code 安装包\n  目录：$PKG_DIR\n  期望：anthropic-ai-claude-code-*.tgz\n  解决：在有 npm 的机器上执行：cd offline_packages && npm pack @anthropic-ai/claude-code"

  log "安装 Claude Code 从 $(basename "$CC_TGZ")..."

  if command -v claude &>/dev/null; then
    log "检测到已有版本，先卸载旧版..."
    npm uninstall -g @anthropic-ai/claude-code >>"$LOG_FILE" 2>&1 || true
  fi

  npm install -g "$CC_TGZ" >>"$LOG_FILE" 2>&1 \
    || fail "Claude Code 安装失败\n  包：$CC_TGZ\n  请检查 Node.js 版本和 npm 权限"

  hash -r 2>/dev/null || true
  verify "Claude Code" "claude --version" "."
  mark_done claude
fi

# ══════════════════════════════════════════════════════════════════════════════
#  STEP 4: CC Switch（离线）
# ══════════════════════════════════════════════════════════════════════════════
step "Step 4/4 · CC Switch（离线）"
if is_done ccswitch; then ok "CC Switch [已跳过]"; else

  if [ "$PLATFORM" = macos ]; then
    # 检查是否已安装
    CC_APP_EXISTING="$(ls -d /Applications/CC\ Switch*.app /Applications/CCSwitch*.app 2>/dev/null | head -1 || true)"
    if [ -n "$CC_APP_EXISTING" ]; then
      ok "CC Switch 已安装：$CC_APP_EXISTING"
    else
      CC_DMG="$(ls "$PKG_DIR"/CC*.dmg "$PKG_DIR"/cc-switch*.dmg 2>/dev/null | head -1 || true)"
      [ -z "$CC_DMG" ] && fail "未找到 CC Switch DMG 包\n  目录：$PKG_DIR\n  期望：CC*.dmg 或 cc-switch*.dmg"

      log "挂载 $(basename "$CC_DMG")..."
      MOUNT_POINT="$(hdiutil attach "$CC_DMG" -nobrowse -quiet 2>>"$LOG_FILE" | tail -1 | awk '{print $NF}')" \
        || fail "DMG 挂载失败：$CC_DMG"

      APP="$(find "$MOUNT_POINT" -name "*.app" -maxdepth 2 2>/dev/null | head -1 || true)"
      if [ -z "$APP" ]; then
        hdiutil detach "$MOUNT_POINT" -quiet 2>/dev/null || true
        fail "DMG 中未找到 .app 文件\n  挂载点：$MOUNT_POINT"
      fi

      log "复制 $(basename "$APP") 到 /Applications/..."
      cp -R "$APP" /Applications/ >> "$LOG_FILE" 2>&1 \
        || fail "复制 .app 失败（权限不足？）\n  源：$APP"
      hdiutil detach "$MOUNT_POINT" -quiet 2>>"$LOG_FILE" || true
      ok "CC Switch 已安装：/Applications/$(basename "$APP")"
    fi

    # 即时验证
    ls -d /Applications/CC*.app /Applications/CCSwitch*.app 2>/dev/null | head -1 \
      | grep -q '.app' || fail "CC Switch 安装后未找到 .app 文件"

  else  # Linux
    # 检查是否已安装
    if command -v cc-switch &>/dev/null 2>&1 \
       || dpkg -s cc-switch &>/dev/null 2>&1 \
       || rpm -q cc-switch &>/dev/null 2>&1 \
       || [ -f "$HOME/.local/bin/cc-switch.AppImage" ]; then
      ok "CC Switch 已安装"
    else
      CC_DEB="$(ls "$PKG_DIR"/cc-switch*.deb "$PKG_DIR"/CC*.deb 2>/dev/null | head -1 || true)"
      CC_RPM="$(ls "$PKG_DIR"/cc-switch*.rpm "$PKG_DIR"/CC*.rpm 2>/dev/null | head -1 || true)"
      CC_AI="$(ls "$PKG_DIR"/CC*.AppImage "$PKG_DIR"/cc-switch*.AppImage 2>/dev/null | head -1 || true)"
      CC_DONE=false

      if [ -n "$CC_DEB" ] && command -v dpkg &>/dev/null; then
        log "安装 CC Switch 从 $(basename "$CC_DEB")..."
        sudo dpkg -i "$CC_DEB" >>"$LOG_FILE" 2>&1 \
          || sudo apt-get install -f -y >>"$LOG_FILE" 2>&1 \
          || fail "CC Switch .deb 安装失败"
        CC_DONE=true
      fi

      if [ "$CC_DONE" = false ] && [ -n "$CC_RPM" ] && command -v rpm &>/dev/null; then
        log "安装 CC Switch 从 $(basename "$CC_RPM")..."
        if command -v dnf &>/dev/null; then
          sudo dnf install -y "$CC_RPM" >>"$LOG_FILE" 2>&1 || fail "CC Switch .rpm 安装失败"
        else
          sudo rpm -i "$CC_RPM" >>"$LOG_FILE" 2>&1 || fail "CC Switch .rpm 安装失败"
        fi
        CC_DONE=true
      fi

      if [ "$CC_DONE" = false ] && [ -n "$CC_AI" ]; then
        mkdir -p "$HOME/.local/bin"
        log "安装 CC Switch AppImage..."
        cp "$CC_AI" "$HOME/.local/bin/cc-switch.AppImage" \
          || fail "复制 AppImage 失败"
        chmod +x "$HOME/.local/bin/cc-switch.AppImage"

        # 写入 PATH（如果尚未配置）
        case "$(basename "${SHELL:-bash}")" in
          zsh)  RC="$HOME/.zshrc" ;;
          bash) RC="$HOME/.bashrc" ;;
          *)    RC="$HOME/.profile" ;;
        esac
        grep -qF '.local/bin' "$RC" 2>/dev/null \
          || echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$RC"
        export PATH="$HOME/.local/bin:$PATH"
        ok "CC Switch AppImage → $HOME/.local/bin/cc-switch.AppImage"
        CC_DONE=true
      fi

      [ "$CC_DONE" = false ] && fail "未找到任何 CC Switch 安装包\n  目录：$PKG_DIR\n  期望：cc-switch*.deb / *.rpm / *.AppImage"
    fi

    # 即时验证
    { command -v cc-switch &>/dev/null \
      || dpkg -s cc-switch &>/dev/null 2>&1 \
      || rpm -q cc-switch &>/dev/null 2>&1 \
      || [ -f "$HOME/.local/bin/cc-switch.AppImage" ]; } \
      || fail "CC Switch 安装后验证失败"
    ok "CC Switch → 已安装"
  fi

  mark_done ccswitch
fi

# ══════════════════════════════════════════════════════════════════════════════
#  最终验证报告
# ══════════════════════════════════════════════════════════════════════════════
step "环境验证报告"
echo ""
PASS=0; FAIL_N=0

chk() {
  local label="$1" cmd="$2"
  local out; out=$(eval "$cmd" 2>/dev/null | head -1) && [ -n "$out" ] \
    && { printf "  ${G}✓${N} %-24s %s\n" "$label" "$out"; _raw "REPORT ✓ $label: $out"; PASS=$((PASS+1)); } \
    || { printf "  ${R}✗${N} %-24s 未找到\n" "$label";         _raw "REPORT ✗ $label";   FAIL_N=$((FAIL_N+1)); }
}

chk "Node.js"     "node -v"
chk "npm"         "npm -v"
chk "Git"         "git --version"
chk "Claude Code" "claude --version"
if [ "$PLATFORM" = macos ]; then
  chk "CC Switch" "ls -d /Applications/CC*.app /Applications/CCSwitch*.app 2>/dev/null | head -1 | xargs echo"
else
  chk "CC Switch" "command -v cc-switch 2>/dev/null || ([ -f \"$HOME/.local/bin/cc-switch.AppImage\" ] && echo installed) || dpkg -s cc-switch 2>/dev/null | grep '^Version'"
fi

echo ""
echo -e "  结果：${G}${PASS} 项通过${N}  ${R}${FAIL_N} 项失败${N}"
echo ""

_raw "REPORT SUMMARY: PASS=$PASS FAIL=$FAIL_N"

if [ "$FAIL_N" -eq 0 ]; then
  echo -e "${G}${W}✅ 离线安装完成！${N}"
  echo ""
  echo -e "  下一步："
  echo -e "  1. ${W}重新打开终端${N}（使新 PATH 生效）"
  echo -e "  2. 打开 ${W}CC Switch${N}，配置 API Key"
  echo -e "  3. 在项目目录执行 ${W}claude${N} 开始使用"
  echo ""
  echo -e "  📄 安装日志：${LOG_FILE}"
  # 清理进度文件
  rm -f "$PROGRESS_FILE"
else
  echo -e "${Y}⚠️  部分组件验证失败，请查看上方日志${N}"
  echo -e "  📄 完整日志：${LOG_FILE}"
  exit 1
fi
