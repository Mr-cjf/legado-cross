#Requires -Version 5.1
<#
.SYNOPSIS
  legado-cross 构建入口（Windows / PowerShell）。

.DESCRIPTION
  在 apps/reader 下执行各平台构建。六端：android / ios / windows / macos / linux / harmony。
  ios / macos 需在 macOS 上执行；linux 需在 Linux 上执行；harmony 需 Flutter-OH SDK + DevEco 工具链。
  版本注入：从 apps/reader/pubspec.yaml 的 version 读取（含 +build），以
  --dart-define=APP_VERSION=<version> 传给 flutter build（android/ios/windows/macos/linux）。

.EXAMPLE
  pwsh scripts/build.ps1 -Platform android
  pwsh scripts/build.ps1 -Platform android -Mode release -TargetPlatform android-arm64
  pwsh scripts/build.ps1 -Platform windows
  pwsh scripts/build.ps1 -Platform android -FlutterStorageBaseUrl https://storage.googleapis.com
#>
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('android', 'ios', 'windows', 'macos', 'linux', 'harmony')]
    [string]$Platform,

    [ValidateSet('debug', 'release')]
    [string]$Mode = 'debug',

    # 透传 flutter build 的 --target-platform（如 android-arm64 / android-arm / android-x64）
    [string]$TargetPlatform,

    # flutter 可执行文件（默认使用 PATH 中的 flutter）
    [string]$Flutter = 'flutter',

    # Android engine 制品源（写入 FLUTTER_STORAGE_BASE_URL）；为空时沿用环境变量
    [string]$FlutterStorageBaseUrl,

    # Flutter-OH SDK 根目录（harmony 用）；为空时读取 FLUTTER_OHOS_SDK 环境变量
    [string]$FlutterOhosSdk
)

$ErrorActionPreference = 'Stop'
$AppDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'apps/reader'
$OfficialStorage = 'https://storage.googleapis.com'

function Invoke-Build {
    param([string]$FlutterExe, [string[]]$BuildArgs)
    Write-Host "> $FlutterExe $($BuildArgs -join ' ')"
    & $FlutterExe @BuildArgs
    if ($LASTEXITCODE -ne 0) {
        Write-Error "构建失败（退出码 $LASTEXITCODE）"
        exit $LASTEXITCODE
    }
}

# 从 apps/reader/pubspec.yaml 读取 version（含 +build），供 --dart-define=APP_VERSION 注入。
function Get-AppVersion {
    $pubspec = Join-Path $AppDir 'pubspec.yaml'
    if (-not (Test-Path -LiteralPath $pubspec)) {
        Write-Error "找不到 $pubspec。"
        exit 1
    }
    $versionLine = Select-String -LiteralPath $pubspec -Pattern '^version:[ \t]+([0-9][0-9A-Za-z.+-]*)\s*$' -CaseSensitive
    if (@($versionLine).Count -ne 1) {
        Write-Error '无法从 apps/reader/pubspec.yaml 读取应用版本。'
        exit 1
    }
    return $versionLine.Matches[0].Groups[1].Value
}

# Android 内嵌原生 Node CLI 运行器（Gradle preBuild 调用 scripts/dsh/android_node/build_android_node.py）的本地准备提示。
# 仅输出提示、不阻止构建：NDK 缺失时由 Android Gradle Plugin 自动安装，Python 版本问题由脚本/Gradle 报错。
function Show-AndroidNodeHints {
    $py = if ($env:LEGADO_PYTHON) { $env:LEGADO_PYTHON } else { 'python' }
    if (-not (Get-Command $py -ErrorAction SilentlyContinue)) {
        Write-Warning "未找到 Python（$py）：Android 内嵌 Node CLI 需要 Python 3.10+（仅标准库）；请安装 Python 3 或设置 LEGADO_PYTHON。"
    }
    else {
        $ver = & $py -c "import sys; v = sys.version_info; print('%d.%d' % v[:2]); sys.exit(0 if v >= (3, 10) else 1)" 2>$null
        if (-not $ver) {
            Write-Warning "无法执行 Python（$py）：请确认 LEGADO_PYTHON 指向可用的 Python 3.10+。"
        }
        elseif ($LASTEXITCODE -ne 0) {
            Write-Warning "Python $ver 低于 3.10：Android 内嵌 Node CLI 构建脚本需要 Python 3.10+。"
        }
    }
    if (-not $env:ANDROID_NDK_HOME -and -not $env:ANDROID_NDK_ROOT -and -not $env:NDK_HOME) {
        Write-Host '提示: Android 内嵌 Node CLI 需要 NDK 28.2.13676358；未设置 ANDROID_NDK_HOME 时脚本会从 ANDROID_HOME/ndk 或 local.properties 查找，缺失时由 Gradle 自动安装。'
    }
    $cache = if ($env:LEGADO_NODEJS_MOBILE_CACHE) { $env:LEGADO_NODEJS_MOBILE_CACHE } else { Join-Path $env:LOCALAPPDATA 'legado-cross\nodejs-mobile' }
    Write-Host "提示: nodejs-mobile 发行包缓存: $cache（可用 LEGADO_NODEJS_MOBILE_CACHE 覆盖，可跨构建复用）"
}

