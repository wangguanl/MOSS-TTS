#Requires -Version 5.0
<#
.SYNOPSIS
    MOSS-TTS 本机启动/手工验证脚本（由 wanggang-run-oss 按项目改写）。
.DESCRIPTION
    日常由 voice-studio 拉起 sidecar；本脚本用于脱离 Studio 的单机排查：
    Local 1.7B 一次性合成 / Delay 8B Q4 一次性合成 / Realtime FastAPI 服务。
.PARAMETER Mode
    direct = 本机直接运行（本仓无 docker 路径）。
.PARAMETER Port
    Realtime 服务的端口搜索起点（默认 8083，占用顺延）。
.PARAMETER Service
    自动化用：跳过菜单直接启动 local / llama / realtime。
#>
[CmdletBinding()]
param(
    [ValidateSet('direct')]
    [string]$Mode = 'direct',

    [int]$Port = 0,

    [string]$Service = ''
)

$ErrorActionPreference = 'Stop'

if ($PSVersionTable.PSVersion.Major -lt 7) {
    $pwsh = Get-Command pwsh -ErrorAction SilentlyContinue
    if (-not $pwsh) {
        throw '未找到 PowerShell 7 (pwsh)。请先全局安装：winget install --id Microsoft.PowerShell -e'
    }
    $argList = @('-NoProfile', '-File', $PSCommandPath)
    foreach ($key in $PSBoundParameters.Keys) {
        $argList += "-$key"
        $val = $PSBoundParameters[$key]
        if ($val -isnot [System.Management.Automation.SwitchParameter]) {
            $argList += [string]$val
        }
    }
    & $pwsh.Source @argList
    exit $LASTEXITCODE
}

Set-Location $PSScriptRoot

$FfmpegBin = 'E:\Programs\ffmpeg-master-latest-win64-gpl\bin'
if (Test-Path $FfmpegBin) { $env:Path = "$FfmpegBin;$env:Path" }

$Python = Join-Path $PSScriptRoot '.venv\Scripts\python.exe'
$Models = 'E:\Pro\voice-studio-data\models'
$env:HF_ENDPOINT = 'https://hf-mirror.com'
$env:HF_HUB_OFFLINE = '1'

function Show-GpuStatus {
    $smi = Get-Command nvidia-smi -ErrorAction SilentlyContinue
    if (-not $smi) { Write-Warning '未检测到 nvidia-smi，跳过 GPU 检查。'; return }
    Write-Host '=== GPU 状态 ===' -ForegroundColor Cyan
    & nvidia-smi --query-gpu=name,memory.total,memory.used,memory.free,utilization.gpu --format=csv
}

function Test-PortBusy {
    param([int]$TargetPort)
    $listener = $null
    try {
        $listener = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback, $TargetPort)
        $listener.Start(); return $false
    } catch { return $true }
    finally { if ($null -ne $listener) { $listener.Stop() } }
}

function Get-FreePort {
    param([int]$StartPort, [int]$MaxTries = 50)
    if ($StartPort -lt 1) { $StartPort = 1024 }
    $end = [Math]::Min($StartPort + $MaxTries - 1, 65535)
    $p = $StartPort
    while ($p -le $end) {
        if (-not (Test-PortBusy -TargetPort $p)) {
            if ($p -ne $StartPort) { Write-Host "端口 $StartPort 已占用，顺延到 $p" -ForegroundColor Yellow }
            return $p
        }
        $p++
    }
    throw "从 $StartPort 起连续探测均被占用，放弃。"
}

