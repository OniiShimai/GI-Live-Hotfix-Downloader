# 专用于 3.4_live：三端（PC/Android/iOS）全量热更下载，走社区镜像（官方 CDN 已删 3.4）
# 依赖同目录 dl.mjs（Node 并发下载器）
param(
    [string]$OutRoot = "",
    [string]$Clients = "StandaloneWindows64,Android,iOS",
    [int]$Threads = 16,
    [string]$Proxy = "",
    [switch]$AllVoice,
    [switch]$Yes,
    [switch]$DryRun,
    [int]$LimitFiles = 0,
    [switch]$SetPath,
    [string]$Mirror = "https://mirror.autopatch-reversedrooms.workers.dev/anime-cn",
    [int]$ScanRetries = 3
)

$ErrorActionPreference = "Stop"
if ($Proxy) {
    $env:NODE_USE_ENV_PROXY = "1"
    $env:HTTP_PROXY = $Proxy
    $env:HTTPS_PROXY = $Proxy
    Write-Host ("已启用代理(仅 node 下载走): " + $Proxy) -ForegroundColor Yellow
}
Add-Type -AssemblyName System.Net.Http
[System.Net.ServicePointManager]::DefaultConnectionLimit = 16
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
        Write-Host "首次运行，需要设置下载目录（之后会记住）" -ForegroundColor Cyan
        $ans = Read-Host ("下载目录（回车 = " + $defaultRoot + "）")
        if (-not $ans -or -not $ans.Trim()) { $ans = $defaultRoot }
        $OutRoot = Normalize-Root $ans
        Save-Root $OutRoot
    }
} else {
    $OutRoot = Normalize-Root $OutRoot
    if (-not $DryRun) { Save-Root $OutRoot }
}
$cfgPath = Join-Path $here "config.json"
$dlJs = Join-Path $here "dl.mjs"
$cfg = Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
$node = Get-Command node -ErrorAction SilentlyContinue
if (-not $node) { Write-Host "PATH 里找不到 node"; exit 1 }

$SRV = $Mirror.TrimEnd("/")
$NET_FAIL = $false
$BRANCH = "3.4_live"
$e = $cfg.$BRANCH
$RES_REV = [string]$e.res
$langDeny = @("Japanese", "English(US)", "Korean")

$Http = New-Object System.Net.Http.HttpClient
$Http.Timeout = [System.Threading.Timeout]::InfiniteTimeSpan
$Http.DefaultRequestHeaders.UserAgent.ParseAdd("gi34/1.0")

function Get-Text([string]$u) {
    try { $r = $Http.GetAsync($u).Result; if ($r.IsSuccessStatusCode) { return $r.Content.ReadAsStringAsync().Result } } catch {}
    return $null
}
function Head-Status([string]$u) {
    for ($i = 1; $i -le [Math]::Max(1, $ScanRetries); $i++) {
        try {
            $req = New-Object System.Net.Http.HttpRequestMessage ([System.Net.Http.HttpMethod]::Head), $u
            $r = $Http.SendAsync($req).Result
            return [int]$r.StatusCode
        } catch { $script:NET_FAIL = $true }
        if ($i -lt $ScanRetries) { Start-Sleep -Seconds 2 }
    }
    return -1
}

function Parse-List([string]$t) {
    $o = New-Object System.Collections.ArrayList
    foreach ($raw in ($t -split "\n")) {
        $l = $raw.Trim(); if (-not $l) { continue }
        if ($l.StartsWith("{")) { try { $j = $l | ConvertFrom-Json; [void]$o.Add([pscustomobject]@{ n=[string]$j.remoteName; s=[long]$j.fileSize; m=[string]$j.md5 }); continue } catch {} }
        $mm = [regex]::Match($l, "^(\S+)\s+(\S+)\|(\d+)$")
        if ($mm.Success) { [void]$o.Add([pscustomobject]@{ n=$mm.Groups[1].Value; s=[long]$mm.Groups[3].Value; m=$mm.Groups[2].Value }) }
    }
    return $o
}
function Resolve-Rel([string]$name) {
    $i = $name.LastIndexOf(".")
    $ext = ""
    if ($i -ge 0) { $ext = $name.Substring($i).ToLower() }
    if ($ext -eq ".blk") { return "AssetBundles/" + $name }
    if ($ext -eq ".pck") { return "AudioAssets/" + $name }
    if ($ext -eq ".cuepoint" -or $ext -eq ".srt" -or $ext -eq ".usm") { return "VideoAssets/" + $name }
    if ($name -eq "svc_catalog") { return "AssetBundles/" + $name }
    return $name
}

