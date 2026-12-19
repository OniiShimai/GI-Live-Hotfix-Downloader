# 多线程版：全量热更（Android+iOS，语音只留中文），用 Node 并发下载，输出固定 E:\热更新\<版本>_live
# 依赖同目录的 dl.mjs（Node 18+，本机已装 Node 26）
param(
    [string]$OutRoot = "",
    [string]$Versions = "",
    [string]$Clients = "Android,iOS",
    [int]$Threads = 0,
    [string]$Proxy = "",
    [switch]$Merge,
    [int]$IdleSec = 45,
    [switch]$Yes,
    [switch]$DryRun,
    [int]$LimitFiles = 0,
    [string]$AltUrl = "https://autopatchhk.yuanshen.com",
    [switch]$SetPath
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
    if ($rp -match "^[A-Za-z]:$") { $rp = $rp + "\热更新" }
    else { if ($rp -match "^[A-Za-z]:$") { $rp = $rp + "\热更新" } }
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
        Write-Host "首次运行，需要设置下载目录（之后会记住，可用 设置下载目录.bat 修改）" -ForegroundColor Cyan
        $ans = Read-Host ("下载目录（回车 = " + $defaultRoot + "）")
        if (-not $ans -or -not $ans.Trim()) { $ans = $defaultRoot }
        $OutRoot = Normalize-Root $ans
        Save-Root $OutRoot
        Write-Host ("已记住下载目录: " + $OutRoot) -ForegroundColor Green
    }
} else {
    $OutRoot = Normalize-Root $OutRoot
    if (-not $DryRun) { Save-Root $OutRoot }
}
$cfgPath = Join-Path $here "config.json"
$dlJs = Join-Path $here "dl.mjs"
if (-not (Test-Path $cfgPath)) { Write-Host "找不到 config.json"; exit 1 }
if (-not (Test-Path $dlJs)) { Write-Host "找不到 dl.mjs"; exit 1 }
$node = (Get-Command node -ErrorAction SilentlyContinue)
if (-not $node) { Write-Host "PATH 里找不到 node.exe，请把 C:\Program Files\nodejs 加进 PATH"; exit 1 }
$cfg = Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
$url = $cfg.config.url
$exclude = @("3.2_live", "3.4_live")
$langDeny = @("Japanese", "English(US)", "Korean")
if (-not (Test-Path $OutRoot)) { New-Item -ItemType Directory -Path $OutRoot -Force | Out-Null }
Write-Host ("输出根目录: " + $OutRoot) -ForegroundColor Green

if ($Threads -le 0) {
    if ($Yes -or $DryRun) { $Threads = 12 }
    else {
        Write-Host ""
        Write-Host "线程数（并发连接）：8 = 保守   12 = 默认最稳   16 = 偏快   20 = 激进   24 = 极速（易被限速）" -ForegroundColor Cyan
        $tans = Read-Host "输入线程数（回车 = 12）"
        $tnum = 0
        if ($tans -and $tans.Trim() -and [int]::TryParse($tans.Trim(), [ref]$tnum) -and $tnum -ge 1 -and $tnum -le 32) { $Threads = $tnum }
        else { if ($tans -and $tans.Trim()) { Write-Host "输入无效，用默认 12" -ForegroundColor Yellow }; $Threads = 12 }
    }
}
Write-Host ("本次线程数: " + $Threads) -ForegroundColor Green

$Http = New-Object System.Net.Http.HttpClient
$Http.Timeout = [System.Threading.Timeout]::InfiniteTimeSpan
$Http.DefaultRequestHeaders.UserAgent.ParseAdd("gi-mtdl/1.0")

function Parse-List([string]$text) {
    $o = New-Object System.Collections.ArrayList
    foreach ($raw in ($text -split "\n")) {
        $line = $raw.Trim()
        if (-not $line) { continue }
        if ($line.StartsWith("{")) {
            try { $j = $line | ConvertFrom-Json;
                [void]$o.Add([pscustomobject]@{ n = [string]$j.remoteName; s = [long]$j.fileSize; p = [bool]$j.isPatch; m = [string]$j.md5 }); continue } catch {}
        }
        $mm = [regex]::Match($line, "^(\S+)\s+(\S+)\|(\d+)$")
        if ($mm.Success) { [void]$o.Add([pscustomobject]@{ n = $mm.Groups[1].Value; s = [long]$mm.Groups[3].Value; p = $false; m = $mm.Groups[2].Value }); continue }
    }
    return $o
}

