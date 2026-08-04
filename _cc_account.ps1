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
  [Parameter(Position=0)][ValidateSet('register','use','list','remove')][string]$Action = 'list',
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

# 文件名就是使用说明: 光看名字要能知道什么时候点哪个。改名只改这四行
$RegisterBat  = '1、新账号登录后-点我保存.bat'
$SwitchPrefix = '2、点我切换到-'
$ListBat      = '3、查看已保存的账号.bat'
$RemoveBat    = '4、删除不要的账号.bat'

$script:WarnedPaths = @{}
function Warn-BadFile($path, $what) {
  # 同一个文件一次运行里只提醒一次: 存档要被遍历好几遍, 不去重会把提示刷成噪音
  $k = [string]$path
  if ($script:WarnedPaths.ContainsKey($k)) { return }
  $script:WarnedPaths[$k] = $true
  Write-Host "$what, 本次跳过: $(Split-Path -Leaf $path)" -ForegroundColor Yellow
  Write-Host "  修复办法: /login 到这个账号, 再双击「$RegisterBat」重新保存一次。" -ForegroundColor DarkGray
}

function Read-Json($path) {
  if (-not (Test-Path $path)) { return $null }
  $raw = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
  # 实测遇到过断电后文件长度不变、内容全成 \0 的存档: 先剪掉 NUL, 剪完为空就当读不到
  try {
    $raw = $raw.Trim([char]0)
    if ([string]::IsNullOrWhiteSpace(($raw -replace "`0", ''))) { throw '内容为空' }
    return $raw | ConvertFrom-Json
  } catch {
    # 一个坏存档不该崩掉整个工具: 当"读不到"处理, 只报是哪个文件要重存
    Warn-BadFile $path '存档已损坏'
    return $null
  }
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
  # 过期时间非数字 / token 不足 8 位也只当"读不到", 别让一个畸形存档崩掉整个遍历
  try {
    return [pscustomobject]@{
      Sub         = [string]$c.subscriptionType
      Tier        = [string]$c.rateLimitTier
      RefreshExp  = [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$c.refreshTokenExpiresAt).LocalDateTime
      Fingerprint = $rt.Substring([Math]::Max(0, $rt.Length - 8))   # 只用尾段做身份比对, 从不打印完整 token
    }
  } catch {
    Warn-BadFile $path '存档字段异常'
    return $null
  }
}

function Get-MetaEmail($archivePath) {
  # token 每次刷新尾 8 位就变, 邮箱不会: 指纹认不出时拿它兜底认领同一个账号
  $base = [System.IO.Path]::GetFileNameWithoutExtension($archivePath)
  $m = Read-Json (Join-Path $Store ($base + '.meta.json'))
  if ($null -eq $m) { return '' }
  return [string]$m.email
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
  $curMail = Get-CurrentEmail
  Write-Host ""
  Write-Host "当前登录: " -NoNewline
  if ($null -eq $cur) { Write-Host "(未登录)" -ForegroundColor Red }
  else {
    $mail = $curMail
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
  $anyLoose = $false
  foreach ($f in $files) {
    $i = Get-CredInfo $f.FullName
    if ($null -eq $i) {
      # 坏存档也要在列表里留一行: 否则这个账号凭空消失, 用户不知道它出了什么事
      Write-Host ("  {0,-34} [存档已损坏, /login 该账号后双击「{1}」重新保存即可修复]" -f ($SwitchPrefix + $f.BaseName + '.bat'), $RegisterBat) -ForegroundColor Yellow
      continue
    }
    # 删掉的 bat 绝不自动补回 (删 bat = 用户不想要它); 重新注册或切换存回时才会生成
    $batName = $SwitchPrefix + $f.BaseName + '.bat'
    $m = Read-Json (Join-Path $Store ($f.BaseName + '.meta.json'))
    $mail = ''; if ($null -ne $m) { $mail = [string]$m.email }
    # 指纹对上就是这一份; token 刷新后对不上, 退一步用邮箱认出"是同一个账号的存档"
    $mark = '  '
    if ($null -ne $cur) {
      if ($i.Fingerprint -eq $cur.Fingerprint) { $mark = '* ' }
      elseif (-not [string]::IsNullOrWhiteSpace($curMail) -and $mail -eq $curMail) { $mark = '~ '; $anyLoose = $true }
    }
    $flag = ''; if ($i.RefreshExp -lt (Get-Date)) { $flag = '   [已过期, 需重新 login]' }
    if (-not (Test-Path (Join-Path $Here $batName))) { $flag = '   [切换bat已删]' + $flag }
    Write-Host ("{0}{1,-34} {2,-32} {3,-6} 有效至 {4:yyyy-MM-dd}{5}" -f $mark, $batName, $mail, $i.Sub, $i.RefreshExp, $flag)
  }
  Write-Host ""
  Write-Host "*  = 当前正在用的账户" -ForegroundColor DarkGray
  if ($anyLoose) { Write-Host "~  = 同一个账号的存档 (token 已刷新, 认不出具体是哪一份)" -ForegroundColor DarkGray }
  Write-Host "要删除存档: 双击「$RemoveBat」" -ForegroundColor DarkGray
}

function Remove-AccountFiles($base) {
  # 存档 + meta + 对应切换 bat 一起删, 不留半截
  foreach ($p in @((Join-Path $Store ($base + '.json')), (Join-Path $Store ($base + '.meta.json')), (Join-Path $Here ($SwitchPrefix + $base + '.bat')))) {
    if (Test-Path $p) { Remove-Item $p -Force }
  }
}

function Do-Remove {
  $files = @(Get-ChildItem $Store -Filter '*.json' -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike '*.meta.json' })
  if ($files.Count -eq 0) {
    Write-Host "存档库是空的, 没有可删的账号。" -ForegroundColor Yellow
    return
  }
  $n = $Name
  if ([string]::IsNullOrWhiteSpace($n)) {
    if ($NoPrompt) { Write-Host "-NoPrompt 下必须用 -Name 指定要删哪个 (或 all)。" -ForegroundColor Red; exit 1 }
    Write-Host ""
    Write-Host "已保存的账号:"
    foreach ($f in $files) {
      Write-Host ("  {0,-20} {1}" -f $f.BaseName, (Get-MetaEmail $f.FullName))
    }
    Write-Host ""
    $n = Read-Host "要删哪个 (输名字; all = 全部删光; 直接回车 = 取消)"
    if ([string]::IsNullOrWhiteSpace($n)) { Write-Host "已取消。"; return }
  }
  if ($n -eq 'all') {
    if (-not $Force -and -not $NoPrompt) {
      $ans = Read-Host "确定删掉全部 $($files.Count) 个存档和它们的切换 bat? [y/N]"
      if ($ans -notmatch '^[Yy]') { Write-Host "已取消。" -ForegroundColor Red; return }
    }
    foreach ($f in $files) { Remove-AccountFiles $f.BaseName }
    Write-Host "已全部删除: $($files.Count) 个存档 + 对应切换 bat。" -ForegroundColor Green
    return
  }
  $n = To-SafeName $n
  if (-not (Test-Path (Join-Path $Store ($n + '.json')))) {
    Write-Host "没有名为 '$n' 的存档。" -ForegroundColor Red
    exit 1
  }
  Remove-AccountFiles $n
  Write-Host "已删除: $n (存档 + 切换 bat)" -ForegroundColor Green
}

