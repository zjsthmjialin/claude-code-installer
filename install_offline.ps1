#Requires -Version 5.0
<#
.SYNOPSIS
    Claude Code + CC Switch Windows 离线安装脚本
.DESCRIPTION
    从 offline_packages\ 目录读取预下载的安装包，静默完成安装。
    请先在有网络的机器上运行 download_packages.ps1，然后将
    整个文件夹（脚本 + offline_packages\）复制到目标机器。
    用法：powershell -ExecutionPolicy Bypass -File install_offline.ps1
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ScriptDir   = Split-Path -Parent $MyInvocation.MyCommand.Path
$PkgDir      = Join-Path $ScriptDir "offline_packages"
$LogFile     = Join-Path $ScriptDir "install_offline.log"
$ProgressFile= Join-Path $ScriptDir ".install_progress_offline"
$NpmBackup   = Join-Path $ScriptDir ".npm_global_backup.json"
$NodeMin     = [Version]"18.0.0"

# ─── 日志 ─────────────────────────────────────────────────────────────────────
function _Ts    { Get-Date -Format 'yyyy-MM-dd HH:mm:ss' }
function _Raw   { param($m) "[$(_Ts)] $m" | Out-File -Append -Encoding UTF8 $LogFile }
function L-Info { param($m) Write-Host "[INFO]  $m" -ForegroundColor Cyan;    _Raw "INFO  $m" }
function L-Ok   { param($m) Write-Host "[ OK ]  $m" -ForegroundColor Green;   _Raw "OK    $m" }
function L-Warn { param($m) Write-Host "[WARN]  $m" -ForegroundColor Yellow;  _Raw "WARN  $m" }
function L-Step { param($m) Write-Host "`n━━━ $m ━━━" -ForegroundColor White; _Raw ""; _Raw ">>> STEP: $m" }

function Fail {
    param([string]$Msg)
    Write-Host "`n❌ 安装失败：$Msg" -ForegroundColor Red
    _Raw "FAIL $Msg"
    if (Test-Path $LogFile) {
        Write-Host "`n━━━ 日志末尾（最近 40 行）━━━" -ForegroundColor Yellow
        Get-Content $LogFile -Tail 40 | ForEach-Object { Write-Host "  $_" }
        Write-Host "`n━━━ 完整日志文件路径 ━━━" -ForegroundColor Yellow
        Write-Host $LogFile -ForegroundColor White
    }
    Write-Host "`n提示：修复问题后可重新运行脚本，已完成的步骤将自动跳过。" -ForegroundColor Yellow
    Write-Host "`n按任意键退出..."
    $null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
    exit 1
}

# ─── 进度追踪（续装支持）─────────────────────────────────────────────────────
function Is-Done {
    param([string]$Key)
    if (-not (Test-Path $ProgressFile)) { return $false }
    (Get-Content $ProgressFile -ErrorAction SilentlyContinue) -contains "$Key=done"
}
function Mark-Done {
    param([string]$Key)
    $lines = @()
    if (Test-Path $ProgressFile) { $lines = Get-Content $ProgressFile | Where-Object { $_ -notmatch "^${Key}=" } }
    $lines += "$Key=done"
    $lines | Set-Content $ProgressFile -Encoding UTF8
    _Raw "DONE  $Key"
}

# ─── 即时验证 ─────────────────────────────────────────────────────────────────
function Verify {
    param([string]$Name, [string]$Cmd, [string]$Expect = '')
    try {
        $out = (Invoke-Expression $Cmd 2>&1) | Select-Object -First 1 | Out-String
        $out = $out.Trim()
        if ($Expect -and $out -notmatch $Expect) {
            Fail "验证失败：$Name 版本不满足要求`n  期望：$Expect`n  实际：$out"
        }
        L-Ok "$Name → $out"
        _Raw "VERIFY OK  ${Name}: $out"
    } catch {
        Fail "验证失败：$Name 安装后命令无法执行`n  命令：$Cmd`n  错误：$_"
    }
}

