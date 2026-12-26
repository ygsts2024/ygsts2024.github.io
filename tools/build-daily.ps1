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
function Clean-Reason([string]$value){
  if(!$value){return ''}
  $value=($value -replace '\|','/').Trim()
  if($value.Length -gt 120){$value=$value.Substring(0,120)}
  return $value
}
# 失败分类只保留公开可用的粗分类，不写入原始错误堆栈或本机路径。
function Get-FailureTypes([string]$status,[string[]]$failed,[string[]]$reasons,[string]$topReason,[bool]$apps){
  $types=New-Object Collections.ArrayList
  if($status -eq 'success'){
    if($failed.Count -eq 0){return @()}
    $status='fail'
  }
  if($status -eq 'interrupted'){[void]$types.Add('interrupted')}
  elseif($status -eq 'running'){[void]$types.Add('running')}
  elseif($status -eq 'unknown'){[void]$types.Add('incomplete')}
  if($status -eq 'fail'){
    $text=(($reasons+@($topReason)) -join ' ')
    if($text -match '协议|登录|切换账号|进入游戏|找不到 更多|找不到 登出|账号'){[void]$types.Add('login')}
    if($text -match '未识别|未知画面|未能识别|未到达大世界|识别.*画面'){[void]$types.Add('unknown_screen')}
    if($failed.Count -gt 0){[void]$types.Add('app')}
    if($types.Count -eq 0){
      if(!$apps){[void]$types.Add('incomplete')}else{[void]$types.Add('other')}
    }
  }elseif($failed.Count -gt 0){
    [void]$types.Add('app')
  }
  return @($types|Select-Object -Unique)
}
# 缓存时间、事件类型、实例编号和失败状态，不保存原始日志正文。每天首次检查重新扫描全部文件。
function Read-Events([IO.FileInfo]$file,[string]$day){
  $cache=Join-Path $localDir ($file.Name+'.events.json')
  $key="v5|$($file.FullName)|$day|$($file.Length)|$($file.LastWriteTimeUtc.Ticks)|$(Get-Date -Format yyyyMMdd)"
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
    $pendingFailReason=''
    while($null -ne ($line=$reader.ReadLine())){
      $prevFail=$pendingFail
      $prevReason=$pendingFailReason
      $pendingFail=''
      $pendingFailReason=''
      if($line -notmatch '^\[(\d\d:\d\d:\d\d\.\d{3})\] \[([^\]]+)\] \[[A-Z]+\]: (.*)$'){continue}
      $time=$Matches[1]; $src=$Matches[2]; $msg=$Matches[3]
      if($time -gt $latest){$latest=$time}
      if($src -like 'runtime_launcher.py *' -and $msg -match 'OneDragon 集成启动器'){$kind='restart'}
      elseif($msg -match '开始加载实例配置\s+(\d+)'){$kind='id'+$Matches[1]}
      elseif($msg -match '^指令\[ 一条龙 \] 节点 检测游戏窗口 返回状态'){$kind='start'}
      elseif($msg -match '^指令\[ 执行应用组 one_dragon \] 节点 .* -> 执行应用 .*返回状态 下一个$'){
        if($prevFail){[void]$events.Add("$time appfail:$prevFail|"+(Clean-Reason $prevReason))}
        $kind='app'
      }
      elseif($msg -match '^指令\[ 执行应用组 .* \] 节点 .*-> 执行应用 '){$kind='app'}
      elseif($msg -match '^指令\[ 一条龙 \] 执行成功'){$kind='success'}
      elseif($msg -match '^指令\[ 一条龙 \] 执行失败(?: 返回状态 (.*))?$'){
        if($Matches[1]){$kind='fail|'+(Clean-Reason $Matches[1])}else{$kind='fail'}
      }
      elseif($msg -match '^指令\[ (.+?) \] 执行失败 返回状态 (.*)$'){$pendingFail=$Matches[1]; $pendingFailReason=$Matches[2]; continue}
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
function Add-Run([string]$day,[string]$name,$start,[string]$status,$duration,[bool]$apps=$true,$failedApps=@(),[string[]]$failureTypes=@(),[string]$end=''){
  if($exclude -contains $day){return}
  if($day -notmatch '^\d{4}-\d\d-\d\d$' -or $name -notmatch '^实例 \d+$' -or $status -cnotin 'success','fail','running','interrupted','unknown'){throw '历史记录无效'}
  $failedApps=@($failedApps|Where-Object {$_})
  if($status -eq 'success' -and $failedApps.Count){$status='fail'}
  $stamp=([datetime]$start).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.000Z')
  if(!$rows.ContainsKey($day)){$rows[$day]=@{}}
  $run=[ordered]@{name=$name;start=$stamp;status=$status;durSec=$null}
  if($null -ne $duration){$run.durSec=[int]$duration}
  if($end){$run.end=$end}
  if(!$apps){$run["noApps"]=$true}
  if($failedApps.Count){$run["failedApps"]=$failedApps}
  if($failureTypes.Count){$run["failureTypes"]=$failureTypes}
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
        $ft=@()
        if($r.PSObject.Properties.Name -contains 'failureTypes'){$ft=@($r.failureTypes)}
        elseif($r.PSObject.Properties.Name -contains 'failureType' -and $r.failureType){$ft=@([string]$r.failureType)}
        if($st -eq 'unknown'){
          $ft=@($ft|Where-Object {$_ -ne 'running'})
          if($ft -notcontains 'incomplete'){$ft=@($ft)+'incomplete'}
        }
        $ed=''
        if($r.PSObject.Properties.Name -contains 'end'){$ed=[string]$r.end}
        Add-Run $d.date $r.name $r.start $st $r.durSec (!$r.noApps) $r.failedApps $ft $ed
      }
    }else{
      foreach($a in $d.accounts){Add-Run $d.date $a.name $a.start $(if($a.ok){'success'}else{'fail'}) $a.durSec $true $a.failedApps}
    }
  }
}
# 同一轮跨文件时保留实例与开始日期，切换后没执行应用的收尾片段不重复计数。
$segments=New-Object Collections.ArrayList
function Finish-Round([string]$status,[datetime]$end,[string]$topReason=''){
  if(!$segments.Count){return}
  if(!$Date -or $Date -eq $origin){
    for($partIndex=0;$partIndex -lt $segments.Count;$partIndex++){
      $part=$segments[$partIndex]
      if(!$part.apps -and $segments.Count -gt 1 -and @($segments|Where-Object {$_.id -eq $part.id -and $_.apps}).Count){continue}
      # 顶层失败只发生在最后一个实例；此前已跑完并切换走的实例仍是成功。
      $partStatus=if($partIndex -lt $segments.Count-1 -and $status -ne 'success'){'success'}else{$status}
      $dur=$null
      $runEnd=''
      if($partStatus -in 'success','fail'){
        $stop=if($part.stop){$part.stop}else{$end}
        if($stop -lt $part.start){throw '时间顺序异常'}
        $dur=[int][math]::Round(($stop-$part.start).TotalSeconds)
        $runEnd=Format-Utc $stop
      }elseif($partStatus -eq 'interrupted'){
        $runEnd=Format-Utc $end
      }
      $ft=Get-FailureTypes $partStatus @($part.failed) @($part.reasons) $topReason $part.apps
      Add-Run $origin ('实例 '+$part.id.ToString('00')) (Format-Utc $part.start) $partStatus $dur $part.apps $part.failed $ft $runEnd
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
      [void]$segments.Add(@{id=$id;start=$ts;apps=$false;failed=@();reasons=@()})
    }elseif($kind -match '^id(\d+)$'){
      $id=[int]$Matches[1]
      if($segments.Count){
        if($segments[-1].apps){
          $segments[-1].stop=$ts
          [void]$segments.Add(@{id=$id;start=$ts;apps=$false;failed=@();reasons=@()})
        }else{$segments[-1].id=$id}
      }
    }elseif($kind -eq 'app' -and $segments.Count){$segments[-1].apps=$true}
    elseif($kind -match '^appfail:(.+)$' -and $segments.Count){
      $pair=$Matches[1].Split([char[]]@('|'),2)
      $segments[-1].failed=@($segments[-1].failed)+$pair[0]
      if($pair.Count -gt 1 -and $pair[1]){$segments[-1].reasons=@($segments[-1].reasons)+$pair[1]}
    }
    elseif($kind -eq 'success'){Finish-Round success $ts}
    elseif($kind -match '^fail(?:\|(.*))?$'){
      $reason=''
      if($Matches.Count -gt 1){$reason=$Matches[1]}
      Finish-Round fail $ts $reason
    }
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
  $byName=@{}
  foreach($r in $runs){
    if($r.status -notin 'success','fail'){continue}
    if(!$byName.ContainsKey($r.name)){$byName[$r.name]=New-Object Collections.ArrayList}
    [void]$byName[$r.name].Add($r)
  }
  foreach($name in $byName.Keys){
    $nameRuns=@($byName[$name])
    $complete=@($nameRuns|Where-Object {!$_.noApps})
    $successRuns=@($complete|Where-Object {$_.status -eq 'success'})
    $chosen=$null
    if($successRuns.Count -gt 0){
      # 同一实例当天只要有一次完整流程成功，汇总就显示成功；保留最近一次成功记录。
      $chosen=$successRuns|Sort-Object {$_.start}|Select-Object -Last 1
    }elseif($complete.Count -gt 0){
      $chosen=$complete|Sort-Object {$_.start}|Select-Object -Last 1
    }else{
      $chosen=$nameRuns|Sort-Object {$_.start}|Select-Object -Last 1
    }
    if($chosen){
      $acct=[ordered]@{name=$chosen.name;ok=($chosen.status -eq 'success');start=$chosen.start;durSec=$chosen.durSec}
      if($chosen.noApps){$acct['noApps']=$true}
      if($chosen.failedApps -and $chosen.status -ne 'success'){$acct['failedApps']=@($chosen.failedApps)}
      if($chosen.failureTypes -and $chosen.status -ne 'success'){$acct['failureTypes']=@($chosen.failureTypes)}
      if($chosen.end){$acct['end']=$chosen.end}
      $final[$name]=$acct
    }
  }
  $accounts=@(foreach($name in ($final.Keys|Sort-Object)){$final[$name]})
  $ok=@($accounts|Where-Object {$_.ok}).Count
  [ordered]@{date=$day;success=$ok;fail=($accounts.Count-$ok);accounts=$accounts;runs=$runs}
})
$lastError=$null
$resultPath=Join-Path $localDir 'last-publish-result.json'
if(Test-Path $resultPath){
  try{
    $lr=Get-Content $resultPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $lastError=$lr.error
  }catch{}
}
# 页面只会看到成功推送后的数据；发布状态按本次即将发布成功来记录，最近失败原因取上一次发布结果。
$health=[ordered]@{
  checkedAt=(Format-Utc $now)
  lastSuccessAt=$null
  lastError=$lastError
  failures=0
  pending=$false
  stage='synced'
  exitCode=0
}
$data=[ordered]@{schemaVersion=2;updatedAt=(Format-Utc $now);keepDays=$KeepDays;source='zenless-zone-zero-onedragon';health=$health;logs=$logs}
$sameLogs=$old -and $old.keepDays -eq $KeepDays -and (ConvertTo-Json -InputObject $old.logs -Depth 9 -Compress) -ceq (ConvertTo-Json -InputObject $logs -Depth 9 -Compress)
$sameSchema=$old -and ($old.PSObject.Properties.Name -contains 'schemaVersion') -and ([int]$old.schemaVersion -eq 2)
if($sameLogs -and $sameSchema){
  $data.updatedAt=Format-Utc ([datetime]$old.updatedAt)
  if($old.PSObject.Properties.Name -contains 'health'){$data.health=$old.health}
}else{
  # 页面只展示成功推送的数据；数据变化时把本次推送时间近似记为数据生成时间。
  $health.lastSuccessAt=Format-Utc $now
}
$body=ConvertTo-Json -InputObject $data -Depth 9 -Compress
Save-Text $json $body
Save-Text (Join-Path $RepoRoot 'daily-log.js') ('window.__DAILY_LOG__ = '+$body+';')
