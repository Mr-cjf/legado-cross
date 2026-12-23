#Requires -Version 5.1
<#
.SYNOPSIS
    使用 legado-cross 的 MCP patch 启动本机 dsh Agent。

.DESCRIPTION
    读取 scripts/dsh/legado.patch.example.yml，替换令牌占位符与可选的 MCP 端点，
    将结果写到 -PatchOutput（UTF-8 无 BOM），然后执行：
      dsh --profile web --patch <PatchOutput> --no-open --port <Port>
    dsh 的会话 URL 会打印在其 stdout 中。
    脚本不会写入 $DSH_HOME 下的任何文件（-PatchOutput 指向那里会直接报错）。

.PARAMETER Token
    从 App「Agent 接入」面板复制的 MCP 访问令牌（必填）。

.PARAMETER Port
    dsh web 端口，默认 3080；0 表示由系统分配。

.PARAMETER DryRun
    只生成 patch 并打印将执行的完整命令行，不启动 dsh。

.PARAMETER PatchOutput
    生成的 patch 文件路径，默认 $env:TEMP\legado-dsh\legado.patch.yml。

.PARAMETER AppMcpUrl
    legado MCP 端点，默认 http://127.0.0.1:1236/mcp。

.EXAMPLE
    pwsh scripts/start-dsh-agent.ps1 -Token '<从 App 面板复制>' -DryRun
    pwsh scripts/start-dsh-agent.ps1 -Token '<从 App 面板复制>'
#>
[CmdletBinding()]
param(
    [string]$Token,

    [ValidateRange(0, 65535)]
    [int]$Port = 3080,

    [switch]$DryRun,

    [string]$PatchOutput = (Join-Path $env:TEMP 'legado-dsh\legado.patch.yml'),

    [string]$AppMcpUrl = 'http://127.0.0.1:1236/mcp'
)

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($Token)) {
    throw '缺少 -Token：请先在 App「Agent 接入」面板复制 MCP 访问令牌，再运行本脚本（-Token <令牌>）。'
}

$tokenValue = $Token.Trim()
if ($tokenValue -match '[\r\n\t]') {
    throw '令牌包含换行或制表符，请从 App「Agent 接入」面板重新复制。'
}
if ([string]::IsNullOrWhiteSpace($AppMcpUrl)) {
    $AppMcpUrl = 'http://127.0.0.1:1236/mcp'
}
if ($AppMcpUrl -match '[\r\n]') {
    throw 'AppMcpUrl 不能包含换行。'
}
if ([string]::IsNullOrWhiteSpace($PatchOutput)) {
    throw '-PatchOutput 不能为空。'
}

# 解析输出路径，并拒绝写入 $DSH_HOME 下的任何文件。
$outFull = [System.IO.Path]::GetFullPath($PatchOutput)
if (-not [string]::IsNullOrWhiteSpace($env:DSH_HOME)) {
    $dshHomeFull = [System.IO.Path]::GetFullPath($env:DSH_HOME).TrimEnd('\', '/')
    if ($dshHomeFull.Length -gt 0) {
        $dshHomePrefix = $dshHomeFull + [System.IO.Path]::DirectorySeparatorChar
        if ($outFull.Equals($dshHomeFull, [System.StringComparison]::OrdinalIgnoreCase) -or
            $outFull.StartsWith($dshHomePrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "拒绝写入 `$DSH_HOME 下的路径：$outFull；请用 -PatchOutput 指向其他位置（默认 `$env:TEMP\legado-dsh\legado.patch.yml）。"
        }
    }
}

$templatePath = Join-Path (Join-Path $PSScriptRoot 'dsh') 'legado.patch.example.yml'
if (-not (Test-Path -LiteralPath $templatePath -PathType Leaf)) {
    throw "找不到 patch 模板：$templatePath（请确认 scripts/dsh/legado.patch.example.yml 存在）。"
}

$template = [System.IO.File]::ReadAllText($templatePath)
if ($template.IndexOf('__LEGADO_TOKEN__') -lt 0) {
    throw "patch 模板缺少令牌占位符：$templatePath"
}

# 令牌写入 YAML 双引号标量（转义反斜杠与双引号）。
$tokenYaml = '"' + $tokenValue.Replace('\', '\\').Replace('"', '\"') + '"'
$content = $template.Replace('__LEGADO_TOKEN__', $tokenYaml)

$defaultMcpUrl = 'http://127.0.0.1:1236/mcp'
if ($AppMcpUrl -ne $defaultMcpUrl) {
    $urlPattern = '(?m)^([ \t]*url:[ \t]*)' + [regex]::Escape($defaultMcpUrl) + '[ \t]*\r?$'
    if ($content -notmatch $urlPattern) {
        throw "patch 模板中未找到默认 MCP 端点 $defaultMcpUrl，无法替换 -AppMcpUrl。"
    }
    $urlYaml = $AppMcpUrl.Replace('\', '\\').Replace('"', '\"').Replace('$', '$$')
    $content = $content -replace $urlPattern, ('${1}"' + $urlYaml + '"')
}

$outDir = Split-Path -Parent $outFull
try {
    if (-not (Test-Path -LiteralPath $outDir -PathType Container)) {
        [System.IO.Directory]::CreateDirectory($outDir) | Out-Null
    }
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($outFull, $content, $utf8NoBom)
} catch {
    throw "写入 patch 文件失败：$outFull（$($_.Exception.Message)）"
}

$dshArguments = @('--profile', 'web', '--patch', $outFull, '--no-open', '--port', [string]$Port)
$displayArgs = @()
foreach ($arg in $dshArguments) {
    if ($arg -match '[\s"]') {
        $displayArgs += '"' + $arg.Replace('"', '\"') + '"'
    } else {
        $displayArgs += $arg
    }
}
$commandLine = 'dsh ' + ($displayArgs -join ' ')

Write-Host "patch 已生成：$outFull"
Write-Host "将执行：$commandLine"

if ($DryRun) {
    exit 0
}

Write-Host '正在启动 dsh：会话 URL 会出现在 dsh 的 stdout 中。'
Write-Host '提示：请保持 legado-cross App 运行，并在 App「Agent 接入」面板打开总开关。'
Write-Host '提示：在 App 中轮换 token 后，需要重新运行本脚本以重新生成 patch 并重启 dsh。'

$LASTEXITCODE = 0
try {
    & dsh @dshArguments
} catch {
    throw "启动 dsh 失败：$($_.Exception.Message)。请确认已安装 dsh 0.3.0-rc.3（Node >= 24.9）且 dsh 在 PATH 中。"
}
exit $LASTEXITCODE
