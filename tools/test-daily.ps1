#Requires -Version 5.1
$ErrorActionPreference='Stop'
$root=Join-Path $env:TEMP ("daily-"+[guid]::NewGuid())
$env:ZZZ_LOG_DIR=(New-Item -ItemType Directory "$root\logs").FullName
Set-Location $root
git init -q -b main
git config user.name test
git config user.email test@example.invalid
'{"excludeDates":[]}'|Set-Content daily-log-config.json
git add daily-log-config.json
git commit -qm initial
git update-ref refs/remotes/origin/main HEAD
function Check-Report([int]$expected){
  powershell -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\publish.ps1" -RepoRoot $root -NoPush
  if($LASTEXITCODE -ne $expected){throw "期望 $expected 实际 $LASTEXITCODE"}
}
$start='指令[ 一条龙 ] 节点 检测游戏窗口 返回状态 开始'
@("[23:00:00.000] [x] [INFO]: $start","[23:01:00.000] [x] [INFO]: 指令[ 一条龙 ] 执行失败","[23:10:00.000] [x] [INFO]: $start","[23:50:00.000] [x] [INFO]: $start")|Set-Content logs/log.txt.2024-01-01 -Encoding UTF8
'[00:15:00.000] [x] [INFO]: 指令[ 一条龙 ] 执行成功'|Set-Content logs/log.txt.2024-01-02 -Encoding UTF8
Check-Report 0
$d=(Get-Content daily-log.json -Raw -Encoding UTF8|ConvertFrom-Json).logs[0]
if($d.date -ne '2024-01-01' -or $d.success -ne 1 -or $d.accounts[0].durSec -ne 1500 -or ($d.runs.status -join ',') -ne 'fail,interrupted,success'){throw '跨日或重试错误'}
$all=Get-Content daily-log.json -Raw -Encoding UTF8|ConvertFrom-Json
if($all.schemaVersion -ne 2){throw 'schemaVersion 错误'}
if($d.runs[0].failureTypes -notcontains 'incomplete'){throw '失败分类错误'}
if($d.runs[1].failureTypes -notcontains 'interrupted'){throw '中断分类错误'}
if(-not $d.runs[0].end -or -not $d.runs[2].end){throw '缺少结束时间'}
$head=git rev-parse HEAD
Check-Report 0
if((git rev-parse HEAD) -ne $head -or !(Get-Content .local/publish-status.json -Raw|ConvertFrom-Json).pending){throw '重复提交或漏掉补发'}
@("[10:00:00.000] [x] [INFO]: $start","[10:05:00.000] [x] [INFO]: 指令[ 执行应用组 one_dragon ] 节点 获取应用组配置 -> 执行应用 返回状态 应用已完成 邮件","[10:06:00.000] [x] [INFO]: 开始加载实例配置 2","[10:06:00.100] [x] [INFO]: 指令[ 一条龙 ] 节点 运行应用组 -> 切换实例配置 返回状态 成功","[10:06:30.000] [x] [INFO]: 指令[ 一条龙 ] 执行失败")|Set-Content logs/log.txt.2024-01-03 -Encoding UTF8
Check-Report 0
$d3=(Get-Content daily-log.json -Raw -Encoding UTF8|ConvertFrom-Json).logs[0]
if($d3.date -ne '2024-01-03' -or $d3.success -ne 1 -or $d3.fail -ne 1 -or -not $d3.accounts[0].ok -or $d3.accounts[1].ok){throw '跨实例失败归属错误'}
if(($d3.runs.status -join ',') -ne 'success,fail'){throw '跨实例运行状态错误'}
$head=git rev-parse HEAD
"[23:50:00.000] [x] [INFO]: $start"|Set-Content logs/log.txt.2099-01-01 -Encoding UTF8
Check-Report 11
if((git rev-parse HEAD) -ne $head){throw '误提交'}
Write-Host '通过'
