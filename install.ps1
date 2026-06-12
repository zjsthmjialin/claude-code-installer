#Requires -Version 5.0
<#
.SYNOPSIS  Claude Code + CC Switch 在线安装脚本 (Windows)
.DESCRIPTION
    自动安装：Git · Node.js LTS · Claude Code · CC Switch
    含 Node 版本检测/升级、npm 镜像降级、两层验证、失败即停+日志显示、续装支持
.NOTES  用法：powershell -ExecutionPolicy Bypass -File install.ps1
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ──────────────────────────────────────────────────────────────────────────────
# 常量
# ──────────────────────────────────────────────────────────────────────────────
$ScriptDir    = Split-Path -Parent $MyInvocation.MyCommand.Path
$LogFile      = Join-Path $ScriptDir 'install.log'
$ProgressFile = Join-Path $ScriptDir '.install_progress'
$NpmBackup    = Join-Path $ScriptDir '.npm_global_backup.json'
$NodeMin      = 18
$NpmRegistry  = 'https://registry.npmjs.org'
$CcFallback   = 'v3.13.0'

# ──────────────────────────────────────────────────────────────────────────────
# 日志
# ──────────────────────────────────────────────────────────────────────────────
function TS { Get-Date -Format 'yyyy-MM-dd HH:mm:ss' }
function Raw { param($m) Add-Content -Path $LogFile -Value "[$( TS )] $m" }
function Log  { param($m) Write-Host "[INFO]  $m" -ForegroundColor Cyan;   Raw "INFO  $m" }
function OK   { param($m) Write-Host "[ OK ]  $m" -ForegroundColor Green;  Raw "OK    $m" }
function Warn { param($m) Write-Host "[WARN]  $m" -ForegroundColor Yellow; Raw "WARN  $m" }
function Step { param($m) Write-Host "`n━━━ $m ━━━" -ForegroundColor White; Raw ""; Raw ">>> STEP: $m" }

function Fail {
    param($m)
    Write-Host "`n❌ 安装失败：$m" -ForegroundColor Red
    Raw "FAIL  $m"
    if (Test-Path $LogFile) {
        Write-Host "`n━━━ 日志末尾（最近 40 行）━━━" -ForegroundColor Yellow
        Get-Content $LogFile -Tail 40 | Write-Host -ForegroundColor DarkGray
        Write-Host "`n━━━ 完整日志文件路径 ━━━" -ForegroundColor Yellow
        Write-Host $LogFile -ForegroundColor White
    }
    Write-Host "`n提示：修复问题后可重新运行脚本，已完成步骤将自动跳过。" -ForegroundColor Yellow
    exit 1
}

# ──────────────────────────────────────────────────────────────────────────────
# 进度追踪
# ──────────────────────────────────────────────────────────────────────────────
function IsDone  { param($k) (Test-Path $ProgressFile) -and ((Get-Content $ProgressFile) -match "^${k}=done$") }
function MarkDone { param($k)
    $lines = if (Test-Path $ProgressFile) { Get-Content $ProgressFile | Where-Object { $_ -notmatch "^${k}=" } } else { @() }
    $lines + "${k}=done" | Set-Content $ProgressFile
    Raw "DONE  $k"
}

# ──────────────────────────────────────────────────────────────────────────────
# 即时验证
# ──────────────────────────────────────────────────────────────────────────────
function Verify {
    param($name, $cmd, $expect = '')
    try {
        $out = (Invoke-Expression $cmd 2>&1 | Select-Object -First 1)
        if (-not $out) { Fail "验证失败：$name 安装后命令无输出 ($cmd)" }
        if ($expect -and $out -notmatch $expect) { Fail "验证失败：$name 输出不符合预期`n  期望：$expect`n  实际：$out" }
        OK "$name → $out"
        Raw "VERIFY OK  ${name}: $out"
    } catch { Fail "验证失败：$name ($cmd)`n$_" }
}

# ──────────────────────────────────────────────────────────────────────────────
# PATH 刷新
# ──────────────────────────────────────────────────────────────────────────────
function RefreshPath {
    $env:PATH = [Environment]::GetEnvironmentVariable('PATH','Machine') + ';' +
                [Environment]::GetEnvironmentVariable('PATH','User')
}