# ─── 辅助：刷新 PATH ──────────────────────────────────────────────────────────
function Refresh-Path {
    $mp = [System.Environment]::GetEnvironmentVariable("PATH", "Machine")
    if (-not $mp) { $mp = '' }
    $up = [System.Environment]::GetEnvironmentVariable("PATH", "User")
    if (-not $up) { $up = '' }
    $env:PATH = "$mp;$up"
}

function Version-GE {
    param([string]$Ver, [Version]$Min)
    try { return ([Version]($Ver -replace '^v','')) -ge $Min } catch { return $false }
}

# ─── Node.js 来源检测 ─────────────────────────────────────────────────────────
function Detect-NodeSource {
    $nodeCmd = Get-Command node -ErrorAction SilentlyContinue
    $p = if ($nodeCmd) { $nodeCmd.Source } else { '' }
    if ($p -match 'nvm')        { return 'nvm' }
    if ($p -match 'chocolatey') { return 'choco' }
    # winget / 系统 MSI
    $reg = @(
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    foreach ($r in $reg) {
        $found = Get-ItemProperty $r -ErrorAction SilentlyContinue |
                 Where-Object { $_.PSObject.Properties['DisplayName'] -and $_.DisplayName -match '^Node\.js' }
        if ($found) { return 'msi' }
    }
    if ($p) { return 'manual' }
    return 'none'
}

# ─── npm 全局包备份 ───────────────────────────────────────────────────────────
function Backup-NpmGlobals {
    try {
        $json = npm list -g --depth=0 --json 2>$null
        if ($json) { $json | Set-Content $NpmBackup -Encoding UTF8; L-Ok "npm 全局包已备份：$NpmBackup" }
    } catch { L-Warn "npm 全局包备份失败（继续）" }
}

function Restore-NpmGlobals {
    if (-not (Test-Path $NpmBackup)) { return }
    L-Info "恢复原有 npm 全局包（跳过 Claude Code，稍后单独安装）..."
    try {
        $data  = Get-Content $NpmBackup -Raw | ConvertFrom-Json
        $skip  = @('npm','@anthropic-ai/claude-code','corepack','npx')
        $props = $data.dependencies.PSObject.Properties
        foreach ($p in $props) {
            if ($skip -contains $p.Name) { continue }
            # 离线环境可能无法安装；忽略失败
            npm install -g $p.Name 2>&1 | Out-File -Append $LogFile
            L-Info "恢复(离线可能跳过)：$($p.Name)"
        }
    } catch { L-Warn "npm 全局包恢复时出错（不影响主要功能）" }
}

# ─── 初始化日志 ───────────────────────────────────────────────────────────────
@('','═══════════════════════════════════════════',
  "  离线安装开始：$(_Ts)",
  "  平台：Windows  PowerShell $($PSVersionTable.PSVersion)",
  '═══════════════════════════════════════════') | Out-File -Append -Encoding UTF8 $LogFile

Write-Host "Claude Code & CC Switch Windows 离线安装程序" -ForegroundColor White
Write-Host "日志文件：$LogFile`n"

# ─── 自提权 ───────────────────────────────────────────────────────────────────
if (-NOT ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    L-Warn "需要管理员权限，正在重新启动（UAC）..."
    $argStr = "-ExecutionPolicy Bypass -File `"$PSCommandPath`""
    Start-Process powershell -ArgumentList $argStr -Verb RunAs
    exit
}

# ══════════════════════════════════════════════════════════════════════════════
#  预检查
# ══════════════════════════════════════════════════════════════════════════════
L-Step "预检查"

if (-not (Test-Path $PkgDir)) {
    Fail "未找到 offline_packages\ 目录：$PkgDir`n请先在有网络的机器上运行 download_packages.ps1"
}
L-Info "离线包目录：$PkgDir"

# 磁盘空间（检查系统盘 C:\）
try {
    $disk = Get-PSDrive C -ErrorAction SilentlyContinue
    $freeMB = [math]::Round($disk.Free / 1MB)
    if ($freeMB -lt 512) { Fail "磁盘空间不足：${freeMB}MB，请先清理磁盘" }
    if ($freeMB -lt 2048) { L-Warn "磁盘可用空间较少（${freeMB}MB），建议保持 2GB 以上" }
    L-Ok "磁盘空间：${freeMB}MB 可用"
} catch { L-Warn "无法检查磁盘空间（继续）" }

# ══════════════════════════════════════════════════════════════════════════════
#  STEP 1: Node.js（离线）
# ══════════════════════════════════════════════════════════════════════════════
L-Step "Step 1/4 · Node.js（离线）"
if (Is-Done 'nodejs') { L-Ok "Node.js [已跳过]" } else {

    $nodeSrc = Detect-NodeSource
    L-Info "Node.js 来源：$nodeSrc"

    $needNode = $true
    $oldVer   = ''

    $nodePath = Get-Command node -ErrorAction SilentlyContinue
    if ($nodePath) {
        $rawVer = (node -v 2>$null) -replace '^v', ''
        if (Version-GE $rawVer $NodeMin) {
            L-Ok "Node.js 已满足：v$rawVer"
            $needNode = $false
        } else {
            L-Warn "Node.js v$rawVer < v$NodeMin，需升级"
            $oldVer = $rawVer
        }
    }

    if ($needNode) {
        # 备份全局包
        if ($oldVer -and (Get-Command npm -ErrorAction SilentlyContinue)) {
            L-Info "备份 npm 全局包清单..."
            Backup-NpmGlobals
        }

        # 卸载旧版
        if ($oldVer) {
            L-Info "卸载旧版 Node.js（$nodeSrc / v$oldVer）..."
            switch ($nodeSrc) {
                'nvm' {
                    try { nvm uninstall $oldVer 2>&1 | Out-File -Append $LogFile }
                    catch { L-Warn "nvm uninstall 未完成（继续）" }
                }
                'choco' {
                    try { choco uninstall nodejs -y 2>&1 | Out-File -Append $LogFile }
                    catch { L-Warn "choco uninstall 未完成（继续）" }
                }
                'msi' {
                    # 通过注册表找到 GUID 然后 msiexec /x
                    $regs = @(
                        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
                        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
                    )
                    foreach ($r in $regs) {
                        $entry = Get-ItemProperty $r -ErrorAction SilentlyContinue |
                                 Where-Object { $_.DisplayName -match '^Node\.js' } |
                                 Select-Object -First 1
                        if ($entry?.UninstallString) {
                            $guid = [regex]::Match($entry.UninstallString, '\{[^}]+\}').Value
                            if ($guid) {
                                Start-Process msiexec.exe -ArgumentList "/x $guid /quiet /norestart" -Wait
                                L-Ok "旧版 Node.js MSI 已卸载"
                            }
                            break
                        }
                    }
                }
                default { L-Warn "无法自动卸载（$nodeSrc），继续安装新版覆盖" }
            }
        }

        # 安装新版 Node.js（从离线 MSI）
        $nodeMsi = Get-ChildItem -Path $PkgDir -Filter "node-*-x64.msi" -ErrorAction SilentlyContinue |
                   Sort-Object Name -Descending | Select-Object -First 1
        if (-not $nodeMsi) {
            $nodeMsi = Get-ChildItem -Path $PkgDir -Filter "node-*.msi" -ErrorAction SilentlyContinue |
                       Sort-Object Name -Descending | Select-Object -First 1
        }
        if (-not $nodeMsi) {
            Fail "未找到 Node.js MSI 安装包`n  目录：$PkgDir`n  期望：node-*-x64.msi"
        }

        L-Info "安装 Node.js 从 $($nodeMsi.Name)..."
        $r = Start-Process msiexec.exe -ArgumentList "/i `"$($nodeMsi.FullName)`" /quiet /norestart ADDLOCAL=ALL" `
             -Wait -PassThru
        if ($r.ExitCode -notin @(0, 3010)) {
            Fail "Node.js MSI 安装失败，退出码：$($r.ExitCode)"
        }
        Refresh-Path

        # 恢复全局包
        if ($oldVer) { Restore-NpmGlobals }
    }

    Refresh-Path
    Verify 'Node.js' 'node -v' '^v[1-9][0-9]'
    $curMaj = [int]((node -v) -replace '^v(\d+).*','$1')
    if ($curMaj -lt $NodeMin.Major) { Fail "Node.js 版本仍不满足：$(node -v)，需要 v$($NodeMin.Major)+" }
    Verify 'npm' 'npm -v' '[0-9]'
    Mark-Done 'nodejs'
}

# ══════════════════════════════════════════════════════════════════════════════
#  STEP 2: Git（离线）
# ══════════════════════════════════════════════════════════════════════════════
L-Step "Step 2/4 · Git（离线）"
if (Is-Done 'git') { L-Ok "Git [已跳过]" } else {

    if (Get-Command git -ErrorAction SilentlyContinue) {
        L-Ok "Git 已存在：$(git --version)"
    } else {
        $gitExe = Get-ChildItem -Path $PkgDir -Filter "Git-*-64-bit.exe" -ErrorAction SilentlyContinue |
                  Sort-Object Name -Descending | Select-Object -First 1
        if (-not $gitExe) {
            $gitExe = Get-ChildItem -Path $PkgDir -Filter "Git-*.exe" -ErrorAction SilentlyContinue |
                      Sort-Object Name -Descending | Select-Object -First 1
        }
        if (-not $gitExe) {
            Fail "未找到 Git 安装包`n  目录：$PkgDir`n  期望：Git-*-64-bit.exe`n  请先在有网络的机器上运行 download_packages.ps1 下载 Git"
        }

        L-Info "安装 Git 从 $($gitExe.Name)..."
        $flags = '/VERYSILENT /NORESTART /NOCANCEL /SP- /CLOSEAPPLICATIONS /RESTARTAPPLICATIONS /COMPONENTS=icons,ext\reg\shellhere,assoc,assoc_sh'
        $r = Start-Process $gitExe.FullName -ArgumentList $flags -Wait -PassThru
        if ($r.ExitCode -notin @(0, 3010)) {
            Fail "Git 安装失败，退出码：$($r.ExitCode)"
        }
        Refresh-Path
    }

    Verify 'Git' 'git --version' 'git version'
    Mark-Done 'git'
}

# ══════════════════════════════════════════════════════════════════════════════
#  STEP 3: Claude Code（离线，从 npm tgz）
# ══════════════════════════════════════════════════════════════════════════════
L-Step "Step 3/4 · Claude Code（离线）"
if (Is-Done 'claude') { L-Ok "Claude Code [已跳过]" } else {

    Refresh-Path
    $ccTgz = Get-ChildItem -Path $PkgDir -Filter "anthropic-ai-claude-code-*.tgz" `
             -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1

    if (-not $ccTgz) {
        Fail "未找到 Claude Code 安装包`n  目录：$PkgDir`n  期望：anthropic-ai-claude-code-*.tgz`n  解决：在有 npm 的机器上执行：cd offline_packages; npm pack @anthropic-ai/claude-code"
    }

    # 卸载旧版（如有）
    if (Get-Command claude -ErrorAction SilentlyContinue) {
        L-Info "检测到已有版本，卸载旧版..."
        npm uninstall -g @anthropic-ai/claude-code 2>&1 | Out-File -Append $LogFile
    }

    L-Info "安装 Claude Code 从 $($ccTgz.Name)..."
    $result = npm install -g $ccTgz.FullName 2>&1
    $result | Out-File -Append $LogFile
    if ($LASTEXITCODE -ne 0) {
        Fail "Claude Code 安装失败`n  包：$($ccTgz.FullName)`n  请检查 Node.js 版本和 npm 权限"
    }

    Refresh-Path
    # 设置执行策略，允许运行 npm 全局脚本
    try {
        $pol = Get-ExecutionPolicy -Scope LocalMachine
        if ($pol -eq 'Restricted' -or $pol -eq 'Undefined') {
            Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope LocalMachine -Force
            L-Info "已设置 PowerShell 执行策略为 RemoteSigned"
        }
    } catch {
        L-Warn "执行策略设置失败：$_"
    }

    # 找到 claude 实际安装位置，在 Node.js 目录创建包装器（最可靠方式）
    $npmPrefix = $null
    try { $npmPrefix = (npm config get prefix 2>$null).Trim() } catch {}
    if ($npmPrefix) {
        $claudeExe = Join-Path $npmPrefix 'node_modules\@anthropic-ai\claude-code\bin\claude.exe'
        $nodeDir   = 'C:\Program Files\nodejs'
        if ((Test-Path $claudeExe) -and (Test-Path $nodeDir)) {
            # 创建 .cmd 包装器（cmd/bat 环境使用）
            "@echo off`r`n`"$claudeExe`" %*" |
                Set-Content (Join-Path $nodeDir 'claude.cmd') -Encoding ASCII
            # 创建 .ps1 包装器（PowerShell 环境使用）
            "& `"$claudeExe`" @args" |
                Set-Content (Join-Path $nodeDir 'claude.ps1') -Encoding UTF8
            # 当前会话也加入 PATH
            if ($env:PATH -notlike "*$npmPrefix*") { $env:PATH = "$npmPrefix;$env:PATH" }
            L-Info "claude 包装器已创建于 $nodeDir"
        } elseif ($env:PATH -notlike "*$npmPrefix*") {
            $env:PATH = "$npmPrefix;$env:PATH"
            L-Info "npm 全局目录已加入当前会话 PATH：$npmPrefix"
        }
    }
    Verify 'Claude Code' 'claude --version' '.'
    Mark-Done 'claude'
}

