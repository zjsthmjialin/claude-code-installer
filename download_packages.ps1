#Requires -Version 5.0
<#
.SYNOPSIS
    离线安装包预下载脚本 (Windows)
.DESCRIPTION
    在有网络（或已连接 VPN）的 Windows 机器上运行一次，
    将所有平台安装包下载到 offline_packages\ 目录。
    之后将整个文件夹（脚本 + offline_packages\）复制到目标机器执行离线安装。
    用法：powershell -ExecutionPolicy Bypass -File download_packages.ps1
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$PkgDir    = Join-Path $ScriptDir 'offline_packages'
$LogFile   = Join-Path $ScriptDir 'download.log'

# ─── 日志 ─────────────────────────────────────────────────────────────────────
function _Ts  { Get-Date -Format 'yyyy-MM-dd HH:mm:ss' }
function _Raw { param($m) "[$(_Ts)] $m" | Out-File -Append -Encoding UTF8 $LogFile }
function L-Info { param($m) Write-Host "[INFO]  $m" -ForegroundColor Cyan;   _Raw "INFO  $m" }
function L-Ok   { param($m) Write-Host "[ OK ]  $m" -ForegroundColor Green;  _Raw "OK    $m" }
function L-Warn { param($m) Write-Host "[WARN]  $m" -ForegroundColor Yellow; _Raw "WARN  $m" }
function L-Step { param($m) Write-Host "`n=== $m ===" -ForegroundColor White; _Raw ">>> $m" }
function L-Fail { param($m) Write-Host "[FAIL]  $m" -ForegroundColor Red;    _Raw "FAIL  $m"; exit 1 }

New-Item -ItemType Directory -Path $PkgDir -Force | Out-Null
_Raw ('=' * 50)
_Raw "  下载开始：$(_Ts)"
_Raw ('=' * 50)

Write-Host "Claude Code 离线包下载工具 (Windows)" -ForegroundColor White
Write-Host "下载目录：$PkgDir"
Write-Host "日志文件：$LogFile`n"

# ─── 下载辅助函数（跳过已存在文件）─────────────────────────────────────────
function Download-File {
    param([string]$Url, [string]$Dest)
    $name = Split-Path $Dest -Leaf
    if ((Test-Path $Dest) -and (Get-Item $Dest).Length -gt 0) {
        L-Ok "已存在，跳过：$name"
        return
    }
    L-Info "下载：$name"
    L-Info "  从：$Url"
    try {
        $tmp = $Dest + '.tmp'
        $wc = New-Object System.Net.WebClient
        $wc.DownloadFile($Url, $tmp)
        Move-Item $tmp $Dest -Force
        $sz = [math]::Round((Get-Item $Dest).Length / 1MB, 2)
        L-Ok "完成：$name  ($sz MB)"
        _Raw "DOWNLOADED $name $sz MB"
    } catch {
        if (Test-Path ($Dest + '.tmp')) { Remove-Item ($Dest + '.tmp') -Force }
        L-Fail "下载失败：$name`n  URL: $Url`n  错误: $_"
    }
}

# ─── 1. Node.js 最新 LTS ──────────────────────────────────────────────────────
L-Step "1/4  Node.js LTS (Windows x64)"
try {
    $nodeIndex = Invoke-RestMethod 'https://nodejs.org/dist/index.json' -TimeoutSec 30
    $ltsEntry  = $nodeIndex | Where-Object { $_.lts } | Select-Object -First 1
    $nodeVer   = $ltsEntry.version
} catch {
    L-Warn "无法获取版本列表，使用默认版本 v22.3.0"
    $nodeVer = 'v22.3.0'
}
L-Info "Node.js LTS：$nodeVer"
$nodeVer | Set-Content (Join-Path $PkgDir 'node_version.txt') -Encoding UTF8

$nodeBase = "https://nodejs.org/dist/$nodeVer"
Download-File "$nodeBase/node-$nodeVer-x64.msi"            (Join-Path $PkgDir "node-$nodeVer-x64.msi")
Download-File "$nodeBase/SHASUMS256.txt"                    (Join-Path $PkgDir 'SHASUMS256.txt')