# ──────────────────────────────────────────────────────────────────────────────
# npm 源检测
# ──────────────────────────────────────────────────────────────────────────────
function PickNpmRegistry {
    Log "检测 npm 源连通性..."
    $ok = $false
    try { Invoke-WebRequest -Uri 'https://registry.npmjs.org/' -TimeoutSec 4 -UseBasicParsing | Out-Null; $ok=$true } catch {}
    if ($ok) { OK "npm 官方源正常"; return }
    Warn "npm 官方源超时，切换到 npmmirror.com..."
    try { Invoke-WebRequest -Uri 'https://registry.npmmirror.com/' -TimeoutSec 6 -UseBasicParsing | Out-Null; $ok=$true } catch {}
    if ($ok) { $script:NpmRegistry = 'https://registry.npmmirror.com'; OK "镜像源可用：$NpmRegistry"; return }
    Fail "npm 官方源和镜像源均无法连接`n请先确认 VPN 全局代理已开启，或改用离线安装版本：install_offline.ps1"
}

function NpmG { npm install -g --registry $NpmRegistry $args }

# ──────────────────────────────────────────────────────────────────────────────
# Node 检测工具
# ──────────────────────────────────────────────────────────────────────────────
function DetectNodeSource {
    $nodeCmd = Get-Command node -ErrorAction SilentlyContinue
    $p = if ($nodeCmd) { $nodeCmd.Source } else { $null }
    if (-not $p) { return 'none' }
    if ($p -match 'nvm')          { return 'nvm-win' }
    if ($p -match 'Chocolatey')   { return 'choco' }
    # winget / MSI 安装路径
    return 'msi'
}

function VersionGE { param($v,$min)
    try { return ([Version]$v) -ge ([Version]$min) } catch { return $false }
}

# ──────────────────────────────────────────────────────────────────────────────
# 初始化日志
# ──────────────────────────────────────────────────────────────────────────────
@('',('=' * 50),"  安装开始：$(TS)","  平台：Windows",('=' * 50),'') | Add-Content $LogFile

# ──────────────────────────────────────────────────────────────────────────────
# 自提权
# ──────────────────────────────────────────────────────────────────────────────
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Log "以管理员身份重新启动..."
    Start-Process powershell -ArgumentList "-ExecutionPolicy Bypass -File `"$($MyInvocation.MyCommand.Path)`"" -Verb RunAs
    exit
}
OK "管理员权限已确认"

Write-Host "Claude Code & CC Switch 安装程序 (Windows)" -ForegroundColor White
Write-Host "日志文件：$LogFile`n"

# ══════════════════════════════════════════════════════════════════════════════
#  PRE-CHECKS
# ══════════════════════════════════════════════════════════════════════════════
Step "预检查"

# 磁盘空间
Log "检查磁盘空间..."
$drive = Split-Path -Qualifier $env:SystemDrive
$disk  = Get-PSDrive ($drive.TrimEnd(':')) -ErrorAction SilentlyContinue
if ($disk -and $disk.Free -lt 512MB) { Fail "磁盘空间严重不足：$([math]::Round($disk.Free/1MB))MB，请先清理" }
if ($disk -and $disk.Free -lt 2GB)   { Warn "磁盘空间较少：$([math]::Round($disk.Free/1GB,1))GB，建议保持 2GB 以上" }
OK "磁盘空间充足"

# 网络
Log "检查网络连接..."
$online = $false
foreach ($h in @('nodejs.org','npmjs.com','github.com','npmmirror.com')) {
    try { Invoke-WebRequest "https://$h" -TimeoutSec 5 -UseBasicParsing | Out-Null; $online=$true; OK "网络可达：$h"; break } catch {}
}
if (-not $online) { Fail "无法访问任何外网地址`n请先确认 VPN 已开启（全局代理模式）或改用离线安装版本" }

