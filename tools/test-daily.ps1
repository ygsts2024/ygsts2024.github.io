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
$head=git rev-parse HEAD
Check-Report 0
if((git rev-parse HEAD) -ne $head -or !(Get-Content .local/publish-status.json -Raw|ConvertFrom-Json).pending){throw '重复提交或漏掉补发'}
"[23:50:00.000] [x] [INFO]: $start"|Set-Content logs/log.txt.2099-01-01 -Encoding UTF8
Check-Report 11
if((git rev-parse HEAD) -ne $head){throw '误提交'}
Write-Host '通过'
