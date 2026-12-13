#Requires -Version 5.1
<#
.SYNOPSIS
  解析「绝区零一条龙」的每日日志，生成站点用的 daily-log.json（以及给本地预览用的 daily-log.js）。

.DESCRIPTION
  归档按文件名定日，未轮转的 log.txt 按最后写入的本地日期定日，不能用发布当天。
  一条龙每跑完一轮会在日志里写「指令[ 一条龙 ] 执行成功」；中途关掉或报错则没有这行。

  规则：
  - 一个「实例」= 一条龙配置里的一个账号（config\01、config\02……）。
  - 同一天同一实例跑了多次（补跑）只保留最后一次。
  - UID、账号、密码一律不读、不写，只公开实例编号、开始时间和耗时。
  - 只保留最近 $KeepDays 天，历史记录和旧 JSON 合并，日志被删也不会丢。
  - 只接受有明确成功或失败标记的轮次，不把文件末尾当作失败。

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
    throw '日期排除配置读取失败，停止发布'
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

function New-Segment([int]$instance, [datetime]$start) {
  return [pscustomobject]@{
    Instance = $instance
    Start    = $start
    End      = $null
    Ok       = $false
    HasApps  = $false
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
  $snapshot = Get-Item -LiteralPath $filePath
  $lines = Read-LogLines -filePath $filePath
  $after = Get-Item -LiteralPath $filePath
  if ($after.LastWriteTimeUtc -ne $snapshot.LastWriteTimeUtc -or $after.Length -ne $snapshot.Length) {
    throw '读取时日志正在变化，等待下一次发布'
  }
  $dayStart = [datetime]::ParseExact($dateStr, 'yyyy-MM-dd', $Invariant)
  if ($snapshot.Name -eq 'log.txt' -and $snapshot.LastWriteTime.Date -ne $dayStart) {
    throw '读取时日志已轮转，等待下一次发布'
  }
  $now = Get-Date
  $instance = 1
  $session = $null
  $cur = $null
  $all = New-Object System.Collections.ArrayList

  foreach ($line in $lines) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    $m = [regex]::Match($line, $LineRe)
    if (-not $m.Success) { continue }

    $ts = $dayStart.AddHours([int]$m.Groups[1].Value).AddMinutes([int]$m.Groups[2].Value).AddSeconds([int]$m.Groups[3].Value).AddMilliseconds([int]$m.Groups[4].Value)
    $ts = [datetime]::SpecifyKind($ts, [System.DateTimeKind]::Local)
    if ($ts -gt $now) { throw "日志包含未来时间：$ts，停止本轮发布" }
    if ($m.Groups[5].Value -match '^runtime_launcher\.py ' -and $line -match 'OneDragon 集成启动器') {
      $session = $null
      $cur = $null
      $instance = 1
      continue
    }

    # 记录当前实例编号（一条龙在切换实例时也会打印）
    $im = [regex]::Match($line, '开始加载实例配置\s+(\d+)')
    if ($im.Success) {
      $newInstance = [int]$im.Groups[1].Value
      $instance = $newInstance
      if ($null -ne $session) {
        if ($null -ne $cur -and $cur.HasApps) {
          $cur.End = $ts
          [void]$session.Segments.Add($cur)
          $cur = New-Segment $newInstance $ts
        } elseif ($null -ne $cur) {
          $cur.Instance = $newInstance
        }
      }
      continue
    }

    # 新的开始标记会丢弃上一轮没有终态的片段。
    if ($line -match '指令\[ 一条龙 \] 节点 检测游戏窗口 返回状态') {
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
      foreach ($seg in $session.Segments) {
        if ($seg.End -ge $seg.Start) { [void]$all.Add($seg) }
      }
      $session = $null
    }
  }
  # 文件结尾不是失败标记；未完成的轮次不参与汇总，包括归档日志。
  return $all.ToArray()
}

function Get-DayEntries([string]$dateStr, [string]$filePath) {
  $segments = @(Get-DaySegments -filePath $filePath -dateStr $dateStr)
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
  throw "日志目录不存在：$LogDir"
}

$files = @{}
foreach ($f in (Get-ChildItem -LiteralPath $LogDir -File -ErrorAction Stop)) {
  if ($f.Name -match '^log\.txt\.(\d{4}-\d{2}-\d{2})$') {
    $files[$Matches[1]] = $f.FullName
  } elseif ($f.Name -eq 'log.txt') {
    # 午夜后直到首次写入前，活动文件仍是上一天的。相同日期以归档为准。
    $day = $f.LastWriteTime.ToString('yyyy-MM-dd', $Invariant)
    if (-not $files.ContainsKey($day)) { $files[$day] = $f.FullName }
  }
}

$newEntries = New-Object System.Collections.ArrayList
foreach ($day in ($files.Keys | Sort-Object)) {
  if (($Date -and $day -ne $Date) -or $ExcludeDates -contains $day) { continue }
  $entry = Get-DayEntries -dateStr $day -filePath $files[$day]
  if ($null -eq $entry) {
    Write-Info "[skip] $day 没有完整的运行记录，跳过"
    continue
  }
  [void]$newEntries.Add($entry)
  Write-Info "[ok] $day 成功 $($entry.Success) / 失败 $($entry.Fail)"
}

# 旧数据合并（日志只留几天，历史要靠 JSON 自己攒）
$oldLogs = @()
if (Test-Path -LiteralPath $OutJson) {
  try {
    $old = Get-Content -LiteralPath $OutJson -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($old -and $old.logs) { $oldLogs = @($old.logs) }
  } catch {
    throw '历史摘要解析失败，停止发布，防止历史丢失'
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