# winget
Log "检查 winget..."
$hasWinget = $false
try { $wv = winget --version 2>$null; if ($wv) { $hasWinget=$true; OK "winget $wv" } } catch {}
if (-not $hasWinget) {
    Log "尝试安装 winget（AppInstaller）..."
    try {
        $msix = "$env:TEMP\AppInstaller.msixbundle"
        Invoke-WebRequest 'https://aka.ms/getwinget' -OutFile $msix -UseBasicParsing
        Add-AppxPackage $msix
        $hasWinget = $true; OK "winget 安装完成"
    } catch { Warn "winget 安装失败，将尝试直接下载安装包" }
}

# ══════════════════════════════════════════════════════════════════════════════
#  STEP 1: Git
# ══════════════════════════════════════════════════════════════════════════════
Step "Step 1/4 · Git"
if (IsDone 'git') { OK "Git [已跳过]" } else {
    if (Get-Command git -ErrorAction SilentlyContinue) {
        OK "Git 已存在：$(git --version)"
    } else {
        Log "安装 Git..."
        if ($hasWinget) {
            winget install --id Git.Git -e --silent --accept-package-agreements --accept-source-agreements 2>&1 | Add-Content $LogFile
        } else {
            # 直接下载
            Log "下载 Git 安装包..."
            $gitApi = (Invoke-RestMethod 'https://api.github.com/repos/git-for-windows/git/releases/latest' -Headers @{'User-Agent'='install-script'})
            $gitExe = ($gitApi.assets | Where-Object { $_.name -match '64-bit\.exe$' -and $_.name -notmatch 'Portable' })[0].browser_download_url
            $gitTmp = "$env:TEMP\git-setup.exe"
            Invoke-WebRequest $gitExe -OutFile $gitTmp -UseBasicParsing
            Start-Process $gitTmp '/VERYSILENT /NORESTART /SP-' -Wait
            Remove-Item $gitTmp -Force -ErrorAction SilentlyContinue
        }
        RefreshPath
        Verify 'Git' 'git --version' 'git version'
    }
    MarkDone 'git'
}