# ══════════════════════════════════════════════════════════════════════════════
#  STEP 4: CC Switch（离线）
# ══════════════════════════════════════════════════════════════════════════════
L-Step "Step 4/4 · CC Switch（离线）"
if (Is-Done 'ccswitch') { L-Ok "CC Switch [已跳过]" } else {

    # 检查是否已安装
    $ccPaths = @(
        "$env:LOCALAPPDATA\Programs\CC Switch",
        "$env:ProgramFiles\CC Switch",
        "${env:ProgramFiles(x86)}\CC Switch"
    )
    $ccInstalled = $ccPaths | Where-Object { Test-Path $_ } | Select-Object -First 1

    if ($ccInstalled) {
        L-Ok "CC Switch 已安装：$ccInstalled"
    } else {
        # MSI 优先
        $ccMsi = Get-ChildItem -Path $PkgDir -Filter "cc-switch*.msi","CC.Switch*.msi","CCSwitch*.msi" `
                 -ErrorAction SilentlyContinue | Select-Object -First 1
        # EXE fallback
        $ccExe = Get-ChildItem -Path $PkgDir -Filter "*cc*switch*setup*.exe","*CC*Switch*.exe","*ccswitch*.exe" `
                 -ErrorAction SilentlyContinue | Select-Object -First 1

        if ($ccMsi) {
            L-Info "安装 CC Switch 从 $($ccMsi.Name)..."
            $r = Start-Process msiexec.exe -ArgumentList "/i `"$($ccMsi.FullName)`" /quiet /norestart" `
                 -Wait -PassThru
            if ($r.ExitCode -notin @(0, 3010)) {
                Fail "CC Switch MSI 安装失败，退出码：$($r.ExitCode)"
            }
        } elseif ($ccExe) {
            L-Info "安装 CC Switch 从 $($ccExe.Name)..."
            $r = Start-Process $ccExe.FullName -ArgumentList '/S' -Wait -PassThru
            if ($r.ExitCode -notin @(0, 3010)) {
                Fail "CC Switch EXE 安装失败，退出码：$($r.ExitCode)"
            }
        } else {
            Fail "未找到 CC Switch 安装包`n  目录：$PkgDir`n  期望：cc-switch*.msi 或 CC.Switch*.exe"
        }

        Refresh-Path
        # 即时验证
        $ccNow = $ccPaths | Where-Object { Test-Path $_ } | Select-Object -First 1
        if (-not $ccNow) {
            Fail "CC Switch 安装后未找到应用目录`n  检查路径：$($ccPaths -join ', ')"
        }
        L-Ok "CC Switch 已安装：$ccNow"
    }

    Mark-Done 'ccswitch'
}