function Resolve-Rel([string]$name) {
    $ext = ""
    $i = $name.LastIndexOf(".")
    if ($i -ge 0) { $ext = $name.Substring($i) }
    foreach ($pr in $cfg.system.dirMappings.PSObject.Properties) { if ($pr.Value -contains $ext) { return ($pr.Name + "/" + $name) } }
    foreach ($pr in $cfg.system.nameMappings.PSObject.Properties) { if ($pr.Value -contains $name) { return ($pr.Name + "/" + $name) } }
    return $name
}

function Fetch-Many([string[]]$urls, [string]$label) {
    $map = @{}
    if ($urls.Count -eq 0) { return $map }
    $tasks = New-Object System.Collections.ArrayList
    foreach ($u in $urls) { [void]$tasks.Add($Http.GetAsync($u)) }
    for ($i = 0; $i -lt $urls.Count; $i++) {
        $txt = $null
        try { $r = $tasks[$i].Result; if ($r.IsSuccessStatusCode) { $txt = $r.Content.ReadAsStringAsync().Result } } catch {}
        $map[$urls[$i]] = $txt
    }
    Write-Host ("  " + $label + ": " + $urls.Count + " 个") -ForegroundColor DarkGray
    return $map
}

$allVersions = @($cfg.PSObject.Properties.Name | Where-Object { $_ -match "^\d+\.\d+_live$" } |
    Where-Object { $exclude -notcontains $_ } |
    Sort-Object { $p = ($_ -replace "_live$","").Split("."); [int]$p[0] * 100 + [int]$p[1] })

if (-not $Versions) {
    Write-Host ""
    Write-Host ("可选版本（{0} 个，已排除 3.2/3.4）：" -f $allVersions.Count) -ForegroundColor Cyan
    $disp = @($allVersions | ForEach-Object { $_ -replace "_live$","" })
    $line = "  "
    for ($i = 0; $i -lt $disp.Count; $i++) { $line += $disp[$i].PadRight(6); if (($i + 1) % 10 -eq 0) { Write-Host $line; $line = "  " } }
    if ($line.Trim()) { Write-Host $line }
    Write-Host "输入版本号（例：7.2 或 6.6,6.7）；回车 = 全部" -ForegroundColor Yellow
    $ans = Read-Host "要下载的版本"
    if ($ans -and $ans.Trim()) { $Versions = $ans.Trim() }
}
if ($Versions) { $list = @($Versions.Split(",") | ForEach-Object { $v = $_.Trim(); if ($v -match "_live$") { $v } else { $v + "_live" } }) } else { $list = $allVersions }
$clientList = @($Clients.Split(",") | ForEach-Object { $_.Trim() } | Where-Object { $_ })

