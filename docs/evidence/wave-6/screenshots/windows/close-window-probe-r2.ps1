param(
  [string]$Root = "$env:TEMP\opencode\w6-win-gui-r2"
)
$ErrorActionPreference = 'Stop'
$exe = Join-Path $Root 'reader\build\windows\x64\runner\Release\legado_cross.exe'
if (-not (Test-Path $exe)) { throw "missing exe: $exe" }
$results = @()

function Run-Probe {
  param([string]$Name, [string]$ModePreset)
  $dir = Join-Path $Root "probe-$Name"
  if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
  $support = Join-Path $dir 'support'
  New-Item -ItemType Directory -Force -Path $support | Out-Null
  if ($ModePreset -eq 'external') {
    $store = Join-Path $support 'reader_store'
    New-Item -ItemType Directory -Force -Path $store | Out-Null
    # 临时沙箱自带插件写入的已保存模式（FileReaderStorage 文件名 = safeName + 两段 FNV-1a）
    [IO.File]::WriteAllText((Join-Path $store 'reader.agent.v2_fadd6c415ecd96bd.json'),
      '{"k":"reader.agent.v2","v":"{\"schemaVersion\":2,\"mode\":\"external\"}"}')
  }
  $marker = Join-Path $dir 'marker.log'
  $env:SANDBOX_ROOT = $dir
  $env:SANDBOX_MARKER_FILE = $marker
  $t0 = Get-Date
  $p = Start-Process -FilePath $exe -WorkingDirectory (Split-Path $exe) -PassThru
  $procId = $p.Id
  $rec = [ordered]@{
    probe = $Name; preset = $ModePreset; exe = (Split-Path $exe); pid = $procId
    startedAt = $t0.ToString('o'); windowFound = $false; windowTitle = $null
    windowWaitMs = $null; initWaitOk = $false; markersBeforeClose = $null
    listeningBeforeClose = @(); closeMainWindowReturned = $null
    exitedNaturally = $false; exitWaitMs = $null; exitCode = $null
    markersAfterExit = $null; listeningAfterExit = @(); killed = $false
  }
  try {
    # 等主窗口
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 15000) {
      Start-Sleep -Milliseconds 200
      $p.Refresh()
      if ($p.HasExited) { break }
      if ($p.MainWindowHandle -ne [IntPtr]::Zero) { $rec.windowFound = $true; break }
    }
    $rec.windowWaitMs = $sw.ElapsedMilliseconds
    if ($rec.windowFound) { $rec.windowTitle = $p.MainWindowTitle }
    # 等正常初始化完成（标记出现 + 稳定 1.5s）
    $sw.Restart()
    while ($sw.ElapsedMilliseconds -lt 15000) {
      Start-Sleep -Milliseconds 300
      $p.Refresh()
      if ($p.HasExited) { break }
      if (Test-Path $marker) {
        $txt = Get-Content $marker -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
        if ($txt -match 'startup:agent-init-done') { Start-Sleep -Milliseconds 1500; break }
      }
    }
    $rec.initWaitOk = (Test-Path $marker) -and ((Get-Content $marker -Raw -Encoding UTF8) -match 'startup:agent-init-done')
    Start-Sleep -Milliseconds 800
    $p.Refresh()
    if (-not $p.HasExited) {
      $rec.markersBeforeClose = @(Get-Content $marker -Encoding UTF8 -ErrorAction SilentlyContinue)
      $rec.listeningBeforeClose = @(Get-NetTCPConnection -State Listen -OwningProcess $procId -ErrorAction SilentlyContinue |
        Select-Object LocalAddress, LocalPort | ForEach-Object { "$($_.LocalAddress):$($_.LocalPort)" })
      $sw.Restart()
      $rec.closeMainWindowReturned = $p.CloseMainWindow()
      $tClose = Get-Date
      while ($sw.ElapsedMilliseconds -lt 20000) {
        Start-Sleep -Milliseconds 100
        $p.Refresh()
        if ($p.HasExited) { $rec.exitedNaturally = $true; break }
      }
      $rec.exitWaitMs = $sw.ElapsedMilliseconds
      $rec.closeRequestedAt = $tClose.ToString('o')
      if ($p.HasExited) { $rec.exitCode = $p.ExitCode }
    }
    if (-not $p.HasExited) {
      # 仅强制结束我们自己启动的测试进程，并如实标记
      $rec.killed = $true
      try { $p.Kill() } catch {}
      try { $p.WaitForExit(5000) | Out-Null } catch {}
      $rec.exitCode = 'killed'
    }
    if (Test-Path $marker) { $rec.markersAfterExit = @(Get-Content $marker -Encoding UTF8 -ErrorAction SilentlyContinue) }
    $rec.listeningAfterExit = @(Get-NetTCPConnection -State Listen -OwningProcess $procId -ErrorAction SilentlyContinue |
      Select-Object LocalAddress, LocalPort | ForEach-Object { "$($_.LocalAddress):$($_.LocalPort)" })
    $rec.endedAt = (Get-Date).ToString('o')
  } finally {
    Remove-Item Env:SANDBOX_ROOT -ErrorAction SilentlyContinue
    Remove-Item Env:SANDBOX_MARKER_FILE -ErrorAction SilentlyContinue
  }
  return $rec
}

$results += Run-Probe -Name 'off' -ModePreset 'off'
$results += Run-Probe -Name 'external' -ModePreset 'external'
$results | ConvertTo-Json -Depth 6 | Set-Content (Join-Path $Root 'close-probe2.json') -Encoding UTF8
$results | ForEach-Object {
  "=== probe $($_.probe) (preset=$($_.preset)) ==="
  "pid=$($_.pid) windowFound=$($_.windowFound) title=[$($_.windowTitle)] windowWaitMs=$($_.windowWaitMs) initWaitOk=$($_.initWaitOk)"
  "listeningBeforeClose=$($_.listeningBeforeClose -join ', ')"
  "closeMainWindowReturned=$($_.closeMainWindowReturned) exitedNaturally=$($_.exitedNaturally) exitWaitMs=$($_.exitWaitMs) exitCode=$($_.exitCode) killed=$($_.killed) listeningAfterExit=$($_.listeningAfterExit -join ', ')"
  "--- markers ---"; ($_.markersAfterExit -join "`n")
}
