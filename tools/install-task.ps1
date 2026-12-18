#Requires -Version 5.1
<#
.SYNOPSIS
  注册「每 15 分钟检查一次、有新的日常结果就推送」的计划任务。

.DESCRIPTION
  平时什么都不做：publish.ps1 会先解析日志，数据没变化就直接退出。
  所以定时跑很便宜，也不用盯着一条龙什么时候结束。
#>
param(
  [string]$RepoRoot = '',
  [int]$IntervalMinutes = 15,
  [string]$TaskName = 'ygsts2024-independent-publish'
)

$ErrorActionPreference = 'Stop'
if (-not $RepoRoot) { $RepoRoot = Split-Path -Parent $PSScriptRoot }
$script = Join-Path $RepoRoot 'tools\publish.ps1'
if (-not (Test-Path -LiteralPath $script)) { throw "找不到 $script" }

$action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" `
  -Argument ('-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $script + '" -Quiet') `
  -WorkingDirectory $RepoRoot

$trigger = New-ScheduledTaskTrigger -Once -At ((Get-Date).AddMinutes(1)) `
  -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes)

$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable `
  -MultipleInstances IgnoreNew `
  -ExecutionTimeLimit (New-TimeSpan -Minutes 12) -RestartCount 2 -RestartInterval (New-TimeSpan -Minutes 3) `
  -AllowStartIfOnBatteries `
  -DontStopIfGoingOnBatteries

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings `
  -Description '解析绝区零一条龙日志，有新结果就推送到 ygsts2024.github.io' -Force | Out-Null

Write-Host ('[ok] 已注册计划任务：' + $TaskName + '（每 ' + $IntervalMinutes + ' 分钟检查一次）')
Write-Host ('     查看：Get-ScheduledTask -TaskName ' + $TaskName)
Write-Host ('     删除：powershell -ExecutionPolicy Bypass -File tools\uninstall-task.ps1')
