#Requires -Version 5.1
<#
.SYNOPSIS
  解析「绝区零一条龙」的每日日志，生成站点用的 daily-log.json（以及给本地预览用的 daily-log.js）。

.DESCRIPTION
  数据来源：<一条龙目录>\.log\log.txt.YYYY-MM-DD（历史）与 log.txt（当天）。
  一条龙每跑完一轮会在日志里写「指令[ 一条龙 ] 执行成功」；中途关掉或报错则没有这行。

  规则：
  - 一个「实例」= 一条龙配置里的一个账号（config\01、config\02……）。
  - 同一天同一实例跑了多次（补跑）只保留最后一次。
  - UID、账号、密码一律不读、不写，只公开实例编号、开始时间和耗时。
  - 只保留最近 $KeepDays 天，历史记录和旧 JSON 合并，日志被删也不会丢。
  - 当天还有没跑完的实例时跳过当天，避免把「跑了一半」当成失败发出去。

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File tools\build-daily.ps1
  powershell -ExecutionPolicy Bypass -File tools\build-daily.ps1 -Date 2026-12-04
#>
param(
  [string]$RepoRoot = '',
  [string]$LogDir = '',
  [string]$Date = '',
  [int]$KeepDays = 30,
  [switch]$Quiet
)

$ErrorActionPreference = 'Stop'

if (-not $RepoRoot) { $RepoRoot = Split-Path -Parent $PSScriptRoot }
if (-not $LogDir) {
  if ($env:ZZZ_LOG_DIR) { $LogDir = $env:ZZZ_LOG_DIR }
  else { $LogDir = 'D:\zenlesszonezero\.log' }
}

$OutJson = Join-Path $RepoRoot 'daily-log.json'
$OutJs = Join-Path $RepoRoot 'daily-log.js'
$ExcludeFile = Join-Path $RepoRoot 'daily-log-config.json'
$ExcludeDates = @()
if (Test-Path -LiteralPath $ExcludeFile) {
  try {
    $excludeConfig = Get-Content -LiteralPath $ExcludeFile -Raw -Encoding UTF8 | ConvertFrom-Json
    $ExcludeDates = @($excludeConfig.excludeDates)
  } catch {
    Write-Info "[warn] 日期排除配置读取失败：$($_.Exception.Message)"
  }
}
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$Invariant = [System.Globalization.CultureInfo]::InvariantCulture

function Write-Info([string]$msg) {
  if (-not $Quiet) { Write-Host ('[' + (Get-Date -Format 'HH:mm:ss') + '] ' + $msg) }
}

# ---------- JSON 输出（手写，避免不同 PowerShell 版本格式不一致） ----------

function ConvertTo-JsonText([string]$value) {
  $sb = New-Object System.Text.StringBuilder
  foreach ($ch in $value.ToCharArray()) {
    switch ([int]$ch) {
      34 { [void]$sb.Append('\"'); continue }   # "
      92 { [void]$sb.Append('\\'); continue }   # \
      10 { [void]$sb.Append('\n'); continue }
      13 { [void]$sb.Append('\r'); continue }
      9 { [void]$sb.Append('\t'); continue }
      default {
        if ([int]$ch -lt 32) { [void]$sb.Append(('\u{0:x4}' -f [int]$ch)) }
        else { [void]$sb.Append($ch) }
        continue
      }
    }
  }
  return '"' + $sb.ToString() + '"'
}

# ---------- 日志解析 ----------

$LineRe = '^\[(\d{2}):(\d{2}):(\d{2})\.(\d{3})\] \[([^\]]+)\] \[[A-Z]+\]: (.*)$'

# 这些模块的输出只说明启动器在跑，不代表一条龙还在执行
$LauncherLoggers = @('runtime_launcher.py', 'git_service.py', 'launcher_update.py')

function New-Segment([int]$instance, [datetime]$start) {
  return [pscustomobject]@{
    Instance = $instance
    Start    = $start
    End      = $null
    Ok       = $false
    HasApps  = $false
    Open     = $false
  }
}

