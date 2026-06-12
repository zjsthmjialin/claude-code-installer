#!/usr/bin/env bash
# =============================================================================
# install.sh — Claude Code + CC Switch 在线安装脚本
# 支持平台：macOS (arm64/x64) · Linux (x64/arm64, apt/dnf/pacman)
# 用法：bash install.sh
# =============================================================================
set -euo pipefail

# ──────────────────────────────────────────────────────────────────────────────
# 常量
# ──────────────────────────────────────────────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_FILE="$SCRIPT_DIR/install.log"
PROGRESS_FILE="$SCRIPT_DIR/.install_progress"
NPM_BACKUP="$SCRIPT_DIR/.npm_global_backup.json"
NODE_MIN=18
NPM_REGISTRY="https://registry.npmjs.org"
CC_FALLBACK_VER="v3.13.0"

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
# 即时验证（每步安装后调用）
# ──────────────────────────────────────────────────────────────────────────────
verify() {
  # verify "组件名" "命令" ["期望包含的字符串"]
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

# Shell 配置文件
case "$(basename "${SHELL:-bash}")" in
  zsh)  RC="$HOME/.zshrc";  PROFILE="$HOME/.zprofile" ;;
  bash) RC="$HOME/.bashrc"; PROFILE="$HOME/.bash_profile" ;;
  *)    RC="$HOME/.profile"; PROFILE="$HOME/.profile"
        warn "非标准 shell，PATH 可能需手动配置" ;;
esac

# 初始化日志
{ echo ""; echo "═══════════════════════════════════════════"; echo "  安装开始：$(_ts)"; \
  echo "  平台：${PLATFORM}/${ARCH_LABEL}  Shell：$(basename "${SHELL:-bash}")"; \
  echo "═══════════════════════════════════════════"; } >> "$LOG_FILE"

echo -e "${W}Claude Code & CC Switch 安装程序${N}"
echo -e "日志文件：${LOG_FILE}\n"

# ──────────────────────────────────────────────────────────────────────────────
# npm 源检测 & 自动降级
# ──────────────────────────────────────────────────────────────────────────────
pick_npm_registry() {
  log "检测 npm 源连通性..."
  if curl -fsSL --max-time 4 "https://registry.npmjs.org/" >/dev/null 2>&1; then
    ok "npm 官方源正常"; return
  fi
  warn "npm 官方源超时，切换到 npmmirror.com..."
  if curl -fsSL --max-time 6 "https://registry.npmmirror.com/" >/dev/null 2>&1; then
    NPM_REGISTRY="https://registry.npmmirror.com"; ok "镜像源可用：$NPM_REGISTRY"; return
  fi
  fail "npm 官方源和镜像源均无法连接\n请先确认 VPN 全局代理已开启，或改用离线安装版本：bash install_offline.sh"
}

npm_g() { npm install -g --registry "$NPM_REGISTRY" "$@"; }