# ─── Windows 重启提醒 ─────────────────────────────────────────────────────────
$reminderPath = Join-Path ([Environment]::GetFolderPath('Desktop')) '⚠️ 请重启电脑后再使用 Claude Code.txt'
@"
安装已完成，请重启电脑！

重启后新安装的 Node.js 和 Claude Code 的 PATH 才会对所有应用生效。
重启后验证方法：
  1. 打开新的命令提示符（cmd）或 PowerShell
  2. 运行：node -v    # 应显示 v18 或更高版本
  3. 运行：claude --version

如需帮助，请查看安装目录中的「安装说明.html」。
"@ | Set-Content $reminderPath -Encoding UTF8
L-Warn "⚠️  已在桌面创建提醒文件，请安装完成后重启电脑"

# ══════════════════════════════════════════════════════════════════════════════
#  最终验证报告
# ══════════════════════════════════════════════════════════════════════════════
L-Step "环境验证报告"
Write-Host ""
$pass = 0; $failN = 0

function Chk {
    param([string]$Label, [scriptblock]$Cmd)
    try {
        $ver = (& $Cmd 2>$null | Select-Object -First 1 | Out-String).Trim()
        if ($ver) {
            Write-Host ("  {0} {1,-24} {2}" -f "✓", $Label, $ver) -ForegroundColor Green
            _Raw "REPORT ✓ ${Label}: $ver"
            $script:pass++
        } else { throw }
    } catch {
        Write-Host ("  {0} {1,-24} 未找到" -f "✗", $Label) -ForegroundColor Red
        _Raw "REPORT ✗ $Label"
        $script:failN++
    }
}