function Read-LogLines([string]$filePath) {
  # 日志正被一条龙写入时也要能读：允许共享读写
  $stream = New-Object System.IO.FileStream($filePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
  try {
    $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8, $true)
    $text = $reader.ReadToEnd()
    return $text -split "`r?`n"
  } finally {
    $stream.Dispose()
  }
}

function Get-DaySegments([string]$filePath, [string]$dateStr) {
  $lines = Read-LogLines -filePath $filePath
  $dayStart = [datetime]::ParseExact($dateStr, 'yyyy-MM-dd', $Invariant)
  $lastTs = $null
  $lastRunTs = $null
  $instance = 1
  $session = $null
  $cur = $null
  $all = New-Object System.Collections.ArrayList

  $addSegments = {
    param($sess)
    foreach ($seg in $sess.Segments) {
      if ($null -eq $seg.End -and $null -ne $lastTs) { $seg.End = $lastTs }
      [void]$all.Add($seg)
    }
  }

  foreach ($line in $lines) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    $m = [regex]::Match($line, $LineRe)
    if (-not $m.Success) { continue }

    $ts = $dayStart.AddHours([int]$m.Groups[1].Value).AddMinutes([int]$m.Groups[2].Value).AddSeconds([int]$m.Groups[3].Value).AddMilliseconds([int]$m.Groups[4].Value)
    $ts = [datetime]::SpecifyKind($ts, [System.DateTimeKind]::Local)
    $lastTs = $ts
    $logger = ($m.Groups[5].Value -split '\s+')[0]
    if ($LauncherLoggers -notcontains $logger) { $lastRunTs = $ts }

    # 记录当前实例编号（一条龙在切换实例时也会打印）
    $im = [regex]::Match($line, '开始加载实例配置\s+(\d+)')
    if ($im.Success) {
      $newInstance = [int]$im.Groups[1].Value
      if ($null -ne $session) {
        if ($null -ne $cur -and $cur.HasApps) {
          $cur.End = $ts
          [void]$session.Segments.Add($cur)
          $cur = New-Segment $newInstance $ts
        } elseif ($null -ne $cur) {
          $cur.Instance = $newInstance
        }
      } else {
        $instance = $newInstance
      }
      continue
    }

    # 一条龙开始
    if ($null -eq $session -and $line -match '指令\[ 一条龙 \] 节点 检测游戏窗口 返回状态') {
      $session = @{ Segments = (New-Object System.Collections.ArrayList); Ok = $false }
      $cur = New-Segment $instance $ts
      continue
    }

    # 应用组里跑过应用：算这个实例真的跑了
    if ($null -ne $cur -and $line -match '指令\[ 执行应用组 .* \] 节点 .*-> 执行应用 ') {
      $cur.HasApps = $true
      continue
    }

    # 一条龙结束
    if ($null -ne $session) {
      if ($line -match '指令\[ 一条龙 \] 执行成功') {
        $session.Ok = $true
      } elseif ($line -match '指令\[ 一条龙 \] 执行失败') {
        $session.Ok = $false
      } else {
        continue
      }
      if ($null -ne $cur) {
        if ($null -eq $cur.Start) { $cur.Start = $ts }
        $cur.End = $ts
        [void]$session.Segments.Add($cur)
        $cur = $null
      }
      foreach ($seg in $session.Segments) { $seg.Ok = $session.Ok }
      & $addSegments $session
      $session = $null
      continue
    }
  }

  # 日志结束时还没等到「执行成功」：说明被中断了
  $openSession = $false
  if ($null -ne $session) {
    $openSession = $true
    $endTs = $lastRunTs
    if ($null -eq $endTs) { $endTs = $lastTs }
    if ($null -ne $cur) {
      $cur.End = $endTs
      [void]$session.Segments.Add($cur)
      $cur = $null
    }
    foreach ($seg in $session.Segments) {
      $seg.Ok = $false
      $seg.Open = $true
      if ($null -eq $seg.End) { $seg.End = $endTs }
    }
    & $addSegments $session
  }

  return @{ Segments = $all; OpenSession = $openSession; LastTs = $lastTs }
}

# ---------- 汇总 ----------

