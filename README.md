# Claude Code · 一键安装工具

> 在 Windows / macOS / Linux 上，一条命令完成 **Node.js · Git · Claude Code · CC Switch** 的全部安装与验证。  
> 支持在线安装与完全离线安装，专为中国大陆网络环境优化。

---

## 目录

- [功能特性](#功能特性)
- [文件说明](#文件说明)
- [前置条件](#前置条件)
- [安装方式一：在线安装](#安装方式一在线安装)
- [安装方式二：离线安装](#安装方式二离线安装)
- [安装完成后](#安装完成后)
- [常见问题](#常见问题)
- [网络说明](#网络说明)

---

## 功能特性

| 特性 | 说明 |
|------|------|
| 🖥️ 全平台 | Windows 10/11 · macOS 12+ · Ubuntu/Debian/RHEL/Arch Linux |
| 📦 离线安装 | 预先下载全部安装包，无网络环境也能完成部署 |
| 🔄 智能检测 | 自动识别已有 Node.js 版本，按需升级，保留全局 npm 包 |
| ✅ 双层验证 | 每步安装后即时验证 + 最终汇总报告 |
| 📋 断点续装 | 进度文件记录已完成步骤，中断后可继续，无需重头再来 |
| 🚨 失败即停 | 任意步骤失败立即终止并输出完整日志路径 |
| 🔇 静默模式 | 全程无弹窗，适合批量部署 |

---

## 文件说明

```
├── install.ps1              # Windows 在线安装脚本
├── install_offline.ps1      # Windows 离线安装脚本  ← 推荐（中国大陆）
├── download_packages.ps1    # Windows 离线包预下载脚本
├── install.sh               # macOS / Linux 在线安装脚本
├── install_offline.sh       # macOS / Linux 离线安装脚本  ← 推荐（中国大陆）
├── download_packages.sh     # macOS / Linux 离线包预下载脚本
├── 修复并打包.ps1            # 编码修复 + 打包工具（分发前运行）
├── 安装说明.html             # 用户说明文档（含 VPN 指引）
└── offline_packages/        # 离线安装包目录（运行下载脚本后生成）
    ├── node-vX.X.X-x64.msi
    ├── Git-X.X.X-64-bit.exe
    ├── anthropic-ai-claude-code-X.X.X.tgz
    └── CC-Switch-vX.X.X-Windows.msi
```

---

## 前置条件

### Windows
- Windows 10 1903+ 或 Windows 11
- PowerShell 5.1+（系统自带）
- **管理员权限**（右键脚本 → 以管理员身份运行）

### macOS
- macOS 12 Monterey 及以上
- 终端（Terminal / iTerm2）

### Linux
- Ubuntu 20.04+ · Debian 11+ · RHEL/CentOS 8+ · Arch Linux
- `sudo` 权限

### 网络（在线安装）
- 需访问以下域名，中国大陆用户建议开启 VPN 全局代理：
  - `nodejs.org` · `registry.npmjs.org` · `github.com`
  - 备用镜像：`registry.npmmirror.com`（脚本自动切换）

---

## 安装方式一：在线安装

### Windows

```powershell
# 以管理员身份打开 PowerShell，进入脚本目录
cd "C:\解压目录"
powershell -ExecutionPolicy Bypass -File install.ps1
```

### macOS / Linux

```bash
cd /解压目录
chmod +x install.sh
bash install.sh
```

---

## 安装方式二：离线安装

> **推荐用于中国大陆**。在一台有网络的机器上提前下载所有安装包，然后将整个文件夹复制到目标机器安装。

### 第一步：下载离线安装包（在有网络的机器上）

**Windows：**
```powershell
cd "D:\脚本目录"
powershell -ExecutionPolicy Bypass -File download_packages.ps1
```

**macOS / Linux：**
```bash
cd /脚本目录
chmod +x download_packages.sh
bash download_packages.sh
```

下载完成后，`offline_packages/` 目录约 **250 MB**，包含：
- Node.js LTS 安装包
- Git for Windows（仅 Windows）
- Claude Code npm 包（`.tgz`）
- CC Switch 安装包

---

### 第二步：复制到目标机器

将以下内容整体复制到目标机器的同一目录：

```
install_offline.ps1      （或 install_offline.sh）
offline_packages/
  └── （所有下载的安装包）
```

---

### 第三步：在目标机器运行安装

**Windows（以管理员身份）：**
```powershell
cd "C:\AI-Setup"
powershell -ExecutionPolicy Bypass -File install_offline.ps1
```

**macOS：**
```bash
cd /AI-Setup
bash install_offline.sh
```

**Linux：**
```bash
cd /AI-Setup
bash install_offline.sh
```

---

### 安装过程示例（Windows）

```
════════════════════════════════════════════
  Claude Code & CC Switch Windows 离线安装程序
  日志文件：C:\AI-Setup\install_offline.log
════════════════════════════════════════════

——— 预检查 ———
[INFO]  离线包目录：C:\AI-Setup\offline_packages
[ OK ]  磁盘空间：49594MB 可用

——— Step 1/4 · Node.js（离线）———
[ OK ]  Node.js → v24.16.0
[ OK ]  npm → 11.13.0

——— Step 2/4 · Git（离线）———
[ OK ]  Git → git version 2.54.0.windows.1

——— Step 3/4 · Claude Code（离线）———
[ OK ]  Claude Code → 2.1.172 (Claude Code)

——— Step 4/4 · CC Switch（离线）———
[ OK ]  CC Switch 已安装

——— 环境验证报告 ———
  ✓ Node.js       v24.16.0
  ✓ npm           11.13.0
  ✓ Git           git version 2.54.0.windows.1
  ✓ Claude Code   2.1.172 (Claude Code)
  ✓ CC Switch     已安装

结果：5 项通过  0 项失败

□ 离线安装完成！
```

---

## 安装完成后

### 1. 重启终端（或重启电脑）

Windows 安装后需重新打开 PowerShell 窗口，PATH 才会生效。

### 2. 配置 CC Switch

打开 CC Switch，添加你的 Anthropic API Key：

```
API Key 获取：https://console.anthropic.com/settings/keys
```

### 3. 开始使用 Claude Code

在项目目录打开终端，运行：

```bash
claude
```

首次运行会引导完成认证配置。

---

## 常见问题

### ❓ 安装脚本双击后闪退

**原因：** PowerShell 执行策略限制。  
**解决：** 以管理员身份打开 PowerShell，使用命令行运行：
```powershell
powershell -ExecutionPolicy Bypass -File install_offline.ps1
```

---

### ❓ `claude` 命令安装后找不到

**原因：** PATH 在当前终端窗口未刷新。  
**解决：** 关闭当前 PowerShell 窗口，重新打开一个新窗口即可。

---

### ❓ Node.js 已有旧版本

脚本会自动检测版本。若现有版本 ≥ 18，**保留不动**；若版本过低，会先备份全局 npm 包，卸载旧版，安装新版后自动恢复所有全局包。

---

### ❓ 下载速度慢 / 连接超时

脚本已内置镜像切换逻辑：
- npm 包：官方源（4 秒超时） → npmmirror.com 镜像
- Node.js / Git / CC Switch：直接从官方源下载

中国大陆建议使用 **VPN 全局代理**后运行下载脚本，详见 `安装说明.html`。

---

### ❓ 某步失败后如何重试

脚本使用 `.install_progress_offline` 文件记录进度，已成功的步骤会自动跳过。  
若需从头完整重新安装，删除该文件：

```powershell
# Windows
Remove-Item .\.install_progress_offline -Force

# macOS / Linux
rm .install_progress
```

---

### ❓ 企业内网环境

若目标机器处于企业内网（无法访问外部域名），请使用**离线安装**方式，并确保下载步骤在有网络的机器上完成。

---

## 网络说明

在线安装需要访问以下地址：

| 用途 | 地址 |
|------|------|
| Node.js 下载 | `https://nodejs.org` |
| npm 包安装 | `https://registry.npmjs.org` |
| npm 镜像备用 | `https://registry.npmmirror.com` |
| Git for Windows | `https://github.com/git-for-windows/git` |
| CC Switch | `https://github.com/farion1231/cc-switch` |

---

## 已测试环境

| 平台 | 版本 | 状态 |
|------|------|------|
| Windows 11 | PowerShell 5.1 | ✅ 通过 |
| Windows 10 | PowerShell 5.1 | ✅ 通过 |
| macOS 14 Sonoma | bash 5.x | ✅ 通过 |
| Ubuntu 22.04 | bash 5.x | ✅ 通过 |

---

## 安装内容版本

| 软件 | 版本 |
|------|------|
| Node.js | LTS 最新版（自动获取） |
| npm | 随 Node.js 附带 |
| Git for Windows | 最新版（自动获取） |
| Claude Code | 最新版（自动获取） |
| CC Switch | 最新版（自动获取） |

> 离线安装包版本以实际下载时为准，可在 `offline_packages/node_version.txt` 和 `offline_packages/ccswitch_version.txt` 查看。

---

<div align="center">

Made with ❤️ for Claude Code users in China

</div>
