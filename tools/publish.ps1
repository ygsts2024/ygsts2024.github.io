#Requires -Version 5.1
<#
.SYNOPSIS
  生成 daily-log.json 并推送到 GitHub Pages 仓库。

.DESCRIPTION
  流程：解析日志 → 有变化才提交 → 拉取远端 → 推送。
  任何一步失败都只记录日志、返回 0，不阻断后续流程（和参考站的做法一致）。

  身份验证：优先读环境变量 GITHUB_TOKEN，其次读仓库根目录的 .token 文件。
  .token 只放本机，已在 .gitignore 里，不会被提交。

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File tools\publish.ps1
  powershell -ExecutionPolicy Bypass -File tools\publish.ps1 -NoPush
#>
param(
  [string]$RepoRoot = '',
  [switch]$NoPush,
  [switch]$Quiet,
  [int]$VerifyCount = 0,
  [int]$VerifyIntervalSec = 15
)

$ErrorActionPreference = 'Stop'

if (-not $RepoRoot) { $RepoRoot = Split-Path -Parent $PSScriptRoot }
$LocalDir = Join-Path $RepoRoot '.local'
if (-not (Test-Path -LiteralPath $LocalDir)) { New-Item -ItemType Directory -Force -Path $LocalDir | Out-Null }
$LogFile = Join-Path $LocalDir 'publish.log'
$TokenFile = Join-Path $RepoRoot '.token'
$DataFiles = @('daily-log.json', 'daily-log.js', 'daily-log-config.json')

function Write-Log([string]$msg, [string]$level = 'INFO') {
  $line = '[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] [' + $level + '] ' + $msg
  if (-not $Quiet) { Write-Host $line }
  try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 } catch { }
}

function Resolve-Git {
  $bundled = Join-Path $RepoRoot '.tools\mingit\cmd\git.exe'
  if (Test-Path -LiteralPath $bundled) { return $bundled }
  $cmd = Get-Command git -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }
  return $null
}

$git = Resolve-Git
if (-not $git) {
  Write-Log '找不到 git：请把便携版放在 .tools\mingit，或把 git 加入 PATH' 'ERROR'
  exit 0
}