Chk 'Node.js'     { node -v }
Chk 'npm'         { npm -v }
Chk 'Git'         { git --version }
Chk 'Claude Code' { claude --version }

$ccFound = $ccPaths | Where-Object { Test-Path $_ } | Select-Object -First 1
if ($ccFound) {
    Write-Host ("  {0} {1,-24} {2}" -f "✓", "CC Switch", "已安装") -ForegroundColor Green
    _Raw "REPORT ✓ CC Switch: installed"
    $pass++
} else {
    Write-Host ("  {0} {1,-24} 未找到" -f "✗", "CC Switch") -ForegroundColor Red
    _Raw "REPORT ✗ CC Switch"
    $failN++
}

Write-Host ""
Write-Host "  结果：" -NoNewline
Write-Host "$pass 项通过" -ForegroundColor Green -NoNewline
Write-Host "  " -NoNewline
Write-Host "$failN 项失败" -ForegroundColor Red
Write-Host ""
_Raw "REPORT SUMMARY: PASS=$pass FAIL=$failN"

if ($failN -eq 0) {
    Write-Host "✅ 离线安装完成！" -ForegroundColor Green
    Write-Host ""
    Write-Host "  下一步：" -ForegroundColor White
    Write-Host "  1. 重启电脑（使 PATH 生效）"
    Write-Host "  2. 打开 CC Switch，配置 API Key"
    Write-Host "  3. 在项目目录打开终端，执行 claude 开始使用"
    Write-Host ""
    Write-Host "  📄 安装日志：$LogFile"
    # 清理进度文件
    Remove-Item $ProgressFile -ErrorAction SilentlyContinue
} else {
    Write-Host "⚠️  部分组件验证失败，请查看上方日志" -ForegroundColor Yellow
    Write-Host "  📄 完整日志：$LogFile"
}

Write-Host "`n按任意键退出..."
$null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
if ($failN -gt 0) { exit 1 }