# ─── 2. Git for Windows ───────────────────────────────────────────────────────
L-Step "2/4  Git for Windows"
try {
    $gitRel = Invoke-RestMethod 'https://api.github.com/repos/git-for-windows/git/releases/latest' `
              -Headers @{'User-Agent'='download-script'} -TimeoutSec 20
    $gitAsset = $gitRel.assets | Where-Object { $_.name -match '64-bit\.exe$' -and $_.name -notmatch 'Portable' } |
                Select-Object -First 1
    if ($gitAsset) {
        Download-File $gitAsset.browser_download_url (Join-Path $PkgDir $gitAsset.name)
    } else {
        L-Warn "未找到 Git 下载链接，跳过"
    }
} catch {
    L-Warn "Git 下载链接获取失败（GitHub API 限流？），跳过：$_"
}

# ─── 3. Claude Code npm 包 ────────────────────────────────────────────────────
L-Step "3/4  Claude Code npm 包"

# 优先：如果本机已有 npm，直接 npm pack（最可靠）
$npmCmd = Get-Command npm -ErrorAction SilentlyContinue
if ($npmCmd) {
    L-Info "检测到 npm，使用 npm pack 下载..."
    Push-Location $PkgDir
    try {
        $oldTgz = Get-ChildItem -Filter 'anthropic-ai-claude-code-*.tgz' -ErrorAction SilentlyContinue
        if ($oldTgz) { Remove-Item $oldTgz.FullName -Force }

        # 尝试官方源，失败则换镜像
        $reg = 'https://registry.npmjs.org'
        try {
            Invoke-WebRequest "$reg/" -TimeoutSec 5 -UseBasicParsing | Out-Null
        } catch {
            L-Warn "npm 官方源超时，切换到 npmmirror.com"
            $reg = 'https://registry.npmmirror.com'
        }
        npm pack @anthropic-ai/claude-code --registry $reg 2>&1 | Out-File -Append $LogFile
        if ($LASTEXITCODE -ne 0) { throw "npm pack 失败" }
        L-Ok "Claude Code 包已打包"
    } catch {
        L-Warn "npm pack 失败，改用直接下载：$_"
        # fallback 到直接下载
        $ccMeta = Invoke-RestMethod 'https://registry.npmjs.org/@anthropic-ai/claude-code/latest' -TimeoutSec 20
        $tgzUrl = $ccMeta.dist.tarball
        $tgzName = "anthropic-ai-claude-code-$($ccMeta.version).tgz"
        Download-File $tgzUrl (Join-Path $PkgDir $tgzName)
    }
    Pop-Location
} else {
    # 无 npm：直接从 npm registry 下载 tgz
    L-Info "本机无 npm，直接从 npm registry 下载 tgz..."
    try {
        # 尝试官方源
        $reg = 'https://registry.npmjs.org'
        try {
            Invoke-WebRequest "$reg/" -TimeoutSec 5 -UseBasicParsing | Out-Null
        } catch {
            L-Warn "npm 官方源超时，切换到 npmmirror.com"
            $reg = 'https://registry.npmmirror.com'
        }
        $ccMeta = Invoke-RestMethod "$reg/@anthropic-ai/claude-code/latest" -TimeoutSec 20
        $tgzUrl  = $ccMeta.dist.tarball
        $tgzName = "anthropic-ai-claude-code-$($ccMeta.version).tgz"
        Download-File $tgzUrl (Join-Path $PkgDir $tgzName)
    } catch {
        L-Fail "Claude Code 下载失败：$_`n请确认 VPN 全局代理已开启"
    }
}

# ─── 4. CC Switch (Windows) ───────────────────────────────────────────────────
L-Step "4/4  CC Switch (Windows)"
try {
    $ccRel = Invoke-RestMethod 'https://api.github.com/repos/farion1231/cc-switch/releases/latest' `
             -Headers @{'User-Agent'='download-script'} -TimeoutSec 20
    $ccTag = $ccRel.tag_name
    L-Info "CC Switch：$ccTag"
    $ccTag | Set-Content (Join-Path $PkgDir 'ccswitch_version.txt') -Encoding UTF8

    # 优先 MSI，备选 EXE
    $msiAsset = $ccRel.assets | Where-Object { $_.name -match '\.msi$' } | Select-Object -First 1
    $exeAsset = $ccRel.assets | Where-Object { $_.name -match '\.exe$' } | Select-Object -First 1

    if ($msiAsset) {
        Download-File $msiAsset.browser_download_url (Join-Path $PkgDir $msiAsset.name)
    } elseif ($exeAsset) {
        Download-File $exeAsset.browser_download_url (Join-Path $PkgDir $exeAsset.name)
    } else {
        L-Warn "未找到 CC Switch Windows 安装包，跳过"
    }
} catch {
    L-Warn "CC Switch 下载链接获取失败（GitHub API 限流？）：$_"
    L-Warn "请手动下载：https://ccswitch.io/download"
}

# ─── 校验 Node.js 包完整性 ───────────────────────────────────────────────────
L-Step "校验 Node.js 包完整性"
$shaFile = Join-Path $PkgDir 'SHASUMS256.txt'
$msiFile = Join-Path $PkgDir "node-$nodeVer-x64.msi"
if ((Test-Path $shaFile) -and (Test-Path $msiFile)) {
    $expected = (Get-Content $shaFile | Where-Object { $_ -match "node-$nodeVer-x64\.msi" }) -split '\s+' | Select-Object -First 1
    if ($expected) {
        $actual = (Get-FileHash $msiFile -Algorithm SHA256).Hash.ToLower()
        if ($actual -eq $expected.ToLower()) {
            L-Ok "Node.js MSI 校验通过"
        } else {
            L-Warn "Node.js MSI 校验失败，文件可能损坏，建议重新下载"
            _Raw "CHECKSUM MISMATCH: expected=$expected actual=$actual"
        }
    } else {
        L-Warn "SHASUMS256.txt 中未找到对应条目，跳过校验"
    }
} else {
    L-Warn "校验文件或 MSI 不存在，跳过"
}

# ─── 汇总 ────────────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "=== 下载完成 ===" -ForegroundColor Green
Write-Host ""
Write-Host "已下载文件：" -ForegroundColor White
Get-ChildItem $PkgDir | Where-Object { -not $_.PSIsContainer } |
    ForEach-Object { Write-Host ("  {0,-55} {1,8} KB" -f $_.Name, [math]::Round($_.Length/1KB,1)) }

$total = [math]::Round((Get-ChildItem $PkgDir | Measure-Object Length -Sum).Sum / 1MB, 1)
Write-Host ""
Write-Host "  总大小：$total MB" -ForegroundColor Cyan
Write-Host ""
Write-Host "下一步：" -ForegroundColor White
Write-Host "  1. 将整个文件夹（脚本 + offline_packages\）复制到目标机器"
Write-Host "  2. 在目标机器运行：powershell -ExecutionPolicy Bypass -File install_offline.ps1"
Write-Host ""
Write-Host "下载日志：$LogFile"
Write-Host ""
Write-Host "按任意键退出..."
$null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