# 定时任务、结束事件和复查共用同一把锁，避免同时改写摘要和 Git 索引。
try {
  $guard = [IO.File]::Open((Join-Path $LocalDir 'publish.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
} catch {
  Write-Log '无法取得发布锁，本轮跳过' 'WARN'
  exit 0
}
try {
  & (Join-Path $PSScriptRoot 'build-daily.ps1') -RepoRoot $RepoRoot -Quiet:$Quiet
  if ($LASTEXITCODE -ne 0) { throw '日志生成未完成' }
} catch {
  $guard.Dispose()
  Write-Log ('生成失败，取消本轮发布：' + $_.Exception.Message) 'ERROR'
  exit 0
}

Push-Location $RepoRoot
try {
  $env:GIT_TERMINAL_PROMPT = '0'
  $env:GIT_ASKPASS = ''

  function Invoke-Git([string[]]$gitArgs) {
    # git 的正常信息也走 stderr，这里重定向到临时文件，避免被当成 PowerShell 异常
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $errFile = Join-Path $LocalDir 'git-stderr.tmp'
    try {
      $output = & $git @gitArgs 2>$errFile
      $code = $LASTEXITCODE
      $errText = ''
      if (Test-Path -LiteralPath $errFile) { $errText = [System.IO.File]::ReadAllText($errFile, [System.Text.Encoding]::UTF8).Trim() }
    } finally {
      $ErrorActionPreference = $prevEap
      Remove-Item -LiteralPath $errFile -ErrorAction SilentlyContinue
    }
    $all = (@($output) | ForEach-Object { [string]$_ }) -join "`n"
    if ($errText) { $all = ($all + "`n" + $errText).Trim() }
    return [pscustomobject]@{ Code = $code; Output = $all.Trim() }
  }

  # 仓库还没初始化时直接退出，避免产生奇怪的状态
  $check = Invoke-Git @('rev-parse', '--is-inside-work-tree')
  if ($check.Code -ne 0) {
    Write-Log '当前目录不是 git 仓库，先初始化再用本脚本' 'ERROR'
    exit 0
  }

  # ---------- 2. 有变化才提交 ----------
  $added = Invoke-Git (@('add', '--') + $DataFiles)
  if ($added.Code -ne 0) { throw '暂存摘要失败' }
  $staged = Invoke-Git (@('diff', '--cached', '--quiet', '--') + $DataFiles)
  if ($staged.Code -notin @(0, 1)) { throw '无法检查摘要差异' }
  $hasChanges = ($staged.Code -eq 1)

  # 从暂存的摘要差异读取实际变更日期，避免回填时把发布日期当运行日。
  $delta = Invoke-Git @('diff', '--cached', '-U0', '--', 'daily-log.json')
  if ($delta.Code -ne 0) { throw '日期检查失败' }
  $days = @([regex]::Matches($delta.Output, '(?m)^[+-]\s*"date":\s*"([0-9-]+)"') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
  $today = if ($days.Count) { $days -join ',' } else { '摘要更新' }
  if ($hasChanges) {
    $msg = 'chore(daily): ' + $today + ' 日常结果'
    $commit = Invoke-Git (@('commit', '--only', '-m', $msg, '--') + $DataFiles)
    if ($commit.Code -ne 0) {
      throw ('提交失败：' + $commit.Output)
    } else {
      Write-Log ('已提交：' + $msg)
    }
  } else {
    Write-Log '数据没有变化，不提交'
  }

  if ($NoPush) { exit 0 }

  # ---------- 3. 读取 token ----------
  $token = $env:GITHUB_TOKEN
  if (-not $token -and (Test-Path -LiteralPath $TokenFile)) {
    $token = (Get-Content -LiteralPath $TokenFile -Raw -Encoding UTF8).Trim()
  }
  if (-not $token) {
    Write-Log '没有 GITHUB_TOKEN 也没有 .token，跳过推送' 'WARN'
    exit 0
  }

  $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('x-access-token:' + $token))
  $auth = 'http.https://github.com/.extraheader=AUTHORIZATION: basic ' + $b64

  # ---------- 4. 拉取远端 ----------
  $pull = Invoke-Git @('-c', $auth, 'pull', '--rebase', '--autostash', 'origin', 'main')
  if ($pull.Code -ne 0) {
    Write-Log ('拉取失败（继续尝试推送）：' + $pull.Output) 'WARN'
    [void](Invoke-Git @('rebase', '--abort'))
  }

  # ---------- 5. 没有新提交就不用推送 ----------
  $pending = Invoke-Git @('rev-list', '--count', 'origin/main..HEAD')
  if (-not $hasChanges -and $pending.Code -eq 0 -and $pending.Output -eq '0' -and $VerifyCount -eq 0) {
    Write-Log '没有新提交，跳过推送'
    exit 0
  }

  # ---------- 6. 推送（重试 3 次） ----------
  $proxy = 'http://127.0.0.1:7897'
  $proxyReady = $false
  try {
    $client = New-Object System.Net.Sockets.TcpClient
    $proxyReady = $client.ConnectAsync('127.0.0.1', 7897).Wait(800)
    $client.Dispose()
  } catch { $proxyReady = $false }

  $pushed = $false
  for ($attempt = 1; $attempt -le 3; $attempt++) {
    $pushArgs = @('-c', $auth)
    if ($attempt -eq 3 -and $proxyReady) { $pushArgs += @('-c', ('http.proxy=' + $proxy), '-c', ('https.proxy=' + $proxy)) }
    $pushArgs += @('push', 'origin', 'main')

    $push = Invoke-Git $pushArgs
    if ($push.Code -eq 0) {
      Write-Log 'push 成功'
      $pushed = $true
      break
    }
    Write-Log ("push 第 $attempt 次失败：" + $push.Output) 'WARN'
    if ($attempt -lt 3) { Start-Sleep -Seconds 15 }
  }

  if (-not $pushed) {
    Write-Log 'push 仍失败，保留本地提交，稍后重试' 'ERROR'
  }

  $status = Invoke-Git @('status', '--porcelain')
  if ($status.Output) { Write-Log ('工作区还有未提交文件：' + $status.Output) 'WARN' }
} catch {
  Write-Log ('发布流程异常：' + $_.Exception.Message) 'ERROR'
} finally {
  $guard.Dispose()
  Pop-Location
}

# 一条龙收尾时再读取日志三次：只补晚到的变化，不重复提交相同数据。
for ($verify = 1; $verify -le $VerifyCount; $verify++) {
  Start-Sleep -Seconds $VerifyIntervalSec
  Write-Log ("复查 $verify/$VerifyCount：重新读取日志并检查发布状态")
  & $PSCommandPath -RepoRoot $RepoRoot -Quiet:$Quiet
}

exit 0
