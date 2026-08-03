<#
  Claude Code 多账户一键切换 —— 核心脚本 (由同目录的 bat 调用, 一般不必直接跑)

  原理: 登录身份的唯一载体 = %USERPROFILE%\.claude\.credentials.json 这一个文件。
        换掉它就是换账户; 配置目录不变 => memory / 会话历史 / skills / settings 全部照旧共享,
        跟手动 /login 的共享面完全一致。

  实测补充: 只换凭据时配额确实立刻走新账户, 但 .claude.json 里的 oauthAccount 不会自己纠正,
            界面会一直显示切换前那个账户名 => 本脚本会顺带清掉它(带备份), 让 claude 重新拉取。

  凭据存档目录 = %USERPROFILE%\.claude\accounts  (故意放在本仓库外, 绝不进版本库)
#>
[CmdletBinding()]
param(
  [Parameter(Position=0)][ValidateSet('register','use','list')][string]$Action = 'list',
  [string]$Name,
  [switch]$Force,
  [switch]$NoPrompt
)

$ErrorActionPreference = 'Stop'
$Root   = Join-Path $env:USERPROFILE '.claude'
$Creds  = Join-Path $Root '.credentials.json'
$AppCfg = Join-Path $env:USERPROFILE '.claude.json'
$Store  = Join-Path $Root 'accounts'
$Here   = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not (Test-Path $Store)) { New-Item -ItemType Directory -Force -Path $Store | Out-Null }

# 文件名就是使用说明: 光看名字要能知道什么时候点哪个。改名只改这三行
$RegisterBat  = '1、新账号登录后-点我保存.bat'
$SwitchPrefix = '2、点我切换到-'
$ListBat      = '3、查看已保存的账号.bat'