function Get-DayEntries([string]$dateStr, [string]$filePath, [int]$instanceCount) {
  $parsed = Get-DaySegments -filePath $filePath -dateStr $dateStr
  $segments = $parsed.Segments

  $today = (Get-Date).ToString('yyyy-MM-dd', $Invariant)
  if ($parsed.OpenSession -and $dateStr -eq $today) {
    # 当天最后一段还没跑完：忽略它，只发布已经跑完的记录；一段都没有就等跑完再说
    $segments = @($segments | Where-Object { -not $_.Open })
  }

  if ($segments.Count -eq 0) { return $null }

  # 同一实例多次运行只留最后一次（补跑覆盖）；切换实例时产生的空片段不参与比较
  $byInstance = @{}
  foreach ($seg in $segments) {
    $key = [int]$seg.Instance
    if (-not $byInstance.ContainsKey($key)) { $byInstance[$key] = @() }
    $byInstance[$key] = @($byInstance[$key]) + $seg
  }

  $accounts = New-Object System.Collections.ArrayList
  foreach ($key in ($byInstance.Keys | Sort-Object)) {
    $runs = @($byInstance[$key])
    $withApps = @($runs | Where-Object { $_.HasApps })
    $pool = if ($withApps.Count -gt 0) { $withApps } else { $runs }
    $seg = $pool | Sort-Object { $_.Start } | Select-Object -Last 1

    $name = '实例 ' + $key.ToString('00')
    $dur = $null
    if ($null -ne $seg.Start -and $null -ne $seg.End) {
      $dur = [Math]::Max(0, [int]([Math]::Round(($seg.End - $seg.Start).TotalSeconds)))
    }
    [void]$accounts.Add([pscustomobject]@{
      Name   = $name
      Ok     = [bool]$seg.Ok
      Start  = [datetime]::SpecifyKind($seg.Start, [System.DateTimeKind]::Local)
      DurSec = $dur
    })
  }

  $okCount = @($accounts | Where-Object { $_.Ok }).Count
  return [pscustomobject]@{
    Date     = $dateStr
    Success  = $okCount
    Fail     = $accounts.Count - $okCount
    Accounts = $accounts
  }
}

# ---------- 主流程 ----------

if (-not (Test-Path -LiteralPath $LogDir)) {
  Write-Info "日志目录不存在：$LogDir"
  exit 0
}

$todayStr = (Get-Date).ToString('yyyy-MM-dd', $Invariant)
$files = New-Object System.Collections.ArrayList
foreach ($f in (Get-ChildItem -LiteralPath $LogDir -File -ErrorAction SilentlyContinue)) {
  if ($f.Name -match '^log\.txt\.(\d{4}-\d{2}-\d{2})$') {
    [void]$files.Add([pscustomobject]@{ Date = $Matches[1]; Path = $f.FullName })
  } elseif ($f.Name -eq 'log.txt') {
    [void]$files.Add([pscustomobject]@{ Date = $todayStr; Path = $f.FullName })
  }
}

$instanceCount = 1
$configDir = Join-Path (Split-Path -Parent $LogDir) 'config'
if (Test-Path -LiteralPath $configDir) {
  $n = (Get-ChildItem -LiteralPath $configDir -Directory -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match '^\d+$' }).Count
  if ($n -gt 0) { $instanceCount = $n }
}

$newEntries = New-Object System.Collections.ArrayList
foreach ($file in ($files | Sort-Object Date)) {
  if ($Date -and $file.Date -ne $Date) { continue }
  $entry = Get-DayEntries -dateStr $file.Date -filePath $file.Path -instanceCount $instanceCount
  if ($null -eq $entry) {
    Write-Info "[skip] $($file.Date) 没有完整的运行记录，跳过"
    continue
  }
  [void]$newEntries.Add($entry)
  Write-Info "[ok] $($file.Date) 成功 $($entry.Success) / 失败 $($entry.Fail)"
}