function Select-ServicesInteractive {
    param([object[]]$AllServices)
    if ($AllServices.Count -eq 1) { return @($AllServices[0]) }

    Write-Host ''
    Write-Host '=== 启动哪一档？===' -ForegroundColor Cyan
    for ($i = 0; $i -lt $AllServices.Count; $i++) {
        $svc = $AllServices[$i]
        $hint = if ($svc.NeedsPort) { "端口起点 $($svc.PreferredPort)" } else { '一次性命令' }
        Write-Host ("  [{0}] {1}  ({2})" -f ($i + 1), $svc.Label, $hint)
    }
    Write-Host '  [0] 取消'
    $raw = Read-Host '请选择（默认 1）'
    if ([string]::IsNullOrWhiteSpace($raw)) { $raw = '1' }
    if ($raw.Trim() -eq '0') { throw '已取消启动。' }
    $n = 0
    if (-not [int]::TryParse($raw.Trim(), [ref]$n)) { throw "无效选项：$raw" }
    if ($n -lt 1 -or $n -gt $AllServices.Count) { throw "选项超出范围：$n" }
    return @($AllServices[$n - 1])
}

$Services = @(
    [pscustomobject]@{ Id = 'local';    Label = 'Local 1.7B（一次性合成）';   PreferredPort = 0;    NeedsPort = $false; UsesGpu = $true }
    [pscustomobject]@{ Id = 'llama';    Label = 'Delay 8B Q4（一次性合成）';  PreferredPort = 0;    NeedsPort = $false; UsesGpu = $true }
    [pscustomobject]@{ Id = 'realtime'; Label = 'Realtime 1.7B（FastAPI）';   PreferredPort = 8083; NeedsPort = $true;  UsesGpu = $true }
)

function Start-ProjectService {
    param([Parameter(Mandatory)][object]$Service, [Parameter(Mandatory)][string]$RunMode, [int]$ListenPort = 0)

    if (-not (Test-Path $Python)) {
        throw "缺少 venv：$Python。先按 RUN.md 创建并安装依赖。"
    }

    switch ($Service.Id) {
        'local' {
            $text = Read-Host '要合成的文本'
            if ([string]::IsNullOrWhiteSpace($text)) { throw '文本为空。' }
            $ref = Read-Host '参考音路径（可留空 = 不克隆）'
            $out = Join-Path $PSScriptRoot 'output_local.wav'
            $args = @('scripts\moss_local_once.py', '--model', (Join-Path $Models 'MOSS-TTS-Local-Transformer'), '--codec', (Join-Path $Models 'MOSS-Audio-Tokenizer'), '--text', $text, '--output', $out)
            if (-not [string]::IsNullOrWhiteSpace($ref)) { $args += @('--reference', $ref) }
            & $Python @args
            Write-Host "输出：$out" -ForegroundColor Green
        }
        'llama' {
            $text = Read-Host '要合成的文本'
            if ([string]::IsNullOrWhiteSpace($text)) { throw '文本为空。' }
            $out = Join-Path $PSScriptRoot 'output_llama.wav'
            & $Python -m moss_tts_delay.llama_cpp --config 'configs\llama_cpp\default.yaml' --text $text --output $out
            Write-Host "输出：$out" -ForegroundColor Green
        }
        'realtime' {
            $port = if ($ListenPort -gt 0) { $ListenPort } else { 8083 }
            & $Python 'moss_tts_realtime\fast_api.py' `
                --model_path (Join-Path $Models 'MOSS-TTS-Realtime') `
                --tokenizer_path (Join-Path $Models 'MOSS-TTS-Realtime') `
                --codec_model_path (Join-Path $Models 'MOSS-Audio-Tokenizer') `
                --port $port
        }
        default { throw "未知服务：$($Service.Id)" }
    }
}

Show-GpuStatus

if ($Service) {
    $match = @($Services | Where-Object { $_.Id -eq $Service })
    if ($match.Count -eq 0) { throw "未知服务 Id：$Service。可选：$($Services.Id -join ', ')" }
    $chosen = $match
} else {
    $chosen = Select-ServicesInteractive -AllServices $Services
}

$svc = $chosen[0]
$listen = 0
if ($svc.NeedsPort) {
    $startPort = if ($Port -gt 0) { $Port } else { $svc.PreferredPort }
    $listen = Get-FreePort -StartPort $startPort
    Write-Host "$($svc.Label) 使用端口 $listen" -ForegroundColor Cyan
}

Start-ProjectService -Service $svc -RunMode $Mode -ListenPort $listen