# ---------- 扫描 ----------
$pairs = New-Object System.Collections.ArrayList
foreach ($ver in $list) {
    if ($exclude -contains $ver) { Write-Host ("[跳过] " + $ver) -ForegroundColor DarkGray; continue }
    if (-not $cfg.$ver) { Write-Host ("[!] 无此版本: " + $ver) -ForegroundColor Yellow; continue }
    foreach ($client in $clientList) { [void]$pairs.Add([pscustomobject]@{ Ver = $ver; Client = $client }) }
}
Write-Host ("① 读取 base_revision（{0} 个）..." -f $pairs.Count) -ForegroundColor Cyan
$brUrls = @($pairs | ForEach-Object { "$url/client_game_res/$($_.Ver)/output_" + $cfg.($_.Ver).res + "/client/$($_.Client)/base_revision" })
$brMap = Fetch-Many $brUrls "base_revision"
$baseRevOf = @{}
foreach ($pr in $pairs) {
    $u = "$url/client_game_res/$($pr.Ver)/output_" + $cfg.($pr.Ver).res + "/client/$($pr.Client)/base_revision"
    $raw = $brMap[$u]
    $rev = [string]$cfg.($pr.Ver).res
    if ($raw) { $rev = ($raw.Trim() -split "\s+") -join "_" }
    $baseRevOf[$pr.Ver + "|" + $pr.Client] = $rev
}
$listUrls = New-Object System.Collections.ArrayList
foreach ($pr in $pairs) {
    $b = $baseRevOf[$pr.Ver + "|" + $pr.Client]; $r = [string]$cfg.($pr.Ver).res
    [void]$listUrls.Add("$url/client_game_res/$($pr.Ver)/output_$b/client/$($pr.Client)/res_versions_external")
    if ($b -ne $r) { [void]$listUrls.Add("$url/client_game_res/$($pr.Ver)/output_$r/client/$($pr.Client)/res_versions_external") }
}
foreach ($ver in $list) {
    $e = $cfg.$ver
    if (-not $e) { continue }
    if ($e.silence) { [void]$listUrls.Add("$url/client_design_data/$ver/output_" + $e.silence + "/client_silence/General/AssetBundles/data_versions") }
    if ($e.data) { [void]$listUrls.Add("$url/client_design_data/$ver/output_" + $e.data + "/client/General/AssetBundles/data_versions") }
}
Write-Host ("② 读取清单（{0} 个）..." -f $listUrls.Count) -ForegroundColor Cyan
$txtMap = Fetch-Many @($listUrls) "清单"