# ──────────────────────────────────────────────────────────────────────────────
# nvm 工具函数
# ──────────────────────────────────────────────────────────────────────────────
load_nvm() {
  export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"
  [ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh" && return 0
  return 1
}

install_nvm() {
  if [ -s "$HOME/.nvm/nvm.sh" ]; then
    load_nvm && nvm --version >/dev/null 2>&1 && return 0
    warn "nvm 目录存在但损坏，备份后重装..."
    mv "$HOME/.nvm" "$HOME/.nvm.bak.$(date +%s)" 2>/dev/null || true
  fi
  log "安装 nvm..."
  curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.39.7/install.sh 2>>"$LOG_FILE" \
    | PROFILE=/dev/null bash >> "$LOG_FILE" 2>&1 || fail "nvm 安装失败，请检查网络"
  load_nvm || fail "nvm 安装后无法加载"
  ok "nvm 安装完成：$(nvm --version)"

  # 写入 shell 配置
  local nvm_snippet
  nvm_snippet='
# nvm — added by install.sh
export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"
[ -s "$NVM_DIR/bash_completion" ] && \. "$NVM_DIR/bash_completion"'
  grep -qF 'NVM_DIR' "$RC" 2>/dev/null      || echo "$nvm_snippet" >> "$RC"
  grep -qF 'NVM_DIR' "$PROFILE" 2>/dev/null || echo "$nvm_snippet" >> "$PROFILE"
}

# ──────────────────────────────────────────────────────────────────────────────
# Node.js 来源检测
# ──────────────────────────────────────────────────────────────────────────────
detect_node_source() {
  local p; p=$(command -v node 2>/dev/null) || { echo none; return; }
  echo "$p" | grep -q '\.nvm'                      && { echo nvm;    return; }
  echo "$p" | grep -qiE 'homebrew|Cellar'          && { echo brew;   return; }
  command -v dpkg &>/dev/null \
    && dpkg -s nodejs 2>/dev/null | grep -q 'installed' && { echo apt; return; }
  command -v rpm  &>/dev/null \
    && rpm -q nodejs 2>/dev/null | grep -q nodejs        && { echo rpm; return; }
  echo manual
}

node_is_system_dep() {
  # 判断 Node 是否被多个系统包依赖（Linux apt）
  [ "$PLATFORM" = linux ] || return 1
  command -v apt-cache &>/dev/null || return 1
  local n; n=$(apt-cache rdepends nodejs 2>/dev/null | grep -vc 'nodejs\|Reverse' || echo 0)
  [ "$n" -gt 5 ]
}

ver_ge() { [ "$(printf '%s\n' "$1" "$2" | sort -V | head -1)" = "$2" ]; }

# ══════════════════════════════════════════════════════════════════════════════
#  PRE-CHECKS
# ══════════════════════════════════════════════════════════════════════════════
step "预检查"

# 磁盘空间
log "检查磁盘空间（需 ≥ 2GB）..."
AVAIL_MB=$(df -m "$HOME" 2>/dev/null | awk 'NR==2{print $4}' || echo 99999)
[ "${AVAIL_MB:-0}" -lt 512 ] && fail "磁盘空间严重不足：${AVAIL_MB}MB，请先清理磁盘"
[ "${AVAIL_MB:-0}" -lt 2048 ] && warn "磁盘可用空间较少（${AVAIL_MB}MB），建议保持 2GB 以上"
ok "磁盘空间：${AVAIL_MB}MB 可用"

# 网络
log "检查网络连接..."
ONLINE=false
for host in nodejs.org npmjs.com github.com npmmirror.com; do
  if curl -fsSL --max-time 5 "https://$host" >/dev/null 2>&1; then
    ONLINE=true; ok "网络可达：$host"; break
  fi
done
[ "$ONLINE" = true ] || fail "无法访问任何外网地址\n请先确认 VPN 已开启（全局代理模式），或改用离线安装版本"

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
HAS_GUI=true
if [ "$PLATFORM" = linux ] && [ -z "${DISPLAY:-}" ] && [ -z "${WAYLAND_DISPLAY:-}" ]; then
  warn "未检测到图形界面；CC Switch 为桌面应用，在此环境可能无法运行"
  HAS_GUI=false
fi

# ══════════════════════════════════════════════════════════════════════════════
#  STEP 1: 包管理器
# ══════════════════════════════════════════════════════════════════════════════
step "Step 1/5 · 包管理器"
if is_done pkg_manager; then ok "包管理器 [已跳过]"; else

  if [ "$PLATFORM" = macos ]; then
    if ! command -v brew &>/dev/null; then
      log "安装 Homebrew..."
      NONINTERACTIVE=1 /bin/bash -c \
        "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" \
        >> "$LOG_FILE" 2>&1 || fail "Homebrew 安装失败"
      [ "$ARCH_LABEL" = arm64 ] && eval "$(/opt/homebrew/bin/brew shellenv)" \
        && grep -qF 'brew shellenv' "$PROFILE" 2>/dev/null \
        || echo 'eval "$(/opt/homebrew/bin/brew shellenv)"' >> "$PROFILE"
    fi
    verify "Homebrew" "brew --version | head -1" "Homebrew"
  else
    if   command -v apt-get &>/dev/null; then PKG_MGR=apt
    elif command -v dnf     &>/dev/null; then PKG_MGR=dnf
    elif command -v yum     &>/dev/null; then PKG_MGR=yum
    elif command -v pacman  &>/dev/null; then PKG_MGR=pacman
    else fail "未找到支持的包管理器（apt / dnf / yum / pacman）"; fi
    ok "包管理器：$PKG_MGR"
  fi
  mark_done pkg_manager
fi

# ══════════════════════════════════════════════════════════════════════════════
#  STEP 2: Git
# ══════════════════════════════════════════════════════════════════════════════
step "Step 2/5 · Git"
if is_done git; then ok "Git [已跳过]"; else
  if command -v git &>/dev/null; then
    ok "Git 已存在：$(git --version)"
  else
    log "安装 Git..."
    if   [ "$PLATFORM" = macos ];  then brew install git >> "$LOG_FILE" 2>&1
    elif [ "$PKG_MGR" = apt ];     then sudo apt-get update -qq >>"$LOG_FILE" 2>&1; sudo apt-get install -y git >>"$LOG_FILE" 2>&1
    elif [ "$PKG_MGR" = dnf ];     then sudo dnf install -y git >>"$LOG_FILE" 2>&1
    elif [ "$PKG_MGR" = yum ];     then sudo yum install -y git >>"$LOG_FILE" 2>&1
    elif [ "$PKG_MGR" = pacman ];  then sudo pacman -S --noconfirm git >>"$LOG_FILE" 2>&1
    fi || fail "Git 安装失败"
    verify "Git" "git --version" "git version"
  fi
  mark_done git
fi

# ══════════════════════════════════════════════════════════════════════════════
#  STEP 3: Node.js
# ══════════════════════════════════════════════════════════════════════════════
step "Step 3/5 · Node.js (≥ v${NODE_MIN})"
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
        nvm)    load_nvm; nvm deactivate 2>/dev/null||true; nvm uninstall "v$OLD_VER" >>"$LOG_FILE" 2>&1||warn "nvm uninstall 未完成（继续）" ;;
        brew)   brew uninstall --ignore-dependencies node >>"$LOG_FILE" 2>&1||warn "brew uninstall node 未完成（继续）" ;;
        apt)    sudo apt-get remove -y nodejs npm >>"$LOG_FILE" 2>&1||warn "apt remove 未完成（继续）" ;;
        rpm|dnf)sudo ${PKG_MGR:-dnf} remove -y nodejs >>"$LOG_FILE" 2>&1||warn "rpm remove 未完成（继续）" ;;
        manual|unknown)
          for p in /usr/local/bin/node /usr/local/bin/npm /usr/bin/node /usr/bin/npm; do
            [ -f "$p" ] && sudo rm -f "$p" && log "已删除：$p"
          done ;;
      esac
      ok "旧版 Node.js 已卸载"
    elif node_is_system_dep; then
      warn "Node.js 为系统级依赖，保留原版；通过 nvm 安装新版覆盖 PATH"
    fi

    # 安装 nvm + Node LTS
    install_nvm
    log "安装 Node.js 最新 LTS..."
    nvm install --lts >>"$LOG_FILE" 2>&1 || {
      # 回滚：恢复旧版
      if [ -n "$OLD_VER" ] && [ "$NODE_SRC" = nvm ]; then
        warn "新版安装失败，正在恢复旧版 v$OLD_VER..."
        nvm install "v$OLD_VER" >>"$LOG_FILE" 2>&1 || true
      fi
      fail "Node.js LTS 安装失败\n请检查网络或改用离线安装版本：bash install_offline.sh"
    }
    nvm use --lts >>"$LOG_FILE" 2>&1
    nvm alias default node >>"$LOG_FILE" 2>&1

    # 恢复全局包
    if [ -f "$NPM_BACKUP" ] && command -v python3 &>/dev/null; then
      log "恢复原有 npm 全局包..."
      python3 - <<PYEOF 2>>"$LOG_FILE" || warn "部分全局包恢复失败（不影响主要功能）"
