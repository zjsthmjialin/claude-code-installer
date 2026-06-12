# 修复并打包.ps1
# 将所有 .ps1 文件转为 UTF-8 with BOM（修复 Windows PowerShell 5.1 中文乱码问题）
# 然后打包成 claude-code-installer.zip 到桌面
# 用法：右键 -> 用 PowerShell 运行

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ZipPath   = Join-Path ([Environment]::GetFolderPath('Desktop')) 'claude-code-installer.zip'
$BomEnc    = New-Object System.Text.UTF8Encoding($true)   # UTF-8 with BOM
$Utf8Enc   = [System.Text.Encoding]::UTF8                 # UTF-8 without BOM（读取用）

$files = @(
    'install.ps1',
    'install_offline.ps1',
    'download_packages.ps1',
    'install.sh',
    'install_offline.sh',
    'download_packages.sh',
    '安装说明.html'
)

Write-Host ""
Write-Host "===== 第一步：修复 .ps1 文件编码 =====" -ForegroundColor Cyan

$psFiles = @('install.ps1', 'install_offline.ps1', 'download_packages.ps1')
foreach ($f in $psFiles) {
    $path = Join-Path $ScriptDir $f
    if (-not (Test-Path $path)) { Write-Host "  [跳过] $f (未找到)" -ForegroundColor Yellow; continue }
    $content = [System.IO.File]::ReadAllText($path, $Utf8Enc)
    [System.IO.File]::WriteAllText($path, $content, $BomEnc)
    Write-Host "  [已修复] $f -> UTF-8 BOM" -ForegroundColor Green
}

Write-Host ""
Write-Host "===== 第二步：打包所有文件 =====" -ForegroundColor Cyan

# 检查文件是否存在
$missing = $files | Where-Object { -not (Test-Path (Join-Path $ScriptDir $_)) }
if ($missing) {
    Write-Host ""
    Write-Host "以下文件未找到，请确认脚本目录正确：" -ForegroundColor Red
    $missing | ForEach-Object { Write-Host "  缺失：$_" -ForegroundColor Red }
    Write-Host ""
    pause; exit 1
}

# 删除旧 zip
if (Test-Path $ZipPath) { Remove-Item $ZipPath -Force }

# 打包
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::Open($ZipPath, 'Create')
foreach ($f in $files) {
    $fullPath = Join-Path $ScriptDir $f
    [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
        $zip, $fullPath, $f,
        [System.IO.Compression.CompressionLevel]::Optimal
    ) | Out-Null
    Write-Host "  [已添加] $f" -ForegroundColor Cyan
}
$zip.Dispose()

$sizeMB = [math]::Round((Get-Item $ZipPath).Length / 1KB, 1)
Write-Host ""
Write-Host "===== 完成 =====" -ForegroundColor Green
Write-Host "  ZIP 文件：$ZipPath  ($sizeMB KB)" -ForegroundColor White
Write-Host "  所有 .ps1 已修复编码，可直接分发测试。" -ForegroundColor White
Write-Host ""
pause