# ══════════════════════════════════════════════════════════════════════════════
#  STEP 2: Node.js
# ══════════════════════════════════════════════════════════════════════════════
Step "Step 2/4 · Node.js (≥ v$NodeMin)"
if (IsDone 'nodejs') { OK "Node.js [已跳过]" } else {
    RefreshPath
    $nodeSrc = DetectNodeSource
    Log "Node.js 来源：$nodeSrc"
    $needNode = $true; $oldVer = ''

    if (Get-Command node -ErrorAction SilentlyContinue) {
        $oldVer = (node -v 2>$null).TrimStart('v')
        $oldMaj = ($oldVer -split '\.')[0]
        if (VersionGE $oldMaj "$NodeMin") { OK "Node.js 已满足：v$oldVer"; $needNode = $false }
        else { Warn "Node.js v$oldVer < v$NodeMin，需升级" }
    }

    if ($needNode) {
        # 备份全局包
        if ($oldVer -and (Get-Command npm -ErrorAction SilentlyContinue)) {
            Log "备份 npm 全局包..."
            npm list -g --depth=0 --json 2>$null | Set-Content $NpmBackup
            OK "全局包已备份：$NpmBackup"
        }

        # 卸载旧版
        if ($oldVer) {
            Log "卸载旧版 Node.js ($nodeSrc / v$oldVer)..."
            switch ($nodeSrc) {
                'nvm-win' { nvm uninstall $oldVer 2>&1 | Add-Content $LogFile }
                'choco'   { choco uninstall nodejs -y 2>&1 | Add-Content $LogFile }
                default   {
                    if ($hasWinget) { winget uninstall --id OpenJS.NodeJS --silent 2>&1 | Add-Content $LogFile }
                    else {
                        # MSI 卸载
                        $nodeUninstall = Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall' |
                            Where-Object { $p = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue; $p -and $p.PSObject.Properties['DisplayName'] -and $p.DisplayName -match 'Node.js' } |
                            Select-Object -First 1
                        if ($nodeUninstall) {
                            $guid = (Get-ItemProperty $nodeUninstall.PSPath).UninstallString -replace '.*/I\{|\}.*',''
                            Start-Process msiexec.exe "/x {$guid} /quiet /norestart" -Wait 2>&1 | Add-Content $LogFile
                        }
                    }
                }
            }
            OK "旧版 Node.js 已卸载"
        }

        # 安装 Node LTS
        Log "安装 Node.js 最新 LTS..."
        $nodeOk = $false
        if ($hasWinget) {
            $r = winget install --id OpenJS.NodeJS.LTS -e --silent --accept-package-agreements --accept-source-agreements 2>&1
            $r | Add-Content $LogFile
            $nodeOk = ($LASTEXITCODE -eq 0)
        }
        if (-not $nodeOk) {
            # 直接下载 MSI
            Log "通过官网下载 Node.js MSI..."
            try {
                $nodeIndex = Invoke-RestMethod 'https://nodejs.org/dist/index.json'
                $lts = ($nodeIndex | Where-Object { $_.lts })[0].version
            } catch { $lts = 'v22.3.0' }  # fallback
            $msiUrl = "https://nodejs.org/dist/$lts/node-$lts-x64.msi"
            $msiTmp = "$env:TEMP\node-setup.msi"
            Invoke-WebRequest $msiUrl -OutFile $msiTmp -UseBasicParsing 2>&1 | Add-Content $LogFile
            Start-Process msiexec.exe "/i `"$msiTmp`" /quiet /norestart ADDLOCAL=ALL" -Wait
            Remove-Item $msiTmp -Force -ErrorAction SilentlyContinue
        }
        RefreshPath

        # 恢复全局包
        if ((Test-Path $NpmBackup) -and (Get-Command python3 -ErrorAction SilentlyContinue)) {
            Log "恢复原有 npm 全局包..."
            python3 -c @"
import json, subprocess
try:
    data = json.load(open(r'$NpmBackup'))
    skip = {'npm','@anthropic-ai/claude-code','corepack'}
    pkgs = [k for k in data.get('dependencies',{}) if k not in skip]
    for p in pkgs:
        r = subprocess.run(['npm','install','-g','--registry','$NpmRegistry',p], capture_output=True, timeout=120)
        print('恢复:' if r.returncode==0 else '跳过:', p)
except Exception as e:
    print('恢复全局包时出现错误（已忽略）:', e)
"@ 2>&1 | Add-Content $LogFile
        }
    }
    RefreshPath
    Verify 'Node.js' 'node -v' 'v\d'
    $nm = [int]((node -v).TrimStart('v') -split '\.')[0]
    if ($nm -lt $NodeMin) { Fail "Node.js 版本仍不满足：$(node -v)，需要 v${NodeMin}+" }
    Verify 'npm' 'npm -v' '\d'
    MarkDone 'nodejs'
}

# ══════════════════════════════════════════════════════════════════════════════
#  STEP 3: Claude Code
# ══════════════════════════════════════════════════════════════════════════════
Step "Step 3/4 · Claude Code"
if (IsDone 'claude') { OK "Claude Code [已跳过]" } else {
    PickNpmRegistry
    RefreshPath

    if (Get-Command claude -ErrorAction SilentlyContinue) {
        Log "Claude Code 已存在，升级..."
        $r = npm update -g --registry $NpmRegistry @anthropic-ai/claude-code 2>&1
        $r | Add-Content $LogFile
        if ($LASTEXITCODE -ne 0) {
            Warn "update 失败，重新安装..."
            npm uninstall -g @anthropic-ai/claude-code 2>&1 | Add-Content $LogFile
            NpmG @anthropic-ai/claude-code 2>&1 | Add-Content $LogFile
            if ($LASTEXITCODE -ne 0) { Fail "Claude Code 重装失败，请检查网络或改用离线版本" }
        }
    } else {
        Log "安装 Claude Code..."
        NpmG @anthropic-ai/claude-code 2>&1 | Add-Content $LogFile
        if ($LASTEXITCODE -ne 0) {
            Warn "首次安装失败，清理缓存后重试..."
            npm cache clean --force 2>&1 | Add-Content $LogFile
            NpmG @anthropic-ai/claude-code 2>&1 | Add-Content $LogFile
            if ($LASTEXITCODE -ne 0) { Fail "Claude Code 安装失败`n请确认 VPN 已开启，或改用离线版本：install_offline.ps1" }
        }
    }
    RefreshPath
    # 设置执行策略，允许运行 npm 全局脚本
    try {
        $pol = Get-ExecutionPolicy -Scope LocalMachine
        if ($pol -eq 'Restricted' -or $pol -eq 'Undefined') {
            Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope LocalMachine -Force
            LInfo "已设置 PowerShell 执行策略为 RemoteSigned"
        }
    } catch {
        Warn "执行策略设置失败：$_"
    }

    # 找到 claude 实际安装位置，在 Node.js 目录创建包装器（最可靠方式）
    $npmPrefix = $null
    try { $npmPrefix = (npm config get prefix 2>$null).Trim() } catch {}
    if ($npmPrefix) {
        $claudeExe = Join-Path $npmPrefix 'node_modules\@anthropic-ai\claude-code\bin\claude.exe'
        $nodeDir   = 'C:\Program Files\nodejs'
        if ((Test-Path $claudeExe) -and (Test-Path $nodeDir)) {
            "@echo off`r`n`"$claudeExe`" %*" |
                Set-Content (Join-Path $nodeDir 'claude.cmd') -Encoding ASCII
            "& `"$claudeExe`" @args" |
                Set-Content (Join-Path $nodeDir 'claude.ps1') -Encoding UTF8
            if ($env:PATH -notlike "*$npmPrefix*") { $env:PATH = "$npmPrefix;$env:PATH" }
            LInfo "claude 包装器已创建于 $nodeDir"
        } elseif ($env:PATH -notlike "*$npmPrefix*") {
            $env:PATH = "$npmPrefix;$env:PATH"
            LInfo "npm 全局目录已加入当前会话 PATH：$npmPrefix"
        }
    }
    Verify 'Claude Code' 'claude --version' '.'
    MarkDone 'claude'
}