import json, subprocess, sys
try:
    data = json.load(open('$NPM_BACKUP'))
    skip = {'npm','@anthropic-ai/claude-code','corepack'}
    pkgs = [k for k in data.get('dependencies',{}) if k not in skip]
    for p in pkgs:
        r = subprocess.run(['npm','install','-g','--registry','$NPM_REGISTRY',p],
                           capture_output=True, timeout=120)
        print('恢复:' if r.returncode==0 else '跳过:', p)
except Exception as e:
    print('恢复全局包时出现错误（已忽略）:', e)
PYEOF
    fi
  fi

  load_nvm || true
  # 即时验证
  verify "Node.js" "node -v" "^v[1-9][0-9]"
  NODE_MAJ=$(node -v | sed 's/v//' | cut -d. -f1)
  [ "$NODE_MAJ" -ge "$NODE_MIN" ] || fail "Node.js 版本仍不满足：$(node -v)，需要 v${NODE_MIN}+"
  verify "npm" "npm -v" "[0-9]"
  mark_done nodejs
fi

# ══════════════════════════════════════════════════════════════════════════════
#  STEP 4: Claude Code
# ══════════════════════════════════════════════════════════════════════════════
step "Step 4/5 · Claude Code"
if is_done claude; then ok "Claude Code [已跳过]"; else
  pick_npm_registry
  load_nvm || true

  if command -v claude &>/dev/null; then
    log "Claude Code 已存在，升级到最新版..."
    npm update -g --registry "$NPM_REGISTRY" @anthropic-ai/claude-code >>"$LOG_FILE" 2>&1 || {
      warn "update 失败，重新安装..."
      npm uninstall -g @anthropic-ai/claude-code >>"$LOG_FILE" 2>&1 || true
      npm_g @anthropic-ai/claude-code >>"$LOG_FILE" 2>&1 \
        || fail "Claude Code 重装失败，请检查网络或改用离线版本"
    }
  else
    log "安装 Claude Code..."
    npm_g @anthropic-ai/claude-code >>"$LOG_FILE" 2>&1 || {
      warn "首次安装失败，清理缓存后重试..."
      npm cache clean --force >>"$LOG_FILE" 2>&1 || true
      npm_g @anthropic-ai/claude-code >>"$LOG_FILE" 2>&1 \
        || fail "Claude Code 安装失败\n请确认 VPN 已开启，或改用离线版本：bash install_offline.sh"
    }
  fi

  hash -r 2>/dev/null || true
  # 即时验证
  verify "Claude Code" "claude --version" "."
  mark_done claude
