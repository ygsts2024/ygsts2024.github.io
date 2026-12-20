#Requires -Version 5.1
param([string]$RepoRoot=(Split-Path $PSScriptRoot), [string]$LogDir=$env:ZZZ_LOG_DIR,
  [string]$Date='', [ValidateRange(1,3650)][int]$KeepDays=30, [switch]$Quiet, [switch]$Full)
$ErrorActionPreference='Stop'
if(!$LogDir){$LogDir='D:\zenlesszonezero\.log'}
$RepoRoot=(Resolve-Path $RepoRoot).Path
$localDir=Join-Path $RepoRoot '.local'
[void][IO.Directory]::CreateDirectory($localDir)
$config=Join-Path $RepoRoot 'daily-log-config.json'
$exclude=@()
if(Test-Path $config){
  $cfg=Get-Content $config -Raw -Encoding UTF8 | ConvertFrom-Json
  if($cfg.excludeDates -isnot [array] -or @($cfg.excludeDates | Where-Object {$_ -notmatch '^\d{4}-\d\d-\d\d$'}).Count){throw '配置无效'}
  $exclude=$cfg.excludeDates
}
function Save-Text([string]$path,[string]$value){
  if([IO.File]::Exists($path) -and [IO.File]::ReadAllText($path) -ceq $value){return}
  $temp=Join-Path $localDir ([guid]::NewGuid().ToString())
  [IO.File]::WriteAllText($temp,$value)
  Move-Item -LiteralPath $temp -Destination $path -Force
}
function Format-Utc([datetime]$time){$time.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ')}
# 仅缓存时间、事件类型和实例编号。每天首次检查重新扫描全部文件。
function Read-Events([IO.FileInfo]$file,[string]$day){
  $cache=Join-Path $localDir ($file.Name+'.events.json')
  $key="v4|$($file.FullName)|$day|$($file.Length)|$($file.LastWriteTimeUtc.Ticks)|$(Get-Date -Format yyyyMMdd)"
  if(!$Full -and (Test-Path $cache)){
    try {
      $saved=Get-Content $cache -Raw -Encoding UTF8 | ConvertFrom-Json
      if($saved.key -ceq $key -and $saved.events -is [array]){return $saved.events}
    } catch {}
  }
  if(!$Quiet){Write-Host "扫描 $day"}
  $events=New-Object Collections.ArrayList
  $stream=[IO.File]::Open($file.FullName,'Open','Read','ReadWrite, Delete')
  try{
    $reader=[IO.StreamReader]::new($stream,[Text.Encoding]::UTF8)
    $latest=''
    $pendingFail=''
    while($null -ne ($line=$reader.ReadLine())){
      $prevFail=$pendingFail
      $pendingFail=''
      if($line -notmatch '^\[(\d\d:\d\d:\d\d\.\d{3})\] \[([^\]]+)\] \[[A-Z]+\]: (.*)$'){continue}
      $time=$Matches[1]; $src=$Matches[2]; $msg=$Matches[3]
      if($time -gt $latest){$latest=$time}
      if($src -like 'runtime_launcher.py *' -and $msg -match 'OneDragon 集成启动器'){$kind='restart'}
      elseif($msg -match '开始加载实例配置\s+(\d+)'){$kind='id'+$Matches[1]}
      elseif($msg -match '^指令\[ 一条龙 \] 节点 检测游戏窗口 返回状态'){$kind='start'}
      elseif($msg -match '^指令\[ 执行应用组 one_dragon \] 节点 .* -> 执行应用 .*返回状态 下一个$'){
        if($prevFail){[void]$events.Add("$time appfail:$prevFail")}
        $kind='app'
      }
      elseif($msg -match '^指令\[ 执行应用组 .* \] 节点 .*-> 执行应用 '){$kind='app'}
      elseif($msg -match '^指令\[ 一条龙 \] 执行成功'){$kind='success'}
      elseif($msg -match '^指令\[ 一条龙 \] 执行失败'){$kind='fail'}
      elseif($msg -match '^指令\[ (.+?) \] 执行失败'){$pendingFail=$Matches[1]; continue}
      else{continue}
      [void]$events.Add("$time $kind")
    }
    if($latest){[void]$events.Add("$latest check")}
  }finally{$stream.Dispose()}
  $after=Get-Item $file.FullName
  if($after.Length -ne $file.Length -or $after.LastWriteTimeUtc -ne $file.LastWriteTimeUtc){throw '日志正在变化'}
  Save-Text $cache (ConvertTo-Json -InputObject @{key=$key;events=$events.ToArray()} -Compress)
  return $events.ToArray()
}
function Get-LogFiles {
  $map=@{}
  foreach($f in Get-ChildItem $LogDir -File -Filter 'log.txt*'){
    if($f.Name -match '^log\.txt\.(\d{4}-\d\d-\d\d)$'){$map[$Matches[1]]=$f}
    elseif($f.Name -eq 'log.txt'){
      $day=$f.LastWriteTime.ToString('yyyy-MM-dd')
      if(!$map.ContainsKey($day)){$map[$day]=$f}
    }
  }
  return $map
}
$files=Get-LogFiles
if(!$files.Count){throw '未找到日志'}
$now=Get-Date
$rows=@{}
function Add-Run([string]$day,[string]$name,$start,[string]$status,$duration,[bool]$apps=$true,$failedApps=@()){
  if($exclude -contains $day){return}
  if($day -notmatch '^\d{4}-\d\d-\d\d$' -or $name -notmatch '^实例 \d+$' -or $status -cnotin 'success','fail','running','interrupted','unknown'){throw '历史记录无效'}
  $failedApps=@($failedApps|Where-Object {$_})
  if($status -eq 'success' -and $failedApps.Count){$status='fail'}
  $stamp=([datetime]$start).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.000Z')
  if(!$rows.ContainsKey($day)){$rows[$day]=@{}}
  $run=[ordered]@{name=$name;start=$stamp;status=$status;durSec=$null}
  if($null -ne $duration){$run.durSec=[int]$duration}
  if(!$apps){$run["noApps"]=$true}
  if($failedApps.Count){$run["failedApps"]=$failedApps}
  $rows[$day]["$name $stamp"]=$run
}
$json=Join-Path $RepoRoot 'daily-log.json'
if(Test-Path $json){
  $old=Get-Content $json -Raw -Encoding UTF8 | ConvertFrom-Json
  if($old.logs -isnot [array]){throw '历史摘要无效'}
  foreach($d in $old.logs){
    if($d.runs){
      foreach($r in $d.runs){
        $st=$r.status
        if($st -eq 'running' -and (!$Date -or $Date -eq $d.date)){$st='unknown'}
        Add-Run $d.date $r.name $r.start $st $r.durSec (!$r.noApps) $r.failedApps
      }
    }else{
      foreach($a in $d.accounts){Add-Run $d.date $a.name $a.start $(if($a.ok){'success'}else{'fail'}) $a.durSec $true $a.failedApps}
    }
  }
}
# 同一轮跨文件时保留实例与开始日期，切换后没执行应用的收尾片段不重复计数。
$segments=New-Object Collections.ArrayList
function Finish-Round([string]$status,[datetime]$end){
  if(!$segments.Count){return}
  if(!$Date -or $Date -eq $origin){
    foreach($part in $segments){
      if(!$part.apps -and $segments.Count -gt 1 -and @($segments|Where-Object {$_.id -eq $part.id -and $_.apps}).Count){continue}
      $dur=$null
      if($status -in 'success','fail'){
        $stop=if($part.stop){$part.stop}else{$end}
        if($stop -lt $part.start){throw '时间顺序异常'}
        $dur=[int][math]::Round(($stop-$part.start).TotalSeconds)
      }
      Add-Run $origin ('实例 '+$part.id.ToString('00')) (Format-Utc $part.start) $status $dur $part.apps $part.failed
    }
  }
  $segments.Clear()
}
$id=1
$previous=$null
foreach($day in ($files.Keys|Sort-Object)){
  $base=[datetime]::ParseExact($day,'yyyy-MM-dd',$null)
  if($previous -and $base -ne $previous.AddDays(1)){Finish-Round unknown $now; $id=1}
  $previous=$base
  foreach($event in (Read-Events $files[$day] $day)){
    $clock,$kind=$event.Split(' ',2)
    $ts=$base.Add([timespan]::Parse($clock))
    if($ts -gt $now){throw '日志包含未来时间'}
    if($kind -eq 'restart'){Finish-Round interrupted $ts; $id=1}
    elseif($kind -eq 'start'){
      Finish-Round interrupted $ts
      $origin=$day
      [void]$segments.Add(@{id=$id;start=$ts;apps=$false;failed=@()})
    }elseif($kind -match '^id(\d+)$'){
      $id=[int]$Matches[1]
      if($segments.Count){
        if($segments[-1].apps){
          $segments[-1].stop=$ts
          [void]$segments.Add(@{id=$id;start=$ts;apps=$false;failed=@()})
        }else{$segments[-1].id=$id}
      }
    }elseif($kind -eq 'app' -and $segments.Count){$segments[-1].apps=$true}
    elseif($kind -match '^appfail:(.+)$' -and $segments.Count){$segments[-1].failed=@($segments[-1].failed)+$Matches[1]}
    elseif($kind -in 'success','fail'){Finish-Round $kind $ts}
  }
}
if($segments.Count){
  $state='unknown'
  $recent=($now-$files[$day].LastWriteTime).TotalMinutes -lt 30
  try{
    $active=Get-CimInstance Win32_Process -Filter "Name LIKE 'OneDragon%' OR Name LIKE 'python%'" |
      Where-Object {$_.ExecutablePath -like 'D:\zenlesszonezero\*' -or $_.CommandLine -match 'zzz_od[\\/]|D:\\zenlesszonezero\\'}
    if($active -and $recent){$state='running'}
    elseif(!$active -and !$recent){$state='interrupted'}
  }catch{}
  Finish-Round $state $now
}
$after=Get-LogFiles
if($files.Count -ne $after.Count){throw '日志发生轮转'}
foreach($day in $files.Keys){
  foreach($prop in 'FullName','LastWriteTimeUtc','Length'){
    if($after[$day].$prop -ne $files[$day].$prop){throw '日志发生变化'}
  }
}
$logs=@(foreach($day in ($rows.Keys|Sort-Object -Descending|Select-Object -First $KeepDays)){
  $runs=@($rows[$day].Values|Sort-Object {$_.start},{$_.name})
  $final=@{}
  $preferred=@($runs|Where-Object {!$_.noApps -and $_.status -in "success","fail"}|ForEach-Object {$_.name})
  foreach($r in $runs){
    if($r.status -in 'success','fail' -and (!$r.noApps -or $preferred -notcontains $r.name)){
      $acct=[ordered]@{name=$r.name;ok=($r.status -eq 'success');start=$r.start;durSec=$r.durSec}
      if($r.failedApps){$acct['failedApps']=@($r.failedApps)}
      $final[$r.name]=$acct
    }
  }
  $accounts=@(foreach($name in ($final.Keys|Sort-Object)){$final[$name]})
  $ok=@($accounts|Where-Object {$_.ok}).Count
  [ordered]@{date=$day;success=$ok;fail=($accounts.Count-$ok);accounts=$accounts;runs=$runs}
})
$data=[ordered]@{updatedAt=(Format-Utc $now);keepDays=$KeepDays;source='zenless-zone-zero-onedragon';logs=$logs}
if($old -and $old.keepDays -eq $KeepDays -and (ConvertTo-Json -InputObject $old.logs -Depth 9 -Compress) -ceq (ConvertTo-Json -InputObject $logs -Depth 9 -Compress)){
  $data.updatedAt=Format-Utc ([datetime]$old.updatedAt)
}
$body=ConvertTo-Json -InputObject $data -Depth 9 -Compress
Save-Text $json $body
Save-Text (Join-Path $RepoRoot 'daily-log.js') ('window.__DAILY_LOG__ = '+$body+';')


