# run-probe.ps1 — 在已运行的 Android 模拟器上安装并运行 probe APK，回收报告与证据。
#
# 前提（一次性准备，见 README）：
#   - 已用 fetch-exec.sh 在临时目录生成 jniLibs / rootfs / runtime
#   - 已把资源推到设备暂存区 /data/local/tmp/probe：
#       /data/local/tmp/probe/rootfs.tar.gz
#       /data/local/tmp/probe/opt/dsh/deepseek-harness-sdk-runtime-linux-x64
#   - 已构建 probe APK（-PprobeTargetSdk=<35|36> -PprobeJniLibs=<jniLibs>）
#
# 用法：
#   pwsh -File run-probe.ps1 -Sdk 35                 # 运行（保留 app 数据）
#   pwsh -File run-probe.ps1 -Sdk 36 -Clean          # pm clear 后干净首启
#   pwsh -File run-probe.ps1 -Sdk 35 -Apk <apk 路径>
param(
  [int]$Sdk = 35,
  [string]$Apk = "",
  [switch]$Clean,
  [string]$Pkg = "dev.legado.probe.legado_probe",
  [string]$Staging = "/data/local/tmp/probe",
  [int]$WaitSec = 300,
  [string]$Adb = "",
  [string]$EvidenceDir = ""
)

if (-not $Adb) {
  $candidates = @()
  foreach ($sdkRoot in @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT)) {
    if ($sdkRoot) { $candidates += Join-Path $sdkRoot "platform-tools\adb.exe" }
  }
  if ($env:USERPROFILE) {
    $candidates += Join-Path $env:USERPROFILE "scoop\apps\android-clt\current\platform-tools\adb.exe"
  }
  $adbCmd = Get-Command adb.exe -ErrorAction SilentlyContinue
  if ($adbCmd) { $candidates += $adbCmd.Source }
  $Adb = $candidates | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
  if (-not $Adb) { throw "adb not found (set -Adb, ANDROID_HOME/ANDROID_SDK_ROOT, or add adb.exe to PATH)" }
}

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)   # repo root
if (-not $Apk) { $Apk = Join-Path $PSScriptRoot "app\build\app\outputs\flutter-apk\app-debug.apk" }
if (-not $EvidenceDir) { $EvidenceDir = Join-Path $root "docs\evidence\wave-7\android-probe" }
New-Item -ItemType Directory -Force -Path (Join-Path $EvidenceDir "logs"), (Join-Path $EvidenceDir "screenshots") | Out-Null

if (-not (Test-Path $Apk)) { throw "APK not found: $Apk" }
if (-not (Test-Path $Adb)) { throw "adb not found: $Adb" }

Write-Host "== install $Apk"
& $Adb install -r -t $Apk | Select-Object -Last 1
& $Adb shell am force-stop $Pkg | Out-Null
if ($Clean) {
  Write-Host "== pm clear $Pkg"
  & $Adb shell pm clear $Pkg | Out-Null
}

Write-Host "== stage resources from $Staging -> app private files/incoming (via run-as, debug build only)"
& $Adb shell "run-as $Pkg sh -c 'mkdir -p files/incoming && cp $Staging/rootfs.tar.gz files/incoming/ubuntu-base-24.04.5-base-amd64.tar.gz && cp $Staging/opt/dsh/deepseek-harness-sdk-runtime-linux-x64 files/incoming/'"
if ($LASTEXITCODE -ne 0) { throw "staging failed (is $Staging populated?)" }

Write-Host "== launch $Pkg"
& $Adb logcat -c
& $Adb shell am start -n "$Pkg/.MainActivity"

$tmpReport = Join-Path $EvidenceDir "logs\report-targetSdk$Sdk.json"
$deadline = (Get-Date).AddSeconds($WaitSec)
$done = $false
while ((Get-Date) -lt $deadline) {
  Start-Sleep -Seconds 5
  $raw = & $Adb exec-out run-as $Pkg cat files/probe-report.json 2>$null
  if ($raw) {
    try {
      $j = ($raw -join "`n") | ConvertFrom-Json
      if ($j.statusCounts -and $j.steps -and $j.steps.Count -ge 14) {
        $raw | Out-File -Encoding utf8 $tmpReport
        $done = $true
        Write-Host "== report collected: $tmpReport"
        $j.statusCounts | ConvertTo-Json -Compress
        $j.steps | ForEach-Object { "  {0,-26} {1,-18} {2}ms" -f $_.id, $_.status, $_.ms }
        break
      }
    } catch { }
  }
}
if (-not $done) { Write-Warning "report not completed within $WaitSec s; see logcat next" }

Write-Host "== collect logcat / screenshot"
& $Adb logcat -d | Out-File -Encoding utf8 (Join-Path $EvidenceDir "logs\logcat-targetSdk$Sdk.txt")
$shot = Join-Path $EvidenceDir "screenshots\probe-targetSdk$Sdk.png"
& cmd /c "`"$Adb`" exec-out screencap -p > `"$shot`""
Write-Host "== done (evidence: $EvidenceDir)"