fi

# ══════════════════════════════════════════════════════════════════════════════
#  STEP 5: CC Switch
# ══════════════════════════════════════════════════════════════════════════════
step "Step 5/5 · CC Switch"
if is_done ccswitch; then ok "CC Switch [已跳过]"; else

  if [ "$PLATFORM" = macos ]; then
    if brew list --cask cc-switch &>/dev/null 2>&1; then
      log "CC Switch 已安装，检查更新..."
      brew upgrade --cask cc-switch >>"$LOG_FILE" 2>&1 || ok "已是最新版"
    else
      log "安装 CC Switch..."
      brew install --cask cc-switch >>"$LOG_FILE" 2>&1 \
        || fail "CC Switch 安装失败（Homebrew Cask）"
    fi
    # 即时验证
    { ls /Applications/CC\ Switch.app 2>/dev/null || brew list --cask cc-switch &>/dev/null; } \
      || fail "CC Switch 安装后未找到应用"
    ok "CC Switch → 已安装"

  else  # Linux
    log "获取 CC Switch 最新版本..."
    REL_JSON="$(curl -fsSL --max-time 15 \
      -H "User-Agent: install-script/1.0" \
      "https://api.github.com/repos/farion1231/cc-switch/releases/latest" 2>>"$LOG_FILE")" \
      || { warn "GitHub API 失败，使用备用版本 $CC_FALLBACK_VER"; REL_JSON="{\"tag_name\":\"$CC_FALLBACK_VER\",\"assets\":[]}"; }

    get_url() { echo "$REL_JSON" | grep '"browser_download_url"' | grep "$1" | head -1 \
                 | sed 's/.*"browser_download_url": "\(.*\)".*/\1/'; }
    CC_DONE=false

    # apt → .deb
    if [ "$CC_DONE" = false ] && command -v apt-get &>/dev/null; then
      U="$(get_url '\.deb"')"; [ -n "$U" ] && {
        log "下载 .deb..."; curl -fsSL --max-time 120 -o /tmp/cc-switch.deb "$U" >>"$LOG_FILE" 2>&1 \
          || fail "CC Switch .deb 下载失败"
        sudo dpkg -i /tmp/cc-switch.deb >>"$LOG_FILE" 2>&1 \
          || sudo apt-get install -f -y >>"$LOG_FILE" 2>&1 || fail "CC Switch .deb 安装失败"
        rm -f /tmp/cc-switch.deb; CC_DONE=true; }
    fi
    # rpm
    if [ "$CC_DONE" = false ] && (command -v dnf &>/dev/null || command -v rpm &>/dev/null); then
      U="$(get_url '\.rpm"')"; [ -n "$U" ] && {
        log "下载 .rpm..."; curl -fsSL --max-time 120 -o /tmp/cc-switch.rpm "$U" >>"$LOG_FILE" 2>&1 \
          || fail "CC Switch .rpm 下载失败"
        if command -v dnf &>/dev/null; then
          sudo dnf install -y /tmp/cc-switch.rpm >>"$LOG_FILE" 2>&1
        else sudo rpm -i /tmp/cc-switch.rpm >>"$LOG_FILE" 2>&1; fi || fail "CC Switch .rpm 安装失败"
        rm -f /tmp/cc-switch.rpm; CC_DONE=true; }
    fi
    # AppImage fallback
    if [ "$CC_DONE" = false ]; then
      U="$(get_url '\.AppImage"')"; [ -n "$U" ] || fail "CC Switch：未找到任何可用安装包"
      mkdir -p "$HOME/.local/bin"
      log "下载 AppImage..."; curl -fsSL --max-time 120 -o "$HOME/.local/bin/cc-switch.AppImage" "$U" \
        >>"$LOG_FILE" 2>&1 || fail "CC Switch AppImage 下载失败"
      chmod +x "$HOME/.local/bin/cc-switch.AppImage"
      grep -qF '.local/bin' "$RC" 2>/dev/null \
        || echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$RC"
      CC_DONE=true
    fi

    # 即时验证
    { command -v cc-switch &>/dev/null || [ -f "$HOME/.local/bin/cc-switch.AppImage" ] \
      || dpkg -s cc-switch &>/dev/null 2>&1 || rpm -q cc-switch &>/dev/null 2>&1; } \
      || fail "CC Switch 安装后未能验证"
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
    || { printf "  ${R}✗${N} %-24s 未找到\n" "$label";          _raw "REPORT ✗ $label";    FAIL_N=$((FAIL_N+1)); }
}

chk "Node.js"     "node -v"
chk "npm"         "npm -v"
chk "Git"         "git --version"
chk "Claude Code" "claude --version"
if [ "$PLATFORM" = macos ]; then
  chk "CC Switch" "brew list --cask cc-switch 2>/dev/null && echo installed"
else
  chk "CC Switch" "command -v cc-switch 2>/dev/null || ([ -f $HOME/.local/bin/cc-switch.AppImage ] && echo installed)"
fi

echo ""
echo -e "  结果：${G}${PASS} 项通过${N}  ${R}${FAIL_N} 项失败${N}"
echo ""

_raw "REPORT SUMMARY: PASS=$PASS FAIL=$FAIL_N"

if [ "$FAIL_N" -eq 0 ]; then
  echo -e "${G}${W}✅ 全部安装完成！${N}"
  echo ""
  echo -e "  下一步："
  echo -e "  1. ${W}重新打开终端${N}（或执行 source ${RC}）"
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
