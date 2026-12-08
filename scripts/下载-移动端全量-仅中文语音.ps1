# 全量热更下载（Android+iOS，语音只留中文）——固定输出到 E:热更新<版本>_live
# 特性：交互选版本、按版本建目录、断点续传、下载后校验（大小/可选 MD5）、自动补全、进度条、排除 3.2/3.4
param(
    [string]$OutRoot = "E:\热更新",
    [string]$Versions = "",
    [string]$Clients = "Android,iOS",
    [switch]$Md5,
    [switch]$Yes,
    [switch]$DryRun,
    [int]$LimitFiles = 0,
    [string]$AltUrl = "https://autopatchhk.yuanshen.com"
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Net.Http
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
[System.Net.ServicePointManager]::DefaultConnectionLimit = 16
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$cfgPath = Join-Path $here "config.json"
$srcExe = Join-Path $here "fetchrel.exe"
if (-not (Test-Path $cfgPath)) { Write-Host "找不到 config.json"; exit 1 }
if (-not (Test-Path $srcExe)) { Write-Host "找不到 fetchrel.exe"; exit 1 }
$cfg = Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
$url = $cfg.config.url
$exclude = @("3.2_live", "3.4_live")
$langDeny = @("Japanese", "English(US)", "Korean")

if (-not (Test-Path $OutRoot)) { New-Item -ItemType Directory -Path $OutRoot -Force | Out-Null }
Write-Host ("输出根目录: " + $OutRoot) -ForegroundColor Green

$Http = New-Object System.Net.Http.HttpClient
$Http.Timeout = [System.Threading.Timeout]::InfiniteTimeSpan
$Http.DefaultRequestHeaders.UserAgent.ParseAdd("gi-fulldl/2.0")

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

function Filter-Voice($entries) {
    $k = New-Object System.Collections.ArrayList
    foreach ($e in $entries) {
        $seg = ""
        if ($e.n.Contains("/")) { $seg = $e.n.Split("/")[0] }
        if ($langDeny -contains $seg) { continue }
        [void]$k.Add($e)
    }
    return $k
}

function Resolve-Rel([string]$name) {
    $ext = ""
    $i = $name.LastIndexOf(".")
    if ($i -ge 0) { $ext = $name.Substring($i) }
    foreach ($pr in $cfg.system.dirMappings.PSObject.Properties) {
        if ($pr.Value -contains $ext) { return ($pr.Name + "/" + $name) }
    }
    foreach ($pr in $cfg.system.nameMappings.PSObject.Properties) {
        if ($pr.Value -contains $name) { return ($pr.Name + "/" + $name) }
    }
    return $name
}

function Fetch-Many([string[]]$urls, [string]$label) {
    $map = @{}
    if ($urls.Count -eq 0) { return $map }
    $tasks = New-Object System.Collections.ArrayList
    foreach ($u in $urls) { [void]$tasks.Add($Http.GetAsync($u)) }
    $done = 0
    for ($i = 0; $i -lt $urls.Count; $i++) {
        $txt = $null
        try { $r = $tasks[$i].Result; if ($r.IsSuccessStatusCode) { $txt = $r.Content.ReadAsStringAsync().Result } } catch {}
        $map[$urls[$i]] = $txt
        $done++
        if ($done % 20 -eq 0 -or $done -eq $urls.Count) { Write-Host ("  {0}: {1}/{2}" -f $label, $done, $urls.Count) -ForegroundColor DarkGray }
    }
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
    for ($i = 0; $i -lt $disp.Count; $i++) {
        $line += $disp[$i].PadRight(6)
        if (($i + 1) % 10 -eq 0) { Write-Host $line; $line = "  " }
    }
    if ($line.Trim()) { Write-Host $line }
    Write-Host "输入版本号（例：7.2 或 6.6,6.7,7.0）；回车 = 全部" -ForegroundColor Yellow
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
Write-Host ("① 读取 base_revision（{0} 个请求）..." -f $pairs.Count) -ForegroundColor Cyan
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
Write-Host ("② 读取清单（{0} 个请求）..." -f $listUrls.Count) -ForegroundColor Cyan
$txtMap = Fetch-Many @($listUrls) "清单"

$jobs = New-Object System.Collections.ArrayList
foreach ($pr in $pairs) {
    $ver = $pr.Ver; $client = $pr.Client
    $resRev = [string]$cfg.$ver.res
    $baseRev = $baseRevOf[$ver + "|" + $client]
    $tBase = $txtMap["$url/client_game_res/$ver/output_$baseRev/client/$client/res_versions_external"]
    $tRes = $txtMap["$url/client_game_res/$ver/output_$resRev/client/$client/res_versions_external"]
    $manifest = $tRes
    if (-not $manifest) { $manifest = $tBase }
    if (-not $manifest) { Write-Host ("[!] " + $ver + "/" + $client + " 清单取不到") -ForegroundColor Yellow; continue }
    # 以 res 清单为准：部分老版本(如1.1/1.2)的 base 清单只是「相对上一版的增量」，会漏文件；实际文件多在 base 目录
    $baseEnt = @(Filter-Voice (Parse-List $manifest))
    $resEnt = @(Filter-Voice (Parse-List $manifest) | Where-Object { $_.p })
    if ($LimitFiles -gt 0) {
        if ($baseEnt.Count -gt $LimitFiles) { $baseEnt = $baseEnt[0..($LimitFiles - 1)] }
        if ($resEnt.Count -gt $LimitFiles) { $resEnt = $resEnt[0..($LimitFiles - 1)] }
    }
    $bytes = 0L
    $bytes += (($baseEnt | Measure-Object -Property s -Sum).Sum)
    $bytes += (($resEnt | Measure-Object -Property s -Sum).Sum)
    [void]$jobs.Add([pscustomobject]@{ Ver = $ver; Client = $client; ResRev = $resRev; BaseRev = $baseRev; BaseEnt = $baseEnt; ResEnt = $resEnt; Bytes = $bytes })
}

$totalRes = 0L
foreach ($j in $jobs) { $totalRes += $j.Bytes }
$designOf = @{}
$totalDesign = 0L
foreach ($ver in $list) {
    $e = $cfg.$ver
    if (-not $e) { continue }
    $d = 0L
    if ($e.silence) { $t = $txtMap["$url/client_design_data/$ver/output_" + $e.silence + "/client_silence/General/AssetBundles/data_versions"]; if ($t) { $d += (($(Parse-List $t) | Measure-Object -Property s -Sum).Sum) } }
    if ($e.data) { $t = $txtMap["$url/client_design_data/$ver/output_" + $e.data + "/client/General/AssetBundles/data_versions"]; if ($t) { $d += (($(Parse-List $t) | Measure-Object -Property s -Sum).Sum) } }
    $designOf[$ver] = $d
    $totalDesign += $d
}
$totalBytes = $totalRes + $totalDesign
$freeGB = 0
try { $freeGB = (Get-PSDrive -Name $OutRoot.Substring(0,1)).Free / 1GB } catch {}
Write-Host ""
Write-Host ("计划: {0} 个版本×端 | 资源 {1:N2} GB + 设计数据 {2:N2} GB = {3:N2} GB" -f $jobs.Count, ($totalRes/1GB), ($totalDesign/1GB), ($totalBytes/1GB)) -ForegroundColor Green
Write-Host ("输出: {0}\<版本>_live | 该盘剩余 {1:N1} GB" -f $OutRoot, $freeGB)
if ($freeGB -gt 0 -and $freeGB -lt ($totalBytes/1GB)) { Write-Host "[!] 空间可能不足" -ForegroundColor Yellow }
if ($DryRun) {
    foreach ($j in $jobs) { Write-Host ("  {0}/{1}: 基线 {2} 个 + 增量 {3} 个 = {4:N2} GB (base={5})" -f $j.Ver, $j.Client, $j.BaseEnt.Count, $j.ResEnt.Count, ($j.Bytes/1GB), $j.BaseRev) }
    exit 0
}
if (-not $Yes) {
    $go = Read-Host ("即将下载 " + ("{0:N2}" -f ($totalBytes/1GB)) + " GB 到 " + $OutRoot + "，回车开始 / 输入 n 取消")
    if ($go -and $go.Trim().ToLower() -eq "n") { Write-Host "已取消"; exit 0 }
}

# ---------- runner ----------
$runner = Join-Path $OutRoot "_runner"
if (-not (Test-Path $runner)) { New-Item -ItemType Directory -Path $runner -Force | Out-Null }
Copy-Item -LiteralPath $srcExe -Destination (Join-Path $runner "fetchrel.exe") -Force
$rc = $cfg | ConvertTo-Json -Depth 20 | ConvertFrom-Json
foreach ($k in @($rc.system.resFiles.PSObject.Properties.Name)) { $rc.system.resFiles.$k = ($k -eq "res_versions_external") }
foreach ($k in @($rc.system.resLegacyFiles.PSObject.Properties.Name)) { $rc.system.resLegacyFiles.$k = $false }
$rc.config.branch = $jobs[0].Ver
$rc.config.verbose = $true
($rc | ConvertTo-Json -Depth 20) | Set-Content -LiteralPath (Join-Path $runner "config.json") -Encoding UTF8
$runnerExe = Join-Path $runner "fetchrel.exe"
$stdinFile = Join-Path $runner "stdin.empty"
if (-not (Test-Path $stdinFile)) { [System.IO.File]::WriteAllText($stdinFile, "") }

$script:doneBytes = 0L
$script:t0 = Get-Date
$script:stageLabel = ""
$script:stageBytes = 0L
$script:stageStart = 0L

function Size-Of([string]$p) {
    if (-not (Test-Path -LiteralPath $p)) { return 0L }
    $m = Get-ChildItem -LiteralPath $p -Recurse -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum
    if ($m.Sum) { return [long]$m.Sum }
    return 0L
}

$script:lastLen = 0
function Render([string]$text) {
    $w = 100
    try { $w = [Console]::WindowWidth - 2 } catch {}
    if ($w -lt 50) { $w = 50 }
    $t = $text -replace "[\r\n]", " "
    if ($t.Length -gt $w) { $t = $t.Substring(0, $w) }
    else { $t = $t.PadRight($w) }
    try { Write-Host ("`r" + $t) -NoNewline } catch {}
}

function Bar([int]$pct, [int]$width) {
    if ($pct -lt 0) { $pct = 0 }
    if ($pct -gt 100) { $pct = 100 }
    $fill = [int]($width * $pct / 100)
    return ("[" + ("#" * $fill) + ("-" * ($width - $fill)) + "]")
}

function Draw([long]$stageNow) {
    $done = $script:stageStart + $stageNow
    if ($done -gt $totalBytes) { $done = $totalBytes }
    $pctAll = 0
    if ($totalBytes -gt 0) { $pctAll = [int](100 * $done / $totalBytes) }
    $el = ((Get-Date) - $script:t0).TotalSeconds
    $sp = 0
    if ($el -gt 0) { $sp = $done / 1MB / $el }
    $eta = 0
    if ($sp -gt 0) { $eta = ($totalBytes - $done) / 1MB / $sp / 60 }
    $st = 0
    if ($script:stageBytes -gt 0) { $st = [int](100 * $stageNow / $script:stageBytes) }
    if ($st -gt 100) { $st = 100 }
    $line = "{0} {1} {2,3}% | {3,6:N2}/{4,6:N2} GB | {5,5:N1} MB/s | ETA {6,4:N0}m | all {7,3}%" -f $script:stageLabel, (Bar $st 22), $st, ($stageNow/1GB), ($script:stageBytes/1GB), $sp, $eta, $pctAll
    Render $line
}

function EndStage() {
    Render ""
    Write-Host ""
}

function Write-FilteredList([string]$verRoot, [string]$ver, [string]$client, [string]$rev, $entries) {
    $d = Join-Path $verRoot ("client_game_res\" + $ver + "\output_" + $rev + "\client\" + $client)
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    $lines = New-Object System.Collections.ArrayList
    foreach ($e in $entries) {
        $o = [ordered]@{ remoteName = $e.n; fileSize = $e.s }
        if ($e.m) { $o["md5"] = $e.m }
        if ($e.p) { $o["isPatch"] = $true }
        [void]$lines.Add(($o | ConvertTo-Json -Compress))
    }
    Set-Content -LiteralPath (Join-Path $d "res_versions_external") -Value $lines -Encoding UTF8
}

function Check-Files([string]$verRoot, [string]$ver, [string]$client, [string]$resRev, $entries) {
    $bad = New-Object System.Collections.ArrayList
    $root = Join-Path $verRoot ("client_game_res\" + $ver + "\output_" + $resRev + "\client\" + $client)
    $i = 0
    foreach ($e in $entries) {
        $i++
        $rel = (Resolve-Rel $e.n) -replace "/", "\"
        $f = Join-Path $root $rel
        $ok = $false
        if (Test-Path -LiteralPath $f) {
            $len = (Get-Item -LiteralPath $f).Length
            if ($e.s -le 0 -or $len -eq $e.s) { $ok = $true }
        }
        if (-not $ok) { [void]$bad.Add($e) }
        if ($i % 100 -eq 0) {
            $vp = [int](100 * $i / [Math]::Max(1, $entries.Count))
            Render ("verify {0}/{1} {2} {3,3}% | files {4}/{5} | bad {6}" -f $ver, $client, (Bar $vp 22), $vp, $i, $entries.Count, $bad.Count)
        }
    }
    Render ""
    Write-Host ""
    return $bad
}

function Run-Fetch([string]$verRoot, [string]$ver, [string]$client, [string]$rev, [string[]]$extra, [long]$expectBytes, [string]$label) {
    $script:stageLabel = $label
    $script:stageBytes = $expectBytes
    $logDir = Join-Path $OutRoot "_log"
    if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
    $log = Join-Path $logDir ((Get-Date -Format "yyyyMMdd_HHmmss") + "_" + $ver + "_" + $client + "_" + $rev + ".log")
    $argv = @("--branch", $ver, "--client", $client, "--out", $verRoot, "--url", $url, "res", $rev) + $extra
    $argLine = ($argv | ForEach-Object { if ($_ -match "\s") { (([char]34) + $_ + ([char]34)) } else { $_ } }) -join " "
    $p = Start-Process -FilePath $runnerExe -ArgumentList $argLine -WorkingDirectory $runner -NoNewWindow -PassThru -RedirectStandardOutput $log -RedirectStandardInput $stdinFile
    $stageDir = Join-Path $verRoot ("client_game_res\" + $ver + "\output_" + $rev)
    while (-not $p.HasExited) { Start-Sleep -Seconds 2; Draw (Size-Of $stageDir) }
    $p.WaitForExit()
    $end = Size-Of $stageDir
    Draw $end
    Write-Host ""
    $script:stageStart += $end
}

function Run-Design([string]$verRoot, [string]$ver, [string]$cmd, [string]$rev, [long]$expectBytes, [string]$label) {
    $script:stageLabel = $label
    $script:stageBytes = $expectBytes
    $logDir = Join-Path $OutRoot "_log"
    if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
    $log = Join-Path $logDir ((Get-Date -Format "yyyyMMdd_HHmmss") + "_" + $ver + "_" + $cmd + ".log")
    $argv = @("--branch", $ver, "--client", $clientList[0], "--out", $verRoot, "--url", $url, $cmd, $rev)
    $argLine = ($argv | ForEach-Object { if ($_ -match "\s") { (([char]34) + $_ + ([char]34)) } else { $_ } }) -join " "
    $p = Start-Process -FilePath $runnerExe -ArgumentList $argLine -WorkingDirectory $runner -NoNewWindow -PassThru -RedirectStandardOutput $log -RedirectStandardInput $stdinFile
    $dDir = Join-Path $verRoot "client_design_data"
    $before = Size-Of $dDir
    while (-not $p.HasExited) { Start-Sleep -Seconds 2; Draw ((Size-Of $dDir) - $before) }
    $p.WaitForExit()
    $got = (Size-Of $dDir) - $before
    if ($got -lt 0) { $got = 0 }
    Draw $got
    Write-Host ""
    $script:stageStart += $got
}

function Download-One([string[]]$cands, [string]$dest, [long]$expectSize) {
    $d = Split-Path -Parent $dest
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    $tmp = $dest + ".part"
    foreach ($u in $cands) {
        for ($a = 1; $a -le 3; $a++) {
            $have = 0L
            if (Test-Path -LiteralPath $tmp) { $have = (Get-Item -LiteralPath $tmp).Length }
            $fs = $null; $st = $null
            try {
                $req = New-Object System.Net.Http.HttpRequestMessage ([System.Net.Http.HttpMethod]::Get), $u
                if ($have -gt 0) { $req.Headers.Range = New-Object System.Net.Http.Headers.RangeHeaderValue $have, $null }
                $resp = $Http.SendAsync($req, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).Result
                if ($resp.StatusCode -eq [System.Net.HttpStatusCode]::NotFound) { break }
                if (-not $resp.IsSuccessStatusCode) { throw ("HTTP " + [int]$resp.StatusCode) }
                $append = ($have -gt 0 -and [int]$resp.StatusCode -eq 206)
                if (-not $append) { $have = 0 }
                $mode = [System.IO.FileMode]::Create
                if ($append) { $mode = [System.IO.FileMode]::Append }
                $fs = [System.IO.FileStream]::new($tmp, $mode, [System.IO.FileAccess]::Write)
                $st = $resp.Content.ReadAsStreamAsync().Result
                $buf = New-Object byte[] (1048576)
                while (($n = $st.Read($buf, 0, $buf.Length)) -gt 0) {
                    $fs.Write($buf, 0, $n)
                    $script:doneBytes += $n
                }
                $fs.Close(); $fs.Dispose(); $fs = $null
                $st.Close(); $st.Dispose(); $st = $null
                Move-Item -LiteralPath $tmp -Destination $dest -Force
                return $true
            } catch {
                if ($fs) { try { $fs.Close(); $fs.Dispose() } catch {} }
                if ($st) { try { $st.Close(); $st.Dispose() } catch {} }
                Start-Sleep -Seconds 2
            }
        }
    }
    return $false
}

function Repair-Res([string]$verRoot, [string]$ver, [string]$client, [string]$baseRev, [string]$resRev, $bad) {
    $root = Join-Path $verRoot ("client_game_res\" + $ver + "\output_" + $resRev + "\client\" + $client)
    $ok = 0
    foreach ($e in $bad) {
        $rel = (Resolve-Rel $e.n) -replace "/", "\"
        $dest = Join-Path $root $rel
        $c = @(
            ("$url/client_game_res/$ver/output_$baseRev/client/$client/" + (Resolve-Rel $e.n)),
            ("$url/client_game_res/$ver/output_$resRev/client/$client/" + (Resolve-Rel $e.n)),
            ("$AltUrl/client_game_res/$ver/output_$baseRev/client/$client/" + (Resolve-Rel $e.n)),
            ("$AltUrl/client_game_res/$ver/output_$resRev/client/$client/" + (Resolve-Rel $e.n))
        )
        if (Download-One $c $dest $e.s) { $ok++ }
    }
    return $ok
}

function Check-Design([string]$verRoot, [string]$ver, [string]$rev, [string]$sub, $entries) {
    $root = Join-Path $verRoot ("client_design_data\" + $ver + "\output_" + $rev + "\" + $sub + "\General\AssetBundles")
    $bad = New-Object System.Collections.ArrayList
    foreach ($e in $entries) {
        $f = Join-Path $root ($e.n -replace "/", "\")
        $ok = $false
        if (Test-Path -LiteralPath $f) { $len = (Get-Item -LiteralPath $f).Length; if ($e.s -le 0 -or $len -eq $e.s) { $ok = $true } }
        if (-not $ok) { [void]$bad.Add($e) }
    }
    return $bad
}

function Repair-Design([string]$verRoot, [string]$ver, [string]$rev, [string]$sub, $bad) {
    $root = Join-Path $verRoot ("client_design_data\" + $ver + "\output_" + $rev + "\" + $sub + "\General\AssetBundles")
    $ok = 0
    foreach ($e in $bad) {
        $dest = Join-Path $root ($e.n -replace "/", "\")
        $u = "$url/client_design_data/$ver/output_$rev/$sub/General/AssetBundles/" + $e.n
        if (Download-One @($u) $dest $e.s) { $ok++ }
    }
    return $ok
}

# ---------- 主流程 ----------
$report = New-Object System.Collections.ArrayList

foreach ($j in $jobs) {
    $verRoot = Join-Path $OutRoot $j.Ver
    if (-not (Test-Path $verRoot)) { New-Item -ItemType Directory -Path $verRoot -Force | Out-Null }
    $resClientDir = Join-Path $verRoot ("client_game_res\" + $j.Ver + "\output_" + $j.ResRev + "\client\" + $j.Client)
    $marker = Join-Path $resClientDir "_full_cn.done"
    Write-Host ""
    Write-Host ("===== {0} / {1} =====  基线 {2} 个 + 增量 {3} 个 = {4:N2} GB" -f $j.Ver, $j.Client, $j.BaseEnt.Count, $j.ResEnt.Count, ($j.Bytes/1GB)) -ForegroundColor Cyan
    $allEnt = New-Object System.Collections.ArrayList
    foreach ($e in $j.BaseEnt) { [void]$allEnt.Add($e) }
    foreach ($e in $j.ResEnt) { [void]$allEnt.Add($e) }

    if (Test-Path -LiteralPath $marker) {
        Write-Host "  已有完成标记，校验文件..." -ForegroundColor DarkGray
        $bad0 = @(Check-Files $verRoot $j.Ver $j.Client $j.ResRev $allEnt)
        if ($bad0.Count -eq 0) {
            Write-Host "  ✔ 已完整，跳过" -ForegroundColor Green
            [void]$report.Add([pscustomobject]@{ Ver = $j.Ver; Client = $j.Client; Status = "跳过(完整)"; Bad = 0 })
            $script:stageStart += $j.Bytes
            continue
        }
        Write-Host ("  ! 发现 {0} 个缺失/损坏，开始补全" -f $bad0.Count) -ForegroundColor Yellow
        [void](Repair-Res $verRoot $j.Ver $j.Client $j.BaseRev $j.ResRev $bad0)
        $bad0 = @(Check-Files $verRoot $j.Ver $j.Client $j.ResRev $allEnt)
        if ($bad0.Count -eq 0) {
            Write-Host "  ✔ 补全完成" -ForegroundColor Green
            [void]$report.Add([pscustomobject]@{ Ver = $j.Ver; Client = $j.Client; Status = "补全完成"; Bad = 0 })
            continue
        }
    }

    Write-FilteredList $verRoot $j.Ver $j.Client $j.BaseRev $j.BaseEnt
    if ($j.ResEnt.Count -gt 0 -and $j.BaseRev -ne $j.ResRev) { Write-FilteredList $verRoot $j.Ver $j.Client $j.ResRev $j.ResEnt }
    $baseBytes = (($j.BaseEnt | Measure-Object -Property s -Sum).Sum)
    $resBytes = (($j.ResEnt | Measure-Object -Property s -Sum).Sum)

    Run-Fetch $verRoot $j.Ver $j.Client $j.BaseRev @("--base") $baseBytes ("{0}/{1} 基线" -f $j.Ver, $j.Client)
    if ($j.ResEnt.Count -gt 0 -and $j.BaseRev -ne $j.ResRev) {
        Run-Fetch $verRoot $j.Ver $j.Client $j.ResRev @() $resBytes ("{0}/{1} 增量" -f $j.Ver, $j.Client)
    }
    if ($j.BaseRev -ne $j.ResRev) {
        $baseOut = Join-Path $verRoot ("client_game_res\" + $j.Ver + "\output_" + $j.BaseRev)
        $resOut = Join-Path $verRoot ("client_game_res\" + $j.Ver + "\output_" + $j.ResRev)
        $bDir = Join-Path $baseOut ("client\" + $j.Client)
        $dDir = Join-Path $resOut ("client\" + $j.Client)
        $n = 0
        if (Test-Path -LiteralPath $bDir) {
            Get-ChildItem -LiteralPath $bDir -Recurse -File | ForEach-Object {
                $rel = $_.FullName.Substring($bDir.Length).TrimStart("\")
                $tgt = Join-Path $dDir $rel
                if (-not (Test-Path -LiteralPath $tgt)) {
                    $pd = Split-Path -Parent $tgt
                    if (-not (Test-Path -LiteralPath $pd)) { New-Item -ItemType Directory -Path $pd -Force | Out-Null }
                    Copy-Item -LiteralPath $_.FullName -Destination $tgt -Force
                    $n++
                }
            }
            Remove-Item -LiteralPath $bDir -Recurse -Force
        }
        if ((Test-Path -LiteralPath $resOut) -eq $false) { New-Item -ItemType Directory -Path $resOut -Force | Out-Null }
        if (Test-Path -LiteralPath $baseOut) {
            $left = @(Get-ChildItem -LiteralPath $baseOut -Recurse -File -ErrorAction SilentlyContinue)
            $leftd = @(Get-ChildItem -LiteralPath $baseOut -Directory -ErrorAction SilentlyContinue)
            if ($left.Count -eq 0 -and $leftd.Count -eq 0) { Remove-Item -LiteralPath $baseOut -Recurse -Force }
        }
        Write-Host ("  合并 {0}/{1}：从基线补入 {2} 个文件" -f $j.Ver, $j.Client, $n) -ForegroundColor DarkGray
    }
    Write-Host "  校验文件..." -ForegroundColor DarkGray
    $bad = @(Check-Files $verRoot $j.Ver $j.Client $j.ResRev $allEnt)
    if ($bad.Count -gt 0) {
        Write-Host ("  ! {0} 个文件缺失/损坏，自动补全..." -f $bad.Count) -ForegroundColor Yellow
        [void](Repair-Res $verRoot $j.Ver $j.Client $j.BaseRev $j.ResRev $bad)
        $bad = @(Check-Files $verRoot $j.Ver $j.Client $j.ResRev $allEnt)
    }
    if ($bad.Count -eq 0) {
        if (-not (Test-Path -LiteralPath $resClientDir)) { New-Item -ItemType Directory -Path $resClientDir -Force | Out-Null }
        New-Item -ItemType File -Path $marker -Force | Out-Null
        Write-Host "  ✔ 完成且校验通过" -ForegroundColor Green
        [void]$report.Add([pscustomobject]@{ Ver = $j.Ver; Client = $j.Client; Status = "完成"; Bad = 0 })
    } else {
        Write-Host ("  ✘ 仍有 {0} 个文件未补齐（重跑本脚本会继续补）" -f $bad.Count) -ForegroundColor Red
        [void]$report.Add([pscustomobject]@{ Ver = $j.Ver; Client = $j.Client; Status = "未完成"; Bad = $bad.Count })
    }
}

# ---------- 设计数据 ----------
foreach ($ver in $list) {
    $e = $cfg.$ver
    if (-not $e) { continue }
    $verRoot = Join-Path $OutRoot $ver
    if (-not (Test-Path $verRoot)) { New-Item -ItemType Directory -Path $verRoot -Force | Out-Null }
    foreach ($pair in @(@("silence", [string]$e.silence, "client_silence"), @("data", [string]$e.data, "client"))) {
        $cmd = $pair[0]; $rev = $pair[1]; $sub = $pair[2]
        if (-not $rev) { continue }
        $dTxt = $txtMap["$url/client_design_data/$ver/output_$rev/$sub/General/AssetBundles/data_versions"]
        if (-not $dTxt) { Write-Host ("[!] " + $ver + " " + $cmd + " 清单取不到") -ForegroundColor Yellow; continue }
        $ent = @(Parse-List $dTxt)
        $db = (($ent | Measure-Object -Property s -Sum).Sum)
        Write-Host ("== {0} {1} （{2} 个 / {3:N2} GB）" -f $ver, $cmd, $ent.Count, ($db/1GB)) -ForegroundColor Cyan
        $bad = @(Check-Design $verRoot $ver $rev $sub $ent)
        if ($bad.Count -eq 0) { Write-Host "  ✔ 已完整" -ForegroundColor Green }
        else {
            Write-Host ("  缺失 {0} 个，下载中..." -f $bad.Count) -ForegroundColor DarkGray
            Run-Design $verRoot $ver $cmd $rev $db ("{0} {1}" -f $ver, $cmd)
            $bad = @(Check-Design $verRoot $ver $rev $sub $ent)
            if ($bad.Count -gt 0) { [void](Repair-Design $verRoot $ver $rev $sub $bad); $bad = @(Check-Design $verRoot $ver $rev $sub $ent) }
            if ($bad.Count -eq 0) { Write-Host "  ✔ 完成且校验通过" -ForegroundColor Green } else { Write-Host ("  ✘ 仍缺 " + $bad.Count + " 个") -ForegroundColor Red }
        }
    }
}

Render ""
Write-Host ""
# 清理空的基线 revision 目录
foreach ($ver in $list) {
    $vd = Join-Path $OutRoot $ver
    if (-not (Test-Path $vd)) { continue }
    $e = $cfg.$ver
    if (-not $e) { continue }
    $cg = Join-Path $vd "client_game_res"
    if (-not (Test-Path $cg)) { continue }
    Get-ChildItem -LiteralPath $cg -Directory | ForEach-Object {
        $branchDir = $_.FullName
        Get-ChildItem -LiteralPath $branchDir -Directory | Where-Object { $_.Name.StartsWith("output_") } | ForEach-Object {
            if ($_.Name -ne ("output_" + $e.res)) {
                $files = @(Get-ChildItem -LiteralPath $_.FullName -Recurse -File -ErrorAction SilentlyContinue)
                if ($files.Count -eq 0) { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }
}

Write-Host "========== 汇总 ==========" -ForegroundColor Cyan
$report | ForEach-Object { Write-Host ("  {0,-10} {1,-10} {2}  问题 {3}" -f $_.Ver, $_.Client, $_.Status, $_.Bad) }
$tb = 0L
foreach ($ver in $list) { $tb += (Size-Of (Join-Path $OutRoot $ver)) }
Write-Host ("实际占用: {0:N2} GB | 目录: {1}" -f ($tb/1GB), $OutRoot) -ForegroundColor Green
Write-Host ("日志: " + (Join-Path $OutRoot "_log"))