function Do-Register {
  if (-not (Test-Path $Creds)) {
    Write-Host "当前没有登录凭据 —— 先在 Claude Code 里 /login, 再运行本工具。" -ForegroundColor Red
    exit 1
  }
  $mail = Get-CurrentEmail
  $cur  = Get-CredInfo $Creds
  # 凭据本体也可能被断电写成 NUL: 这时绝不能把坏文件当好存档拷进存档库还报"注册成功"
  if ($null -eq $cur) {
    Write-Host ""
    Write-Host "当前登录凭据读不出来 —— .credentials.json 已损坏或字段异常, 无法保存。" -ForegroundColor Red
    Write-Host "请在 Claude Code 里重新 /login, 再双击「$RegisterBat」。" -ForegroundColor Yellow
    exit 1
  }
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
    $archives = @(Get-ChildItem $Store -Filter '*.json' | Where-Object { $_.Name -notlike '*.meta.json' })
    $curName = $null
    foreach ($f in $archives) {
      $i = Get-CredInfo $f.FullName
      # 已注册过同一个账户就沿用那个名字, 别按邮箱前缀再存一份重复的
      if ($null -ne $i -and $i.Fingerprint -eq $cur.Fingerprint) { $curName = $f.BaseName; break }
    }
    if ([string]::IsNullOrWhiteSpace($curName) -and -not [string]::IsNullOrWhiteSpace($mail)) {
      # 指纹对不上时按邮箱认领同账号的旧存档, 但必须排除目标 $n —— 认领它就等于先把要读走的那份覆盖掉
      # 同邮箱多份时取谁都行: 都是同一账号的旧 token, 被当前活 token 覆盖的语义完全等价, 故不再按时间排序
      $same = @($archives | Where-Object { $_.BaseName -ne $n -and (Get-MetaEmail $_.FullName) -eq $mail })
      if ($same.Count -gt 0) { $curName = $same[0].BaseName }
    }
    # 双保险: 存回的名字绝不能等于目标, 否则 Save-Creds 先把 $n.json 写成当前凭据, 再拷回来就成了空转
    if ($curName -eq $n) { $curName = $null }
    $isNewName = $false
    if ([string]::IsNullOrWhiteSpace($curName)) {
      $curName = 'previous'
      if ($mail -match '^([^@]+)@') { $curName = To-SafeName $Matches[1] }
      # 邮箱前缀也可能正好等于目标名 (Arrems.aka -> Arremsaka), 撞上就退回 previous
      if ($curName -eq $n) { $curName = 'previous' }
      $isNewName = $true
    }
    if ($curName -eq $n) {
      # 名字仍与目标撞车(账号名恰好就叫 previous): 宁可不存回, 也绝不覆盖马上要读走的存档
      Write-Host "当前登录与 '$n' 同名同号, 已跳过存回以免覆盖目标存档。" -ForegroundColor DarkGray
    } else {
      Save-Creds $curName
      if ($isNewName) {
        # 只有全新存档才配生成切换 bat; 已有存档的 bat 是否存在 = 用户的删除意图, 绝不复活
        Write-Host "当前登录已自动存档为 '$curName' (切走前保存; 不想要就双击「$RemoveBat」删掉)" -ForegroundColor DarkGray
        Write-SwitchBat $curName | Out-Null
      } else {
        Write-Host "原账户已存回 '$curName'。" -ForegroundColor DarkGray
      }
    }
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
  'remove'   { Do-Remove }
}