# ══════════════════════════════════════════════════════════════════════════════
#  STEP 4: CC Switch
# ══════════════════════════════════════════════════════════════════════════════
Step "Step 4/4 · CC Switch"
if (IsDone 'ccswitch') { OK "CC Switch [已跳过]" } else {
    $ccPaths = @("$env:LOCALAPPDATA\Programs\CC Switch","$env:ProgramFiles\CC Switch","$env:ProgramFiles(x86)\CC Switch")
    $ccFound = $ccPaths | Where-Object { Test-Path $_ }

    if ($ccFound) {
        OK "CC Switch 已安装于 $($ccFound[0])"
    } else {
        Log "获取 CC Switch 最新版本..."
        try {
            $rel = Invoke-RestMethod 'https://api.github.com/repos/farion1231/cc-switch/releases/latest' `
                   -Headers @{'User-Agent'='install-script'} -TimeoutSec 15
            $tag = $rel.tag_name
        } catch { Warn "GitHub API 失败，使用备用版本 $CcFallback"; $rel = [PSCustomObject]@{tag_name=$CcFallback; assets=@()}; $tag=$CcFallback }
        Log "CC Switch 版本：$tag"

        # 尝试 winget
        $wingetDone = $false
        if ($hasWinget) {
            $r = winget install --id farion1231.ccswitch -e --silent --accept-package-agreements --accept-source-agreements 2>&1
            $r | Add-Content $LogFile
            if ($LASTEXITCODE -eq 0) { $wingetDone = $true }
        }

        if (-not $wingetDone) {
            # 下载 MSI
            $msiAsset = $rel.assets | Where-Object { $_.name -match '\.msi$' } | Select-Object -First 1
            $msiUrl = if ($msiAsset) { $msiAsset.browser_download_url } else { $null }
            $exeAsset = $rel.assets | Where-Object { $_.name -match '\.(exe)$' } | Select-Object -First 1
            $exeUrl = if ($exeAsset) { $exeAsset.browser_download_url } else { $null }

            if ($msiUrl) {
                $tmp = "$env:TEMP\cc-switch-setup.msi"
                Log "下载 CC Switch MSI..."
                Invoke-WebRequest $msiUrl -OutFile $tmp -UseBasicParsing
                Start-Process msiexec.exe "/i `"$tmp`" /quiet /norestart" -Wait
                Remove-Item $tmp -Force -ErrorAction SilentlyContinue
            } elseif ($exeUrl) {
                $tmp = "$env:TEMP\cc-switch-setup.exe"
                Log "下载 CC Switch 安装包..."
                Invoke-WebRequest $exeUrl -OutFile $tmp -UseBasicParsing
                Start-Process $tmp '/S' -Wait
                Remove-Item $tmp -Force -ErrorAction SilentlyContinue
            } else {
                Fail "未找到 CC Switch Windows 安装包，请手动下载：https://cc-switch.cc/en/download"
            }
        }
        RefreshPath

        # 即时验证
        $ccFound2 = $ccPaths | Where-Object { Test-Path $_ }
        if (-not $ccFound2) { Fail "CC Switch 安装后未在预期路径找到" }
        OK "CC Switch → 已安装"
    }
    MarkDone 'ccswitch'
}