$clientList = @($Clients.Split(",") | ForEach-Object { $_.Trim() } | Where-Object { $_ })
Write-Host ("3.4 专用下载 | 镜像: " + $SRV) -ForegroundColor Green
Write-Host ("客户端: " + ($clientList -join ", ") + " | 语音: " + $(if ($AllVoice) { "全部语言" } else { "仅中文" }))

$jobs = New-Object System.Collections.ArrayList
foreach ($client in $clientList) {
    $br = Get-Text ("$SRV/client_game_res/$BRANCH/output_" + $RES_REV + "/client/" + $client + "/base_revision")
    if (-not $br) { Write-Host ("[!] " + $client + " base_revision 取不到") -ForegroundColor Yellow; continue }
    $baseRev = ($br.Trim() -split "\s+") -join "_"
    $probe = Head-Status ("$SRV/client_game_res/$BRANCH/output_" + $baseRev + "/client/" + $client + "/ctable.dat")
    if ($probe -ne 200) {
        if ($probe -eq -1) { Write-Host ("[跳过] " + $client + "：镜像连不上（网络失败）") -ForegroundColor Red } else { Write-Host ("[跳过] " + $client + "：镜像上没有该端的文件（ctable.dat 返回 " + $probe + "）") -ForegroundColor Yellow }
        continue
    }
    $t = Get-Text ("$SRV/client_game_res/$BRANCH/output_" + $RES_REV + "/client/" + $client + "/res_versions_external")
    if (-not $t) { Write-Host ("[!] " + $client + " 清单取不到") -ForegroundColor Yellow; continue }
    $ent = @(Parse-List $t)
    if (-not $AllVoice) { $ent = @($ent | Where-Object { $langDeny -notcontains $(if ($_.n.Contains("/")) { $_.n.Split("/")[0] } else { "" }) }) }
    if ($LimitFiles -gt 0 -and $ent.Count -gt $LimitFiles) { $ent = $ent[0..($LimitFiles - 1)] }
    $items = New-Object System.Collections.ArrayList
    foreach ($x in $ent) {
        $rel = Resolve-Rel $x.n
        $o = [ordered]@{}
        $o["path"] = (("client_game_res/$BRANCH/output_" + $RES_REV + "/client/" + $client + "/" + $rel) -replace "/", "\")
        $o["size"] = $x.s
        $o["md5"] = $x.m
        $o["urls"] = @(("$SRV/client_game_res/$BRANCH/output_" + $baseRev + "/client/" + $client + "/" + $rel), ("$SRV/client_game_res/$BRANCH/output_" + $RES_REV + "/client/" + $client + "/" + $rel))
        [void]$items.Add($o)
    }
    [void]$jobs.Add([pscustomobject]@{ Client = $client; Items = $items; Bytes = (($ent | Measure-Object -Property s -Sum).Sum); BaseRev = $baseRev })
}

# 设计数据（两端通用，按版本一份）
$designItems = New-Object System.Collections.ArrayList
$dBytes = 0L
foreach ($pair in @(@("silence", [string]$e.silence, "client_silence"), @("data", [string]$e.data, "client"))) {
    $rev = $pair[1]; $sub = $pair[2]
    if (-not $rev) { continue }
    $t = Get-Text ("$SRV/client_design_data/$BRANCH/output_$rev/$sub/General/AssetBundles/data_versions")
    if (-not $t) { Write-Host ("[!] 设计数据 " + $pair[0] + " 取不到") -ForegroundColor Yellow; continue }
    foreach ($x in (Parse-List $t)) {
        $o = [ordered]@{}
        $o["path"] = (("client_design_data/$BRANCH/output_$rev/$sub/General/AssetBundles/" + $x.n) -replace "/", "\")
        $o["size"] = $x.s
        $o["md5"] = $x.m
        $o["urls"] = @(("$SRV/client_design_data/$BRANCH/output_$rev/$sub/General/AssetBundles/" + $x.n))
        [void]$designItems.Add($o)
        $dBytes += $x.s
    }
}

$total = 0L
foreach ($j in $jobs) { $total += $j.Bytes }
$total += $dBytes
$freeGB = 0
try { $freeGB = (Get-PSDrive -Name $OutRoot.Substring(0,1)).Free / 1GB } catch {}
Write-Host ""
Write-Host ("计划: {0} 个端 | 资源 {1:N2} GB + 设计数据 {2:N2} GB = {3:N2} GB | 线程 {4}" -f $jobs.Count, (($total-$dBytes)/1GB), ($dBytes/1GB), ($total/1GB), $Threads) -ForegroundColor Cyan
Write-Host ("输出: {0}\3.4_live | 盘剩余 {1:N1} GB" -f $OutRoot, $freeGB)
foreach ($j in $jobs) { Write-Host ("  {0}: {1} 个 / {2:N2} GB (base={3})" -f $j.Client, $j.Items.Count, ($j.Bytes/1GB), $j.BaseRev) }
Write-Host ("  设计数据: {0} 个 / {1:N2} GB" -f $designItems.Count, ($dBytes/1GB))
if ($jobs.Count -eq 0 -and $designItems.Count -eq 0) {
    Write-Host ""
    if ($NET_FAIL) { Write-Host "[失败] 镜像连不上，没有拿到任何清单。等镜像恢复后再跑，或换镜像：-Mirror <地址>" -ForegroundColor Red }
    else { Write-Host "[失败] 镜像上 3.4 的端与设计数据都取不到（可能已被移除）。" -ForegroundColor Red }
    Write-Host ("镜像: " + $SRV)
    exit 2
}
if ($DryRun) { exit 0 }
if (-not $Yes) {
    $go = Read-Host ("即将下载 " + ("{0:N2}" -f ($total/1GB)) + " GB 到 " + $OutRoot + "，回车开始 / n 取消")
    if ($go -and $go.Trim().ToLower() -eq "n") { Write-Host "已取消"; exit 0 }
}

$verRoot = Join-Path $OutRoot "3.4_live"
if (-not (Test-Path $verRoot)) { New-Item -ItemType Directory -Path $verRoot -Force | Out-Null }
$stdinFile = Join-Path $here "_stdin.empty"
if (-not (Test-Path $stdinFile)) { [System.IO.File]::WriteAllText($stdinFile, "") }

function Run-Node([string]$tag, $items, [string]$label) {
    if ($items.Count -eq 0) { return @{ ok = 0; fail = 0; failures = @() } }
    $mf = Join-Path $verRoot ("_manifest_" + $tag + ".json")
    $obj = [ordered]@{ root = $verRoot; items = $items }
    [System.IO.File]::WriteAllText($mf, ($obj | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))
    $expected = 0L
    foreach ($it in $items) { $expected += [long]$it["size"] }
    if ($expected -le 0) { $expected = 1 }
    $statusFile = $mf + ".status.json"
    if (Test-Path $statusFile) { Remove-Item $statusFile -Force -ErrorAction SilentlyContinue }
    $log = Join-Path $verRoot ("_dl_" + $tag + ".log")
    $argLine = "`"$dlJs`" `"$mf`" $Threads 45000"
    $proc = Start-Process -FilePath $node.Source -ArgumentList $argLine -WorkingDirectory $here -NoNewWindow -PassThru -RedirectStandardOutput $log -RedirectStandardInput $stdinFile
    $t0 = Get-Date; $last = 0L; $lastTs = $t0; $sp = 0.0
    while (-not $proc.HasExited) {
        Start-Sleep -Milliseconds 900
        $st = $null
        if (Test-Path $statusFile) { try { $st = Get-Content $statusFile -Raw | ConvertFrom-Json } catch {} }
        if (-not $st) { continue }
        $done = [long]$st.doneBytes
        if ($done -gt $expected) { $done = $expected }
        $pct = [int](100 * $done / $expected); if ($pct -gt 100) { $pct = 100 }
        $now = Get-Date; $dt = ($now - $lastTs).TotalSeconds
        $inst = 0.0; if ($dt -gt 0) { $inst = ($done - $last) / 1MB / $dt }; if ($inst -lt 0) { $inst = 0 }
        $sp = 0.7 * $sp + 0.3 * $inst
        $last = $done; $lastTs = $now
        $eta = 0; if ($sp -gt 0.2) { $eta = ($expected - $done) / 1MB / $sp / 60 }
        $fill = [int](20 * $pct / 100)
        $bar = "[" + ("#" * $fill) + ("-" * (20 - $fill)) + "]"
        $line = "{0} {1} {2,3}% | {3,6:N2}/{4,6:N2} GB | {5,5:N1} MB/s | ETA {6,3:N0}m | ok {7} skip {8} fail {9}" -f $label, $bar, $pct, ($done/1GB), ($expected/1GB), $sp, $eta, $st.ok, $st.skip, $st.fail
        $w = 110
        try { $w = [Console]::WindowWidth - 2 } catch {}
        if ($w -lt 60) { $w = 60 }
        if ($line.Length -gt $w) { $line = $line.Substring(0, $w) } else { $line = $line.PadRight($w) }
        Write-Host ("`r" + $line) -NoNewline
    }
    $proc.WaitForExit(); Write-Host ""
    $resFile = $mf.Replace(".json", ".result.json")
    $sum = $null
    if (Test-Path $resFile) { try { $sum = Get-Content $resFile -Raw | ConvertFrom-Json } catch {} }
    if (-not $sum) { $sum = [pscustomobject]@{ ok = 0; fail = $items.Count; failures = @() } }
    return @{ ok = [int]$sum.ok; fail = [int]$sum.fail; failures = @($sum.failures) }
}

$report = New-Object System.Collections.ArrayList
foreach ($j in $jobs) {
    Write-Host ""
    Write-Host ("===== 3.4_live / " + $j.Client + " ===== " + $j.Items.Count + " 个 / " + ("{0:N2}" -f ($j.Bytes/1GB)) + " GB") -ForegroundColor Cyan
    $r = Run-Node ("3.4_" + $j.Client) $j.Items ("3.4/" + $j.Client)
    [void]$report.Add([pscustomobject]@{ Target = $j.Client; Ok = $r.ok; Fail = $r.fail })
    Write-Host ("  -> ok " + $r.ok + " / fail " + $r.fail) -ForegroundColor DarkGray
}
if ($designItems.Count -gt 0) {
    Write-Host ""
    Write-Host ("===== 3.4_live / 设计数据 =====") -ForegroundColor Cyan
    $r = Run-Node "3.4_design" $designItems "3.4/设计"
    [void]$report.Add([pscustomobject]@{ Target = "设计数据"; Ok = $r.ok; Fail = $r.fail })
}

Write-Host ""
Write-Host "========== 汇总 ==========" -ForegroundColor Cyan
$report | ForEach-Object { Write-Host ("  {0,-20} ok {1} fail {2}" -f $_.Target, $_.Ok, $_.Fail) }
$sz = 0L
Get-ChildItem -LiteralPath $verRoot -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object { $sz += $_.Length }
Write-Host ("实际占用: {0:N2} GB | {1}" -f ($sz/1GB), $verRoot) -ForegroundColor Green
