# 3.2 专用下载脚本：从 archive.org 社区存档 genshin-autopatch-3.2 拉取
# 口径：移动端（Android+iOS）仅中文语音 + 设计数据；目录原样保留，不改动任何已有数据
# 依赖同目录 dl.mjs（Node 18+）
param(
    [string]$OutRoot = "",
    [int]$Threads = 2,
    [switch]$Yes,
    [switch]$DryRun,
    [int]$LimitFiles = 0,
    [switch]$SetPath,
    [string]$Item = "genshin-autopatch-3.2"
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Net.Http

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$settingsFile = Join-Path $here "settings.json"
$defaultRoot = "E:\热更新"
function Normalize-Root([string]$rp) {
    if (-not $rp) { return "" }
    $rp = $rp.Trim().Trim([char]34)
    if ($rp.Length -eq 2 -and $rp[1] -eq [char]58) { $rp = $rp + "\热更新" }
    return $rp
}
function Save-Root([string]$sp) {
    $o = [ordered]@{ OutRoot = $sp }
    [System.IO.File]::WriteAllText($settingsFile, ($o | ConvertTo-Json), (New-Object System.Text.UTF8Encoding($false)))
}
$savedRoot = ""
if (Test-Path $settingsFile) { try { $savedRoot = [string](Get-Content $settingsFile -Raw -Encoding UTF8 | ConvertFrom-Json).OutRoot } catch {} }
if ($SetPath) {
    $shown = if ($savedRoot) { $savedRoot } else { $defaultRoot }
    $ans = Read-Host ("设置下载目录（回车 = " + $shown + "）")
    if (-not $ans -or -not $ans.Trim()) { $ans = $shown }
    Save-Root (Normalize-Root $ans)
    Write-Host ("已保存下载目录: " + (Normalize-Root $ans)) -ForegroundColor Green
    exit 0
}
if (-not $OutRoot) {
    if ($savedRoot) { $OutRoot = $savedRoot }
    else {
        $ans = Read-Host ("下载目录（回车 = " + $defaultRoot + "）")
        if (-not $ans -or -not $ans.Trim()) { $ans = $defaultRoot }
        $OutRoot = Normalize-Root $ans
        Save-Root $OutRoot
    }
} else {
    $OutRoot = Normalize-Root $OutRoot
    if (-not $DryRun) { Save-Root $OutRoot }
}

$dlJs = Join-Path $here "dl.mjs"
if (-not (Test-Path $dlJs)) { Write-Host "找不到 dl.mjs"; exit 1 }
$node = Get-Command node -ErrorAction SilentlyContinue
if (-not $node) { Write-Host "PATH 里找不到 node.exe"; exit 1 }

$Http = New-Object System.Net.Http.HttpClient
$Http.Timeout = [System.Threading.Timeout]::InfiniteTimeSpan
$Http.DefaultRequestHeaders.UserAgent.ParseAdd("gi32/1.0")

Write-Host ("3.2 专用下载 | 源: archive.org/" + $Item) -ForegroundColor Green
Write-Host ("输出: " + $OutRoot + "\3.2_live | 线程: " + $Threads + " | 只下移动端 + 中文语音") 

Write-Host "① 读取 archive.org 文件清单..." -ForegroundColor Cyan
$metaUrl = "https://archive.org/metadata/" + $Item
$metaTxt = $null
for ($i = 1; $i -le 3; $i++) {
    try { $metaTxt = $Http.GetStringAsync($metaUrl).Result; break } catch { if ($i -lt 3) { Write-Host "  重试 $i ..." -ForegroundColor DarkGray; Start-Sleep -Seconds 3 } }
}
if (-not $metaTxt) { Write-Host "[失败] 取不到 archive.org 元数据（需要能访问 archive.org）" -ForegroundColor Red; exit 2 }
$meta = $metaTxt | ConvertFrom-Json
$allFiles = @($meta.files)
Write-Host ("  条目 " + $allFiles.Count + " 个")

$langDeny = @("Japanese", "English(US)", "Korean")
$items = New-Object System.Collections.ArrayList
$bytes = [long]0
foreach ($f in $allFiles) {
    $n = [string]$f.name
    if (-not ($n.StartsWith("client_game_res/") -or $n.StartsWith("client_design_data/"))) { continue }
    if ($n -match "AudioAssets/(Japanese|English\(US\)|Korean)/") { continue }
    $isDesign = $n.StartsWith("client_design_data/")
    if (-not $isDesign) {
        if ($n -notmatch "/client/(Android|iOS)/") { continue }
    }
    $o = [ordered]@{}
    $o["path"] = ($n -replace "/", "\\")
    $o["size"] = [long]$f.size
    $o["md5"] = [string]$f.md5
    $o["urls"] = @("https://archive.org/download/" + $Item + "/" + $n)
    [void]$items.Add($o)
    $bytes += [long]$f.size
}
if ($LimitFiles -gt 0 -and $items.Count -gt $LimitFiles) {
    $items = $items[0..($LimitFiles-1)]
    $bytes = 0L; foreach ($it in $items) { $bytes += [long]$it["size"] }
}
if ($items.Count -eq 0) { Write-Host "[失败] 过滤后没有文件" -ForegroundColor Red; exit 2 }

$freeGB = 0
try { $freeGB = (Get-PSDrive -Name $OutRoot.Substring(0,1)).Free / 1GB } catch {}
Write-Host ""
Write-Host ("计划: {0} 个文件 / {1:N2} GB | 目标盘剩余 {2:N1} GB" -f $items.Count, ($bytes/1GB), $freeGB) -ForegroundColor Cyan
Write-Host "  范围: client_game_res/3.2_live 的 Android+iOS（base 与各补丁 revision 原样保留） + client_design_data 全部"
if ($freeGB -gt 0 -and $freeGB -lt ($bytes/1GB)) { Write-Host "[!] 空间可能不足" -ForegroundColor Yellow }
if ($DryRun) { exit 0 }
if (-not $Yes) {
    $go = Read-Host ("即将下载 " + ("{0:N2}" -f ($bytes/1GB)) + " GB，回车开始 / n 取消")
    if ($go -and $go.Trim().ToLower() -eq "n") { Write-Host "已取消"; exit 0 }
}

$verRoot = Join-Path $OutRoot "3.2_live"
if (-not (Test-Path $verRoot)) { New-Item -ItemType Directory -Path $verRoot -Force | Out-Null }
$mf = Join-Path $verRoot "_manifest_3.2_archive.json"
$obj = [ordered]@{ root = $verRoot; items = $items }
[System.IO.File]::WriteAllText($mf, ($obj | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))
$statusFile = $mf + ".status.json"
if (Test-Path $statusFile) { Remove-Item $statusFile -Force -ErrorAction SilentlyContinue }

function Render([string]$text) {
    $w = 110
    try { $w = [Console]::WindowWidth - 2 } catch {}
    if ($w -lt 60) { $w = 60 }
    if ($text.Length -gt $w) { $text = $text.Substring(0, $w) } else { $text = $text.PadRight($w) }
    Write-Host ("`r" + $text) -NoNewline
}

$stdinFile = Join-Path $here "_stdin.empty"
if (-not (Test-Path $stdinFile)) { [System.IO.File]::WriteAllText($stdinFile, "") }
$log = Join-Path $verRoot "_dl_3.2.log"
$argLine = "`"$dlJs`" `"$mf`" $Threads 60000"
$proc = Start-Process -FilePath $node.Source -ArgumentList $argLine -WorkingDirectory $here -NoNewWindow -PassThru -RedirectStandardOutput $log -RedirectStandardInput $stdinFile
$t0 = Get-Date; $last = 0L; $lastTs = $t0; $sp = 0.0
while (-not $proc.HasExited) {
    Start-Sleep -Milliseconds 900
    $st = $null
    if (Test-Path $statusFile) { try { $st = Get-Content $statusFile -Raw | ConvertFrom-Json } catch {} }
    if (-not $st) { continue }
    $done = [long]$st.doneBytes
    if ($done -gt $bytes) { $done = $bytes }
    $pct = [int](100.0 * $done / [Math]::Max([long]1, [long]$bytes))
    $now = Get-Date; $dt = ($now - $lastTs).TotalSeconds
    $inst = 0.0; if ($dt -gt 0) { $inst = ($done - $last) / 1MB / $dt }; if ($inst -lt 0) { $inst = 0 }
    $sp = 0.7 * $sp + 0.3 * $inst
    $last = $done; $lastTs = $now
    $eta = 0; if ($sp -gt 0.2) { $eta = ($bytes - $done) / 1MB / $sp / 60 }
    $fill = [int](20 * $pct / 100)
    $bar = "[" + ("#" * $fill) + ("-" * (20 - $fill)) + "]"
    Render ("3.2/archive {0} {1,3}% | {2,6:N2}/{3,6:N2} GB | {4,5:N1} MB/s | ETA {5,3:N0}m | ok {6} skip {7} fail {8}" -f $bar, $pct, ($done/1GB), ($bytes/1GB), $sp, $eta, $st.ok, $st.skip, $st.fail)
}
$proc.WaitForExit()
Write-Host ""
$resFile = $mf.Replace(".json", ".result.json")
$sum = $null
if (Test-Path $resFile) { try { $sum = Get-Content $resFile -Raw | ConvertFrom-Json } catch {} }
if (-not $sum) { Write-Host "[!] 没拿到结果文件，下载器可能异常退出" -ForegroundColor Yellow } else {
    Write-Host ("完成: ok " + $sum.ok + " / skip " + $sum.skip + " / fail " + $sum.fail + " | " + [Math]::Round($sum.seconds) + " 秒") -ForegroundColor Green
    if ($sum.fail -gt 0 -and $sum.failures) { Write-Host ("  失败样本: " + (($sum.failures | Select-Object -First 3) -join " | ")) -ForegroundColor Yellow }
}
$sz = 0L
Get-ChildItem -LiteralPath $verRoot -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object { $sz += $_.Length }
Write-Host ("实际占用: {0:N2} GB | {1}" -f ($sz/1GB), $verRoot) -ForegroundColor Cyan