# ══════════════════════════════════════════════════════════════════════════════
#  最终验证报告
# ══════════════════════════════════════════════════════════════════════════════
Step "环境验证报告"
Write-Host ""
$pass=0; $fail=0
function Chk { param($label,$cmd)
    try {
        $out = (Invoke-Expression $cmd 2>$null | Select-Object -First 1)
        if ($out) { Write-Host ("  ✓  {0,-24} {1}" -f $label,$out) -ForegroundColor Green; Raw "REPORT ✓ ${label}: $out"; $script:pass++ }
        else { throw }
    } catch { Write-Host ("  ✗  {0,-24} 未找到" -f $label) -ForegroundColor Red; Raw "REPORT ✗ $label"; $script:fail++ }
}

Chk 'Node.js'     'node -v'
Chk 'npm'         'npm -v'
Chk 'Git'         'git --version'
Chk 'Claude Code' 'claude --version'
$ccOk = $ccPaths | Where-Object { Test-Path $_ }
if ($ccOk) { Write-Host ("  ✓  {0,-24} installed" -f 'CC Switch') -ForegroundColor Green; $pass++ }
else        { Write-Host ("  ✗  {0,-24} 未找到"   -f 'CC Switch') -ForegroundColor Red;  $fail++ }

Write-Host ""
Write-Host "  结果：" -NoNewline
Write-Host "$pass 项通过" -ForegroundColor Green -NoNewline
Write-Host "  $fail 项失败" -ForegroundColor Red
Write-Host ""

Raw "REPORT SUMMARY: PASS=$pass FAIL=$fail"

if ($fail -eq 0) {
    Write-Host "✅ 全部安装完成！" -ForegroundColor Green
    Write-Host ""
    Write-Host "  下一步："
    Write-Host "  1. 重新打开终端（PATH 需要刷新）"
    Write-Host "  2. 打开 CC Switch，配置 API Key"
    Write-Host "  3. 在项目目录执行 claude 开始使用"
    Write-Host ""
    Write-Host "  📄 安装日志：$LogFile"

    # Windows 桌面重启提醒
    $desktopFile = [Environment]::GetFolderPath('Desktop') + '\⚠️ 请重启电脑后再使用 Claude Code.txt'
    @(
        '安装完成提醒',
        '══════════════',
        '',
        'Claude Code 和 CC Switch 已安装完成。',
        '',
        '重要：请重启电脑，以确保 PATH 环境变量生效。',
        '重启后在终端执行 "claude" 即可开始使用。',
        '',
        '如需配置 API Key，请先打开 CC Switch。',
        '',
        "安装日志：$LogFile"
    ) | Set-Content $desktopFile
    Write-Host "  📌 桌面已创建重启提醒文件" -ForegroundColor Yellow

    Remove-Item $ProgressFile -Force -ErrorAction SilentlyContinue
} else {
    Write-Host "⚠️  部分组件验证失败，请查看上方日志" -ForegroundColor Yellow
    Write-Host "  📄 完整日志：$LogFile"
    exit 1
}

Write-Host "`n按任意键退出..."
$null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