function Read-Json($path) {
  if (-not (Test-Path $path)) { return $null }
  return [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
}

function Get-CurrentEmail {
  $o = Read-Json $AppCfg
  if ($null -eq $o -or $null -eq $o.oauthAccount) { return '' }
  return [string]$o.oauthAccount.emailAddress
}

function Get-CredInfo($path) {
  $o = Read-Json $path
  if ($null -eq $o -or $null -eq $o.claudeAiOauth) { return $null }
  $c  = $o.claudeAiOauth
  $rt = [string]$c.refreshToken
  if ([string]::IsNullOrWhiteSpace($rt)) { return $null }
  return [pscustomobject]@{
    Sub         = [string]$c.subscriptionType
    Tier        = [string]$c.rateLimitTier
    RefreshExp  = [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$c.refreshTokenExpiresAt).LocalDateTime
    Fingerprint = $rt.Substring($rt.Length - 8)   # 只用尾段做身份比对, 从不打印完整 token
  }
}

function To-SafeName($s) {
  # 只留字母数字与 - _ : 名字要进 bat 文件名和命令行参数, 中文在 cmd 的 GBK 管道里会坏
  if ([string]::IsNullOrWhiteSpace($s)) { return 'account' }
  $t = ($s -replace '[^A-Za-z0-9_\-]', '')
  if ($t.Length -gt 20) { $t = $t.Substring(0, 20) }
  if ([string]::IsNullOrWhiteSpace($t)) { $t = 'account' }
  return $t
}

function Save-Creds($name) {
  Copy-Item $Creds (Join-Path $Store ($name + '.json')) -Force
  # 刚切换过时 oauthAccount 已被清空, 此时别把 email 写成空 —— 沿用上次存的
  $mail = Get-CurrentEmail
  $metaPath = Join-Path $Store ($name + '.meta.json')
  if ([string]::IsNullOrWhiteSpace($mail)) {
    $old = Read-Json $metaPath
    if ($null -ne $old) { $mail = [string]$old.email }
  }
  $meta = @{ name = $name; email = $mail; savedAt = (Get-Date).ToString('s') } | ConvertTo-Json
  [System.IO.File]::WriteAllText($metaPath, $meta, (New-Object System.Text.UTF8Encoding($false)))
}

function Write-SwitchBat($name) {
  $bat = Join-Path $Here ($SwitchPrefix + $name + ".bat")
  # 每个元素都必须整体加括号: 数组里逗号优先级高于 +, 不加括号会把一行拆成多行
  $lines = @(
    '@echo off',
    ('title 切换 Claude Code 账户 - ' + $name),   # 标题禁用 > 箭头: cmd 当成输出重定向, 会在目录里拉垃圾文件
    ('powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0_cc_account.ps1" -Action use -Name "' + $name + '"'),
    'echo.',
    'pause'
  )
  # cmd 默认代码页 936, bat 必须按 GBK 写, 否则中文提示乱码
  [System.IO.File]::WriteAllLines($bat, $lines, [System.Text.Encoding]::GetEncoding(936))
  return $bat
}

function Show-RunningNote {
  $procs = @(Get-Process -Name claude -ErrorAction SilentlyContinue)
  if ($procs.Count -eq 0) { return }
  Write-Host ""
  Write-Host "正在运行的 $($procs.Count) 个 claude 会话不会被打断, 继续用它们原来的账户干活。" -ForegroundColor DarkGray
  Write-Host "留意: 旧会话在自己刷新 token 时会把凭据文件写回它那个账户, 把这次切换顶掉。" -ForegroundColor Yellow
  Write-Host "      发现又变回去了就再双击一次; 想彻底稳定就先关掉旧账户的会话。" -ForegroundColor Yellow
}

function Remove-JsonKey($text, $key) {
  # 文本层精确切除一个顶层键, 不做 JSON 往返
  # (PS 5.1 的 ConvertTo-Json 默认 Depth 2 且会改写数字与空对象, 拿它重写 .claude.json 会损坏配置)
  $m = [regex]::Match($text, '"' + [regex]::Escape($key) + '"\s*:')
  if (-not $m.Success) { return $text }
  $start = $m.Index
  $i = $m.Index + $m.Length
  while ($i -lt $text.Length -and [char]::IsWhiteSpace($text[$i])) { $i++ }
  $inStr = $false; $esc = $false
  if ($text[$i] -eq '{' -or $text[$i] -eq '[') {
    $open = $text[$i]
    $close = '}'; if ($open -eq '[') { $close = ']' }
    $depth = 0
    while ($i -lt $text.Length) {
      $c = $text[$i]
      if ($inStr) {
        if ($esc) { $esc = $false }
        elseif ($c -eq '\') { $esc = $true }
        elseif ($c -eq '"') { $inStr = $false }
      } else {
        if ($c -eq '"') { $inStr = $true }
        elseif ($c -eq $open) { $depth++ }
        elseif ($c -eq $close) { $depth--; if ($depth -eq 0) { $i++; break } }
      }
      $i++
    }
  } else {
    while ($i -lt $text.Length) {
      $c = $text[$i]
      if ($inStr) {
        if ($esc) { $esc = $false }
        elseif ($c -eq '\') { $esc = $true }
        elseif ($c -eq '"') { $inStr = $false }
      } else {
        if ($c -eq '"') { $inStr = $true }
        elseif ($c -eq ',' -or $c -eq '}') { break }
      }
      $i++
    }
  }
  $end = $i
  # 连带吃掉分隔逗号: 后面有就吃后面的, 否则吃前面的(说明它是最后一项)
  $j = $end
  while ($j -lt $text.Length -and [char]::IsWhiteSpace($text[$j])) { $j++ }
  if ($j -lt $text.Length -and $text[$j] -eq ',') { $end = $j + 1 }
  else {
    $k = $start - 1
    while ($k -ge 0 -and [char]::IsWhiteSpace($text[$k])) { $k-- }
    if ($k -ge 0 -and $text[$k] -eq ',') { $start = $k }
  }
  return $text.Substring(0, $start) + $text.Substring($end)
}

function Clear-CachedProfile {
  # 抹掉 .claude.json 里的旧账户名与 userID, 否则界面会一直显示切换前那个账户
  if (-not (Test-Path $AppCfg)) { return }
  try {
    $raw = [System.IO.File]::ReadAllText($AppCfg, [System.Text.Encoding]::UTF8)
    $new = Remove-JsonKey $raw 'oauthAccount'
    $new = Remove-JsonKey $new 'userID'
    if ($new -eq $raw) { return }
    # 安全网: 切完必须仍是合法 JSON 才写盘, 否则宁可不动
    $null = $new | ConvertFrom-Json
    Copy-Item $AppCfg ($AppCfg + '.bak') -Force
    [System.IO.File]::WriteAllText($AppCfg, $new, (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "已清掉界面上缓存的旧账户名 (备份: .claude.json.bak)" -ForegroundColor DarkGray
  } catch {
    Write-Host "旧账户名没清掉, 不影响切换 (界面可能仍显示上一个账户)" -ForegroundColor DarkGray
  }
}

function Show-List {
  $cur = Get-CredInfo $Creds
  Write-Host ""
  Write-Host "当前登录: " -NoNewline
  if ($null -eq $cur) { Write-Host "(未登录)" -ForegroundColor Red }
  else {
    $mail = Get-CurrentEmail
    if ([string]::IsNullOrWhiteSpace($mail)) { $mail = '(账户名待 claude 下次启动时重新拉取)' }
    Write-Host ("{0}   {1} / {2}" -f $mail, $cur.Sub, $cur.Tier) -ForegroundColor White
  }

  $files = @(Get-ChildItem $Store -Filter '*.json' -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike '*.meta.json' })
  Write-Host ""
  if ($files.Count -eq 0) {
    Write-Host "还没保存过任何账号 —— 先双击「$RegisterBat」。" -ForegroundColor Yellow
    return
  }
  Write-Host "已保存的账号 (双击对应的 bat 就切过去):"
  foreach ($f in $files) {
    $i = Get-CredInfo $f.FullName
    if ($null -eq $i) { continue }
    # bat 被误删过就顺手补回来, 避免存档还在却没法双击切换
    $batName = $SwitchPrefix + $f.BaseName + '.bat'
    if (-not (Test-Path (Join-Path $Here $batName))) { Write-SwitchBat $f.BaseName | Out-Null }
    $m = Read-Json (Join-Path $Store ($f.BaseName + '.meta.json'))
    $mail = ''; if ($null -ne $m) { $mail = [string]$m.email }
    $mark = '  '; if ($null -ne $cur -and $i.Fingerprint -eq $cur.Fingerprint) { $mark = '* ' }
    $flag = ''; if ($i.RefreshExp -lt (Get-Date)) { $flag = '   [已过期, 需重新 login]' }
    Write-Host ("{0}{1,-34} {2,-32} {3,-6} 有效至 {4:yyyy-MM-dd}{5}" -f $mark, $batName, $mail, $i.Sub, $i.RefreshExp, $flag)
  }
  Write-Host ""
  Write-Host "*  = 当前正在用的账户" -ForegroundColor DarkGray
}

function Do-Register {
  if (-not (Test-Path $Creds)) {
    Write-Host "当前没有登录凭据 —— 先在 Claude Code 里 /login, 再运行本工具。" -ForegroundColor Red
    exit 1
  }
  $mail = Get-CurrentEmail
  $cur  = Get-CredInfo $Creds
  Write-Host ""
  if ([string]::IsNullOrWhiteSpace($mail)) {
    Write-Host "当前登录: (账户名暂不可读, 不影响注册)   $($cur.Sub) / $($cur.Tier)" -ForegroundColor White
  } else {
    Write-Host "当前登录: $mail   ($($cur.Sub) / $($cur.Tier))" -ForegroundColor White
  }
  Write-Host "凭据有效至 $($cur.RefreshExp)" -ForegroundColor DarkGray
  Write-Host ""

  $default = 'account'
  if ($mail -match '^([^@]+)@') { $default = To-SafeName $Matches[1] }
  $n = $Name
  if ([string]::IsNullOrWhiteSpace($n) -and -not $NoPrompt) {
    Write-Host "起个短名字, 只用字母数字 (它会成为文件名 ${SwitchPrefix}XXX.bat)" -ForegroundColor DarkGray
    $n = Read-Host "名字 (直接回车用 '$default')"
  }
  if ([string]::IsNullOrWhiteSpace($n)) { $n = $default }
  $n = To-SafeName $n

  # 同名但不同账户时问一句, 免得悄悄覆盖掉另一个号的凭据
  $existing = Join-Path $Store ($n + '.json')
  if ((Test-Path $existing) -and -not $Force -and -not $NoPrompt) {
    $old = Get-CredInfo $existing
    if ($null -ne $old -and $null -ne $cur -and $old.Fingerprint -ne $cur.Fingerprint) {
      $om = Read-Json (Join-Path $Store ($n + '.meta.json'))
      $oldMail = '(未知)'; if ($null -ne $om -and -not [string]::IsNullOrWhiteSpace($om.email)) { $oldMail = [string]$om.email }
      Write-Host ""
      Write-Host "名字 '$n' 已经被另一个账户 $oldMail 占用。" -ForegroundColor Yellow
      $ans = Read-Host "覆盖它? [y/N]"
      if ($ans -notmatch '^[Yy]') { Write-Host "已取消。" -ForegroundColor Red; exit 1 }
    }
  }

  Save-Creds $n
  $bat = Write-SwitchBat $n
  Write-Host ""
  Write-Host "注册成功: $n" -ForegroundColor Green
  Write-Host "已生成一键切换文件: $(Split-Path -Leaf $bat)" -ForegroundColor Green
  Write-Host "以后要切回这个账户, 双击它即可, 不需要 /login。" -ForegroundColor Green
  Show-List
}

function Do-Use {
  if ([string]::IsNullOrWhiteSpace($Name)) { Write-Host "缺少账户名。" -ForegroundColor Red; exit 1 }
  $n   = To-SafeName $Name
  $src = Join-Path $Store ($n + '.json')
  if (-not (Test-Path $src)) {
    Write-Host "找不到账户 '$n' 的凭据存档 —— 可能被删了, 或者还没注册过。" -ForegroundColor Red
    Write-Host "先 /login 到那个账号, 再双击「$RegisterBat」重新生成。" -ForegroundColor Yellow
    Show-List
    exit 1
  }

  $tgt = Get-CredInfo $src
  if ($null -eq $tgt) { Write-Host "'$n' 的存档内容不可用, 请重新注册。" -ForegroundColor Red; exit 1 }
  $cur  = Get-CredInfo $Creds
  $mail = Get-CurrentEmail

  if ($null -ne $cur -and $tgt.Fingerprint -eq $cur.Fingerprint) {
    Write-Host ""
    if ([string]::IsNullOrWhiteSpace($mail)) { Write-Host "已经在用 '$n' 了, 无需切换。" -ForegroundColor Green }
    else { Write-Host "已经在用 '$n' ($mail) 了, 无需切换。" -ForegroundColor Green }
    exit 0
  }

  if ($tgt.RefreshExp -lt (Get-Date)) {
    Write-Host ""
    Write-Host "'$n' 的凭据已于 $($tgt.RefreshExp) 过期, 切过去仍要重新 /login 一次。" -ForegroundColor Yellow
    if (-not $Force) {
      $ans = Read-Host "继续? [y/N]"
      if ($ans -notmatch '^[Yy]') { Write-Host "已取消。" -ForegroundColor Red; exit 1 }
    }
  }

  # 先把当前登录态存回去, 免得切过去就找不回来
  if ($null -ne $cur) {
    $curName = $null
    foreach ($f in @(Get-ChildItem $Store -Filter '*.json' | Where-Object { $_.Name -notlike '*.meta.json' })) {
      $i = Get-CredInfo $f.FullName
      # 已注册过同一个账户就沿用那个名字, 别按邮箱前缀再存一份重复的
      if ($null -ne $i -and $i.Fingerprint -eq $cur.Fingerprint) { $curName = $f.BaseName; break }
    }
    if ([string]::IsNullOrWhiteSpace($curName)) {
      $curName = 'previous'
      if ($mail -match '^([^@]+)@') { $curName = To-SafeName $Matches[1] }
      Write-Host "原账户尚未注册过, 已自动存档为 '$curName'" -ForegroundColor DarkGray
    }
    Save-Creds $curName
    Write-SwitchBat $curName | Out-Null
    Write-Host "原账户 '$curName' 已存好, 可随时双击切回。" -ForegroundColor DarkGray
  }

  Copy-Item $src $Creds -Force
  Clear-CachedProfile

  Write-Host ""
  Write-Host "==================================================" -ForegroundColor Green
  Write-Host " 已切换到: $n   ($($tgt.Sub) / $($tgt.Tier))" -ForegroundColor Green
  Write-Host " 直接打开新的 Claude Code 即可, 不需要 /login。" -ForegroundColor Green
  Write-Host " memory / 会话记录 / skills 与原来完全一致。" -ForegroundColor Green
  Write-Host "==================================================" -ForegroundColor Green
  Show-RunningNote
}

switch ($Action) {
  'register' { Do-Register }
  'use'      { Do-Use }
  'list'     { Show-List }
}
