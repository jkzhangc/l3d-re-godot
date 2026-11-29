# 一键联机冒烟测试
#
# 用法（在仓库根目录执行）：
#   powershell -NoProfile -ExecutionPolicy Bypass -File examples/godot-lan-coop-sample/tests/run_smoke.ps1
#   powershell ... -Godot "D:\Godot_v4.6.3-stable_win64.exe\Godot_v4.6.3-stable_win64_console.exe"
#
# 会起两个无头进程，跑两轮：
#   1) 完整联机：开房 → 连接 → 握手 → 切图 → scene-ready → 世界快照 → 输入同步
#   2) 房间发现：UDP 广播 → 监听 → 列表出现房间
# 退出码 0 表示两轮都 PASS。

param(
    [string]$Godot = "",
    [int]$Port = 27099
)

$ErrorActionPreference = "Stop"
$sampleDir = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)

# 某些开发环境同时存在 HTTPS_PROXY 与 https_proxy（Windows 环境变量不区分大小写），
# Start-Process 复制环境块时会因重复键抛 ArgumentException。这里只清理小写别名。
foreach ($name in @("http_proxy", "https_proxy", "no_proxy", "all_proxy")) {
    if (Test-Path "Env:$name") { Remove-Item "Env:$name" -ErrorAction SilentlyContinue }
}

if ([string]::IsNullOrWhiteSpace($Godot)) {
    $candidates = @(
        "D:\Godot_v4.6.3-stable_win64.exe\Godot_v4.6.3-stable_win64_console.exe",
        "D:\Godot_v4.6.3-stable_win64.exe\Godot_v4.6.3-stable_win64.exe",
        "C:\Godot\Godot_v4.6.3-stable_win64_console.exe"
    )
    foreach ($path in $candidates) {
        if (Test-Path $path) { $Godot = $path; break }
    }
}
if ([string]::IsNullOrWhiteSpace($Godot) -or -not (Test-Path $Godot)) {
    Write-Host "找不到 Godot。请用 -Godot <路径> 指定。" -ForegroundColor Red
    exit 2
}

function Invoke-Pair {
    param([string]$HostRole, [string]$ClientRole, [string]$Label)

    $hostOut = Join-Path $env:TEMP "lansample_${Label}_host.log"
    $clientOut = Join-Path $env:TEMP "lansample_${Label}_client.log"
    Remove-Item $hostOut, $clientOut -ErrorAction SilentlyContinue

    $hostArgs = @("--headless", "--path", $sampleDir, "--", "--autotest=$HostRole", "--autotest-port=$Port")
    $clientArgs = @("--headless", "--path", $sampleDir, "--", "--autotest=$ClientRole")

    $hostProc = Start-Process -FilePath $Godot -ArgumentList $hostArgs -RedirectStandardOutput $hostOut -PassThru -NoNewWindow
    Start-Sleep -Milliseconds 1500
    $clientProc = Start-Process -FilePath $Godot -ArgumentList $clientArgs -RedirectStandardOutput $clientOut -PassThru -NoNewWindow

    $hostProc.WaitForExit(60000) | Out-Null
    $clientProc.WaitForExit(60000) | Out-Null

    # PowerShell 5.1 下 Start-Process -PassThru 的 ExitCode 有时读不到（返回空），
    # 因此以日志结论为准 —— 这也是使用者实际会看的东西。
    $hostLines = @(Get-Content $hostOut -Encoding UTF8 | Where-Object { $_ -match "AUTO" })
    $clientLines = @(Get-Content $clientOut -Encoding UTF8 | Where-Object { $_ -match "AUTO" })
    Write-Host "---- $Label ----"
    $hostLines | ForEach-Object { Write-Host "  $_" }
    $clientLines | ForEach-Object { Write-Host "  $_" }

    $hostOk = ($hostLines -match "PASS|DONE").Count -gt 0 -and ($hostLines -match "FAIL").Count -eq 0
    $clientOk = ($clientLines -match "PASS").Count -gt 0 -and ($clientLines -match "FAIL").Count -eq 0
    if (-not $hostOk -or -not $clientOk) {
        Write-Host "  [$Label] FAIL" -ForegroundColor Red
        return $false
    }
    Write-Host "  [$Label] PASS" -ForegroundColor Green
    return $true
}

Write-Host "Godot: $Godot"
Write-Host "Sample: $sampleDir"
Write-Host ""

$okFull = Invoke-Pair -HostRole "host" -ClientRole "client" -Label "full"
$okLan = Invoke-Pair -HostRole "lan-host" -ClientRole "lan-client" -Label "lan"

if ($okFull -and $okLan) {
    Write-Host ""
    Write-Host "ALL PASS" -ForegroundColor Green
    exit 0
}
Write-Host ""
Write-Host "SOME CHECKS FAILED" -ForegroundColor Red
exit 1
