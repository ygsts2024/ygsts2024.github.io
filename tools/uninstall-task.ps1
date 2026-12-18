#Requires -Version 5.1
<#
.SYNOPSIS
  删除每日发布计划任务。
#>
param(
  [string]$TaskName = 'ygsts2024-independent-publish'
)

$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if (-not $task) {
  Write-Host ('没有找到计划任务：' + $TaskName)
  exit 0
}

Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
Write-Host ('[ok] 已删除计划任务：' + $TaskName)