# 探测 FLUTTER_STORAGE_BASE_URL 指向的源是否包含当前 Flutter 版本的 Android engine 制品。
# 背景：清华镜像（mirrors.tuna.tsinghua.edu.cn/flutter）可能滞后，缺少新版本制品，Gradle 会解析失败。
function Test-EngineArtifact([string]$BaseUrl, [string]$FlutterExe) {
    try {
        $cmd = Get-Command $FlutterExe -ErrorAction Stop
        $flutterRoot = Split-Path -Parent (Split-Path -Parent $cmd.Source)
        $stampPath = Join-Path $flutterRoot 'bin/cache/engine.stamp'
        if (-not (Test-Path $stampPath)) { return $true }
        $stamp = (Get-Content $stampPath -Raw).Trim()
        $url = "$($BaseUrl.TrimEnd('/'))/download.flutter.io/io/flutter/flutter_embedding_debug/1.0.0-$stamp/flutter_embedding_debug-1.0.0-$stamp.pom"
        $r = Invoke-WebRequest -Uri $url -Method Head -TimeoutSec 15 -UseBasicParsing
        return $r.StatusCode -eq 200
    }
    catch {
        return $false
    }
}

Set-Location $AppDir

$AppVersion = Get-AppVersion
$VersionDefine = "--dart-define=APP_VERSION=$AppVersion"

switch ($Platform) {
    'android' {
        Show-AndroidNodeHints
        if ($FlutterStorageBaseUrl) {
            $env:FLUTTER_STORAGE_BASE_URL = $FlutterStorageBaseUrl
        }
        elseif ($env:FLUTTER_STORAGE_BASE_URL) {
            if (-not (Test-EngineArtifact $env:FLUTTER_STORAGE_BASE_URL $Flutter)) {
                Write-Warning "FLUTTER_STORAGE_BASE_URL=$($env:FLUTTER_STORAGE_BASE_URL) 缺少当前 Flutter 版本的 engine 制品，回退 $OfficialStorage"
                $env:FLUTTER_STORAGE_BASE_URL = $OfficialStorage
            }
        }
        $buildArgs = @('build', 'apk', "--$Mode", $VersionDefine)
        if ($TargetPlatform) { $buildArgs += @('--target-platform', $TargetPlatform) }
        Invoke-Build $Flutter $buildArgs
        Write-Host '产物目录: build/app/outputs/flutter-apk/'
    }
    'windows' {
        Invoke-Build $Flutter @('build', 'windows', "--$Mode", $VersionDefine)
        Write-Host '产物目录: build/windows/x64/runner/'
    }
    'ios' {
        if ($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop') {
            Write-Error 'iOS 构建需在 macOS 上执行（需要 Xcode）。'
            exit 1
        }
        $buildArgs = @('build', 'ios', "--$Mode", '--no-codesign', $VersionDefine)
        Invoke-Build $Flutter $buildArgs
        Write-Host '产物目录: build/ios/iphoneos/'
    }
    'macos' {
        if ($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop') {
            Write-Error 'macOS 构建需在 macOS 上执行（需要 Xcode）。'
            exit 1
        }
        Invoke-Build $Flutter @('build', 'macos', "--$Mode", $VersionDefine)
        Write-Host '产物目录: build/macos/Build/Products/（release 为 Release/legado_cross.app，debug 为 Debug/legado_cross.app）'
    }
    'linux' {
        if ($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop') {
            Write-Error 'Linux 构建需在 Linux 上执行（需要 clang/cmake/ninja/libgtk-3-dev）。'
            exit 1
        }
        Invoke-Build $Flutter @('build', 'linux', "--$Mode", $VersionDefine)
        Write-Host "产物目录: build/linux/x64/$Mode/bundle/"
    }
    'harmony' {
        $sdk = if ($FlutterOhosSdk) { $FlutterOhosSdk } else { $env:FLUTTER_OHOS_SDK }
        if (-not $sdk -or -not (Test-Path (Join-Path $sdk 'bin'))) {
            Write-Error '缺少 Flutter-OH SDK：请设置 FLUTTER_OHOS_SDK 或传入 -FlutterOhosSdk（CPF-Flutter/flutter_flutter 检出目录）。'
            exit 1
        }
        if (-not (Test-Path (Join-Path $AppDir 'ohos'))) {
            Write-Error '缺少 apps/reader/ohos 平台工程：需在 Flutter-OH SDK 下执行 flutter create --platforms ohos . 生成。'
            exit 1
        }
        if (-not $env:DEVECO_SDK_HOME -and -not (Get-Command hvigorw -ErrorAction SilentlyContinue)) {
            Write-Error '缺少 HarmonyOS 工具链：请安装 DevEco Studio 或 Command Line Tools 并配置 DEVECO_SDK_HOME、hvigorw、ohpm、hdc。'
            exit 1
        }
        $ohosFlutter = Join-Path $sdk 'bin/flutter.bat'
        if (-not (Test-Path $ohosFlutter)) { $ohosFlutter = Join-Path $sdk 'bin/flutter' }
        $buildArgs = @('build', 'hap', "--$Mode")
        if ($TargetPlatform) { $buildArgs += @('--target-platform', $TargetPlatform) }
        Invoke-Build $ohosFlutter $buildArgs
        Write-Host '产物目录: build/ohos/hap/（签名 entry-default-signed.hap，未签名 entry-default-unsigned.hap）'
    }
}