# ---------- 组装任务 ----------
$jobs = New-Object System.Collections.ArrayList
$designJobs = @{}
foreach ($pr in $pairs) {
    $ver = $pr.Ver; $client = $pr.Client
    $resRev = [string]$cfg.$ver.res
    $baseRev = $baseRevOf[$ver + "|" + $client]
    $tBase = $txtMap["$url/client_game_res/$ver/output_$baseRev/client/$client/res_versions_external"]
    $tRes = $txtMap["$url/client_game_res/$ver/output_$resRev/client/$client/res_versions_external"]
    $manifest = $tRes
    if (-not $manifest) { $manifest = $tBase }
    if (-not $manifest) { Write-Host ("[!] " + $ver + "/" + $client + " 清单取不到") -ForegroundColor Yellow; continue }
    $ent = @(Parse-List $manifest | Where-Object { $langDeny -notcontains ($(if ($_.n.Contains("/")) { $_.n.Split("/")[0] } else { "" })) })
    if ($LimitFiles -gt 0 -and $ent.Count -gt $LimitFiles) { $ent = $ent[0..($LimitFiles - 1)] }
    $resRoot = "client_game_res/$ver/output_$resRev/client/$client"
    $baseRoot = "client_game_res/$ver/output_$baseRev/client/$client"
    $items = New-Object System.Collections.ArrayList
    $nBase = 0; $nPatch = 0; $bBase = 0L; $bPatch = 0L
    foreach ($e in $ent) {
        $rel = (Resolve-Rel $e.n)
        $isPatch = [bool]$e.p
        $u1 = "$url/client_game_res/$ver/output_$baseRev/client/$client/$rel"
        $u2 = "$url/client_game_res/$ver/output_$resRev/client/$client/$rel"
        $u3 = "$AltUrl/client_game_res/$ver/output_$baseRev/client/$client/$rel"
        $root = $resRoot
        if ((-not $Merge) -and (-not $isPatch)) { $root = $baseRoot; $nBase++; $bBase += $e.s } else { $nPatch++; $bPatch += $e.s }
        $obj = [ordered]@{}
        $obj["path"] = (($root + "/" + $rel) -replace "/", "\")
        $obj["size"] = $e.s
        $obj["md5"] = $e.m
        $obj["urls"] = $(if ($isPatch) { @($u2, $u1, $u3) } else { @($u1, $u2, $u3) })
        [void]$items.Add($obj)
    }
    $bytes = (($ent | Measure-Object -Property s -Sum).Sum)
    [void]$jobs.Add([pscustomobject]@{ Ver = $ver; Client = $client; ResRev = $resRev; BaseRev = $baseRev; Items = $items; Bytes = $bytes; NBase = $nBase; NPatch = $nPatch; BBase = $bBase; BPatch = $bPatch })
}
foreach ($ver in $list) {
    $e = $cfg.$ver
    if (-not $e) { continue }
    $items = New-Object System.Collections.ArrayList
    $bytes = 0L
    $pairs2 = @()
    if ($e.silence) { $pairs2 += ,@("silence", [string]$e.silence, "client_silence") }
    if ($e.data) { $pairs2 += ,@("data", [string]$e.data, "client") }
    foreach ($pr2 in $pairs2) {
        $rev = $pr2[1]; $sub = $pr2[2]
        $t = $txtMap["$url/client_design_data/$ver/output_$rev/$sub/General/AssetBundles/data_versions"]
        if (-not $t) { continue }
        foreach ($en in (Parse-List $t)) {
            $o = [ordered]@{}
            $o["path"] = (("client_design_data/$ver/output_$rev/$sub/General/AssetBundles/" + $en.n) -replace "/", "\")
            $o["size"] = $en.s
            $o["md5"] = $en.m
            $drel = "client_design_data/$ver/output_$rev/$sub/General/AssetBundles/" + $en.n
            $du1 = $url + "/" + $drel
            $du2 = $AltUrl + "/" + $drel
            $o["urls"] = @($du1, $du2)
            [void]$items.Add($o)
            $bytes += $en.s
        }
    }
    $designJobs[$ver] = [pscustomobject]@{ Items = $items; Bytes = $bytes }
}

$totalRes = 0L
foreach ($j in $jobs) { $totalRes += $j.Bytes }
$totalDesign = 0L
foreach ($k in $designJobs.Keys) { $totalDesign += $designJobs[$k].Bytes }
$totalBytes = $totalRes + $totalDesign
$freeGB = 0
try { $freeGB = (Get-PSDrive -Name $OutRoot.Substring(0,1)).Free / 1GB } catch {}
Write-Host ""
Write-Host ("计划: {0} 个版本×端 | 资源 {1:N2} GB + 设计数据 {2:N2} GB = {3:N2} GB | 并发 {4}" -f $jobs.Count, ($totalRes/1GB), ($totalDesign/1GB), ($totalBytes/1GB), $Threads) -ForegroundColor Green
Write-Host ("输出: {0}\<版本>_live | 该盘剩余 {1:N1} GB" -f $OutRoot, $freeGB)
if ($freeGB -gt 0 -and $freeGB -lt ($totalBytes/1GB)) { Write-Host "[!] 空间可能不足" -ForegroundColor Yellow }
Write-Host ("形态: " + $(if ($Merge) { "合并（只保留 output_<resRev>）" } else { "不合并（output_<baseRev> 基线 + output_<resRev> 补丁，同迅雷包）" })) -ForegroundColor DarkGray
if ($DryRun) {
    foreach ($j in $jobs) { Write-Host ("  {0}/{1}: {2} 个文件 / {3:N2} GB  [base {4} 个/{5:N2} GB + patch {6} 个/{7:N2} GB]" -f $j.Ver, $j.Client, $j.Items.Count, ($j.Bytes/1GB), $j.NBase, ($j.BBase/1GB), $j.NPatch, ($j.BPatch/1GB)) }
    foreach ($ver in $list) { if ($designJobs[$ver]) { Write-Host ("  {0}/设计数据: {1} 个 / {2:N2} GB" -f $ver, $designJobs[$ver].Items.Count, ($designJobs[$ver].Bytes/1GB)) } }
    exit 0
}
if (-not $Yes) {
    $go = Read-Host ("即将下载 " + ("{0:N2}" -f ($totalBytes/1GB)) + " GB 到 " + $OutRoot + "，并发 " + $Threads + "，回车开始 / n 取消")
    if ($go -and $go.Trim().ToLower() -eq "n") { Write-Host "已取消"; exit 0 }
}
# ---------- 下载 ----------
$report = New-Object System.Collections.ArrayList
$stdinFile = Join-Path $here "_stdin.empty"
if (-not (Test-Path $stdinFile)) { [System.IO.File]::WriteAllText($stdinFile, "") }

function Size-Of([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return 0L }
    $m = Get-ChildItem -LiteralPath $path -Recurse -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum
    if ($m.Sum) { return [long]$m.Sum }
    return 0L
}

function Render([string]$text) {
    $w = 110
    try { $w = [Console]::WindowWidth - 2 } catch {}
    if ($w -lt 50) { $w = 50 }
    $t = ($text -replace "[\r\n]", " ")
    if ($t.Length -gt $w) { $t = $t.Substring(0, $w) } else { $t = $t.PadRight($w) }
    try { Write-Host ("`r" + $t) -NoNewline } catch {}
}

function Run-Node([string]$verRoot, [string]$tag, $items, [string]$watchPath, [string]$label) {
    if ($items.Count -eq 0) { return @{ ok = 0; fail = 0; failures = @() } }
    $mf = Join-Path $verRoot ("_manifest_" + $tag + ".json")
    $obj = [ordered]@{}
    $obj["root"] = $verRoot
    $obj["items"] = $items
    $json = ($obj | ConvertTo-Json -Depth 8)
    [System.IO.File]::WriteAllText($mf, $json, (New-Object System.Text.UTF8Encoding($false)))
    $expected = 0L
    foreach ($it in $items) { $expected += [long]$it["size"] }
    if ($expected -le 0) { $expected = 1 }
    $statusFile = $mf + ".status.json"
    if (Test-Path $statusFile) { Remove-Item $statusFile -Force -ErrorAction SilentlyContinue }
    $log = Join-Path $verRoot ("_dl_" + $tag + ".log")
    $idleMs = $IdleSec * 1000
    $argLine = "`"$dlJs`" `"$mf`" $Threads $idleMs"
    $proc = Start-Process -FilePath $node.Source -ArgumentList $argLine -WorkingDirectory $here -NoNewWindow -PassThru -RedirectStandardOutput $log -RedirectStandardInput $stdinFile
    $t0 = Get-Date
    $lastBytes = 0L
    $lastTs = $t0
    $spSmooth = 0.0
    while (-not $proc.HasExited) {
        Start-Sleep -Milliseconds 800
        $st = $null
        if (Test-Path $statusFile) { try { $st = Get-Content $statusFile -Raw | ConvertFrom-Json } catch {} }
        if (-not $st) { continue }
        $done = [long]$st.doneBytes
        if ($done -gt $expected) { $done = $expected }
        $pct = [int](100 * $done / $expected)
        if ($pct -gt 100) { $pct = 100 }
        if ($pct -lt 0) { $pct = 0 }
        $now = Get-Date
        $dt = ($now - $lastTs).TotalSeconds
        $inst = 0.0
        if ($dt -gt 0) { $inst = ($done - $lastBytes) / 1MB / $dt }
        if ($inst -lt 0) { $inst = 0 }
        $spSmooth = 0.7 * $spSmooth + 0.3 * $inst
        $lastBytes = $done
        $lastTs = $now
        $eta = 0
        if ($spSmooth -gt 0.2) { $eta = ($expected - $done) / 1MB / $spSmooth / 60 }
        $fill = [int](22 * $pct / 100)
        $bar = "[" + ("#" * $fill) + ("-" * (22 - $fill)) + "]"
        $fmt = "{0} {1} {2,3}% | {3,6:N2}/{4,6:N2} GB | {5,5:N1} MB/s | ETA {6,3:N0}m | ok {7} skip {8} retry {9} fail {10}"
        Render ($fmt -f $label, $bar, $pct, ($done/1GB), ($expected/1GB), $spSmooth, $eta, $st.ok, $st.skip, $st.retry, $st.fail)
    }
    $proc.WaitForExit()
    Render ("{0} 结束" -f $label)
    Write-Host ""
    $resFile = $mf.Replace(".json", ".result.json")
    $sum = $null
    if (Test-Path $resFile) { try { $sum = Get-Content $resFile -Raw | ConvertFrom-Json } catch {} }
    if (-not $sum) { $sum = [pscustomobject]@{ ok = 0; fail = $items.Count; failures = @() } }
    if ($null -ne $proc.ExitCode -and $proc.ExitCode -ne 0) { Write-Host ("  [!] node 退出码 " + $proc.ExitCode + "，失败 " + $sum.fail) -ForegroundColor Yellow }
    return @{ ok = [int]$sum.ok; fail = [int]$sum.fail; failures = @($sum.failures) }
}

foreach ($j in $jobs) {
    $verRoot = Join-Path $OutRoot $j.Ver
    if (-not (Test-Path $verRoot)) { New-Item -ItemType Directory -Path $verRoot -Force | Out-Null }
    $clientDir = Join-Path $verRoot ("client_game_res\" + $j.Ver + "\output_" + $j.ResRev + "\client\" + $j.Client)
    Write-Host ""
    Write-Host ("===== {0} / {1} =====  {2} 个 / {3:N2} GB" -f $j.Ver, $j.Client, $j.Items.Count, ($j.Bytes/1GB)) -ForegroundColor Cyan
    $r = Run-Node $verRoot ($j.Ver + "_" + $j.Client) $j.Items $clientDir ($j.Ver + "/" + $j.Client)
    if ($r.fail -gt 0) {
        $failSet = @{}
        foreach ($fp in $r.failures) { $failSet[$fp] = $true }
        $retry = @()
        foreach ($it in $j.Items) { if ($failSet.ContainsKey($it["path"])) { $retry += $it } }
        if ($retry.Count -gt 0) {
            Write-Host ("  ! " + $retry.Count + " 个失败，降线程重试") -ForegroundColor Yellow
            $savedThreads = $Threads
            $Threads = [Math]::Min(2, $Threads)
            $r2 = Run-Node $verRoot ($j.Ver + "_" + $j.Client + "_retry") $retry $clientDir ($j.Ver + "/" + $j.Client + " 重试")
            $Threads = $savedThreads
            $r.fail = $r2.fail
        }
    }
    if ($r.fail -eq 0) {
        if (-not (Test-Path $clientDir)) { New-Item -ItemType Directory -Path $clientDir -Force | Out-Null }
        New-Item -ItemType File -Path (Join-Path $clientDir "_full_cn.done") -Force | Out-Null
        [void]$report.Add([pscustomobject]@{ Ver = $j.Ver; Client = $j.Client; Status = "完成"; Fail = 0 })
        Write-Host "  OK 完成" -ForegroundColor Green
    } else {
        [void]$report.Add([pscustomobject]@{ Ver = $j.Ver; Client = $j.Client; Status = "未完成"; Fail = $r.fail })
        Write-Host ("  FAIL 仍有 " + $r.fail + " 个失败，重跑可续传") -ForegroundColor Red
    }
}

foreach ($ver in $list) {
    if (-not $designJobs[$ver]) { continue }
    if ($designJobs[$ver].Items.Count -eq 0) { continue }
    $verRoot = Join-Path $OutRoot $ver
    if (-not (Test-Path $verRoot)) { New-Item -ItemType Directory -Path $verRoot -Force | Out-Null }
    Write-Host ("=== {0} 设计数据  {1} 个 / {2:N2} GB" -f $ver, $designJobs[$ver].Items.Count, ($designJobs[$ver].Bytes/1GB)) -ForegroundColor Cyan
    $r = Run-Node $verRoot ($ver + "_design") $designJobs[$ver].Items (Join-Path $verRoot "client_design_data") ($ver + " 设计数据")
    Write-Host ("  设计数据 ok " + $r.ok + " fail " + $r.fail) -ForegroundColor DarkGray
}

Write-Host ""
Write-Host "========== 汇总 ==========" -ForegroundColor Cyan
$report | ForEach-Object { Write-Host ("  {0,-10} {1,-10} {2}  失败 {3}" -f $_.Ver, $_.Client, $_.Status, $_.Fail) }
Write-Host ("输出目录: " + $OutRoot) -ForegroundColor Green