# 旧数据合并（日志只留几天，历史要靠 JSON 自己攒）
$oldLogs = @()
if (Test-Path -LiteralPath $OutJson) {
  try {
    $old = Get-Content -LiteralPath $OutJson -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($old -and $old.logs) { $oldLogs = @($old.logs) }
  } catch {
    Write-Info "[warn] 旧 daily-log.json 解析失败，按空文件处理：$($_.Exception.Message)"
  }
}

$merged = @{}
foreach ($e in $oldLogs) {
  if ($e.date -and $ExcludeDates -notcontains [string]$e.date) { $merged[[string]$e.date] = $e }
}
foreach ($e in $newEntries) {
  if ($ExcludeDates -notcontains $e.Date) { $merged[$e.Date] = $e }
}

$sorted = $merged.Keys | Sort-Object -Descending | Select-Object -First $KeepDays

# 生成 JSON 文本
$sb = New-Object System.Text.StringBuilder
[void]$sb.Append("{`n")
[void]$sb.Append('  "updatedAt": ' + (ConvertTo-JsonText ((Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.000Z', $Invariant))) + ",`n")
[void]$sb.Append('  "keepDays": ' + $KeepDays + ",`n")
[void]$sb.Append('  "source": ' + (ConvertTo-JsonText 'zenless-zone-zero-onedragon') + ",`n")
[void]$sb.Append("  `"logs`": [`n")

$logParts = New-Object System.Collections.ArrayList
foreach ($dateKey in $sorted) {
  $e = $merged[$dateKey]
  $acctParts = New-Object System.Collections.ArrayList
  foreach ($a in @($e.accounts)) {
    $startIso = ''
    if ($a.start) {
      $dt = [datetime]$a.start
      $startIso = ([datetime]::SpecifyKind($dt, [System.DateTimeKind]::Local)).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.000Z', $Invariant)
    }
    $dur = if ($null -ne $a.durSec) { [int]$a.durSec } else { $null }
    $durText = if ($null -ne $dur) { $dur } else { 'null' }
    [void]$acctParts.Add("        { `"name`": " + (ConvertTo-JsonText ([string]$a.name)) +
      ', "ok": ' + ($(if ($a.ok) { 'true' } else { 'false' })) +
      ', "start": ' + (ConvertTo-JsonText $startIso) +
      ', "durSec": ' + $durText + ' }')
  }
  $acctText = if ($acctParts.Count -gt 0) { "`n" + ($acctParts -join ",`n") + "`n      " } else { '' }
  [void]$logParts.Add("    {`n      `"date`": " + (ConvertTo-JsonText ([string]$e.date)) +
    ",`n      `"success`": $([int]$e.success),`n      `"fail`": $([int]$e.fail),`n      `"accounts`": [" + $acctText + "]`n    }")
}
if ($logParts.Count -gt 0) {
  [void]$sb.Append(($logParts -join ",`n"))
  [void]$sb.Append("`n")
}
[void]$sb.Append("  ]`n}`n")
$jsonText = $sb.ToString()

# 内容没变就不动文件，避免定时任务每次运行都发一次空提交
function Get-JsonBody([string]$text) {
  if (-not $text) { return '' }
  $lines = $text -split "`n" | Where-Object { $_ -notmatch '^\s*"updatedAt"\s*:' }
  return ($lines -join "`n").Trim()
}

$needWrite = $true
if ((Test-Path -LiteralPath $OutJson) -and (Test-Path -LiteralPath $OutJs)) {
  try {
    $existingText = [System.IO.File]::ReadAllText($OutJson, [System.Text.Encoding]::UTF8)
    if ((Get-JsonBody $existingText) -eq (Get-JsonBody $jsonText)) { $needWrite = $false }
  } catch { }
}

if ($needWrite) {
  [System.IO.File]::WriteAllText($OutJson, $jsonText, $Utf8NoBom)
  [System.IO.File]::WriteAllText($OutJs, ('window.__DAILY_LOG__ = ' + $jsonText.Trim() + ';' + "`n"), $Utf8NoBom)
  Write-Info "已写入 $OutJson（共 $($sorted.Count) 天）"
} else {
  Write-Info "数据没变化，保持原样（共 $($sorted.Count) 天）"
}

exit 0
