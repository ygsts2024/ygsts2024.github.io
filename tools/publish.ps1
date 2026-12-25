#Requires -Version 5.1
param([string]$RepoRoot=(Split-Path $PSScriptRoot),[switch]$Quiet,[switch]$NoPush)
$ErrorActionPreference='Stop'
$RepoRoot=(Resolve-Path $RepoRoot).Path
$dir=Join-Path $RepoRoot '.local'
[void][IO.Directory]::CreateDirectory($dir)
$path=Join-Path $dir 'publish-status.json'
$files=@('daily-log.json','daily-log.js','daily-log-config.json')
function Write-Log([string]$message){
  $line="[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] $message"
  if(!$Quiet){Write-Host $line}
  Add-Content (Join-Path $dir 'publish.log') $line -Encoding UTF8
}
function Get-Stamp {[datetime]::UtcNow.ToString('o')}
function Save-Status {
  [IO.File]::WriteAllText("$path.tmp",($state|ConvertTo-Json))
  Move-Item "$path.tmp" $path -Force
}
function Invoke-Repo([string[]]$arguments){
  $ErrorActionPreference='Continue'
  $out=& $git @arguments 2>&1
  if($LASTEXITCODE -ne 0){
    if(($out -join ' ') -match 'Authentication failed|403 forbidden|error: 403|error: 401|could not read Username|Invalid username'){throw '认证失败'}
    throw 'Git 执行失败'
  }
  return $out|Where-Object {$_ -is [string]}
}
function Get-Pending {
  $count=Invoke-Repo @('rev-list','--count','origin/main..HEAD')
  return ([int]$count -gt 0)
}
try{$guard=[IO.File]::Open("$dir\publish.lock",'OpenOrCreate','ReadWrite','None')}
catch [IO.IOException]{Write-Log '[WARN] 发布锁占用'; exit 31}
$code=30
$old=$null
if(Test-Path $path){try{$old=Get-Content $path -Raw -Encoding UTF8|ConvertFrom-Json}catch{}}
$state=[ordered]@{
  checkedAt=Get-Stamp; parsedAt=$old.parsedAt; pushedAt=$old.pushedAt
  publishedCommit=$old.publishedCommit; pending=$old.pending
  failures=[int]$old.failures; error=$null; exitCode=$null; stage='checking'
}
Push-Location $RepoRoot
try{
  Save-Status
  $git=Join-Path $RepoRoot '.tools\mingit\cmd\git.exe'
  if(!(Test-Path $git)){$git=(Get-Command git.exe).Source}
  $env:GIT_TERMINAL_PROMPT='0'
  $env:GCM_INTERACTIVE='never'
  if((Invoke-Repo @('branch','--show-current')) -ne 'main'){throw '分支异常'}
  foreach($mark in 'rebase-merge','rebase-apply','MERGE_HEAD','CHERRY_PICK_HEAD'){
    if(Test-Path ".git\$mark"){throw '仓库正在合并'}
  }
  $state.pending=Get-Pending
  $code=10
  if(!(Test-Path daily-log-config.json)){throw '配置无效'}
  & "$PSScriptRoot\build-daily.ps1" -RepoRoot $RepoRoot -Quiet:$Quiet
  $state.parsedAt=Get-Stamp
  $code=20
  Invoke-Repo (@('add','--')+$files)|Out-Null
  if(Invoke-Repo (@('diff','--cached','--name-only','--')+$files)){
    Invoke-Repo (@('commit','--only','-m','chore(daily): 更新日常记录','--')+$files)|Out-Null
    Write-Log '[INFO] 已提交日常记录'
  }
  $state.pending=Get-Pending
  $state.stage='local'
  if($state.pending -and !$NoPush){
    $code=30
    $remote='^https://github\.com/ygsts2024/ygsts2024\.github\.io(?:\.git)?$'
    foreach($direction in @('fetch','push')){
      $opts=@('remote','get-url')
      if($direction -eq 'push'){$opts+='--push'}
      $urls=@(Invoke-Repo ($opts+@('--all','origin')))
      if($urls.Count -ne 1 -or $urls[0] -notmatch $remote){throw '远端异常'}
    }
    # 凭据交给 Windows 管理，限定到当前仓库，避免出现在命令行。
    $auth=@('-c','credential.helper=','-c','credential.helper=manager','-c','credential.useHttpPath=true','-c','credential.provider=generic')
    $state.stage='sync'
    Save-Status
    $code=21
    try{Invoke-Repo ($auth+@('fetch','origin','main'))|Out-Null}
    catch{
      if($_.Exception.Message -eq '认证失败'){throw}
      $auth+=@('-c','http.proxy=http://127.0.0.1:7897')
      Invoke-Repo ($auth+@('fetch','origin','main'))|Out-Null
    }
    # 仅允许明确批准的站点版本与常规数据补发。
    $approval=Join-Path $dir 'approved-release.txt'
    $approved=if(Test-Path $approval){(Get-Content $approval -Raw).Trim()}else{''}
    foreach($rev in (Invoke-Repo @('rev-list','origin/main..HEAD'))){
      if($rev -eq $approved){continue}
      $paths=Invoke-Repo @('diff-tree','--no-commit-id','--name-only','-r','-m',$rev)
      if(@($paths|Where-Object {$_ -and $_ -notin $files}).Count){throw '存在非数据提交'}
    }
    if(Invoke-Repo @('rev-list','--max-count=1','HEAD..origin/main')){
      if(Invoke-Repo @('status','--porcelain','--untracked-files=no')){throw '工作区有改动'}
      try{Invoke-Repo @('rebase','origin/main')|Out-Null}
      catch{
        if((Test-Path .git/rebase-merge) -or (Test-Path .git/rebase-apply)){Invoke-Repo @('rebase','--abort')|Out-Null}
        throw
      }
    }
    $state.pending=Get-Pending
    if($state.pending){
      $code=22
      Invoke-Repo ($auth+@('push','origin','main'))|Out-Null
      $state.pushedAt=Get-Stamp
      $state.pending=$false
      Write-Log '[INFO] push 成功'
    }
  }else{Write-Log '[INFO] 跳过推送'}
  if(!$state.pending){$state.publishedCommit=Invoke-Repo @('rev-parse','origin/main')}
  $state.stage=if($state.pending){'pending'}else{'synced'}
  $state.failures=0
  $code=0
}catch{
  if($_.Exception.Message -eq '日志包含未来时间'){$code=11}
  if($_.Exception.Message -in '认证失败','配置无效'){$code=30}
  $reasons=@{10='日志或历史摘要读取失败';11='日志时间超前';20='提交失败';21='拉取失败或有冲突';22='推送失败';30='配置、分支或认证异常'}
  $state.error=$reasons[$code]
  if($_.Exception.Message -in '存在非数据提交','工作区有改动','远端异常','日志正在变化','日志发生轮转','日志发生变化'){$state.error=$_.Exception.Message}
  $state.stage='failed'
  $state.failures++
  Write-Log "[ERROR] $code $($state.error)"
}finally{
  $state.exitCode=$code
  try{Save-Status}finally{$guard.Dispose(); Pop-Location}
  try{
    $result=[ordered]@{checkedAt=$state.checkedAt;pushedAt=$state.pushedAt;error=$state.error;exitCode=$state.exitCode;stage=$state.stage;failures=$state.failures}
    [IO.File]::WriteAllText((Join-Path $dir 'last-publish-result.json'),($result|ConvertTo-Json -Compress),(New-Object Text.UTF8Encoding($false)))
  }catch{}
}
exit $code
