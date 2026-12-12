# Copyright (c) 2026 Kapybawara. Toate drepturile rezervate.
# BLOW Site - server local pentru site, panou si licente.
# Porneste din start.bat. Nu trebuie instalat nimic (foloseste PowerShell din Windows).

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$Www = Join-Path $Root 'www'
$Data = Join-Path $Root 'data'
$Utf8 = New-Object System.Text.UTF8Encoding $false
if (-not (Test-Path $Data)) { New-Item -ItemType Directory -Path $Data | Out-Null }

$Port = 8080
$cfgPath = Join-Path $Root 'config.json'
if (Test-Path $cfgPath) {
    try {
        $cfg = [IO.File]::ReadAllText($cfgPath, $Utf8) | ConvertFrom-Json
        if ($cfg.port) { $Port = [int]$cfg.port }
    } catch { Write-Host '[BLOW] config.json invalid, folosesc portul 8080.' -ForegroundColor Yellow }
}

$DbPath = Join-Path $Data 'db.json'
$ServersPath = Join-Path $Data 'servers.json'

function Read-Text([string]$path) {
    if (Test-Path $path) { return [IO.File]::ReadAllText($path, $Utf8) }
    return $null
}
function Write-Text([string]$path, [string]$text) {
    $tmp = $path + '.tmp'
    [IO.File]::WriteAllText($tmp, $text, $Utf8)
    Move-Item -Path $tmp -Destination $path -Force
}
function NowMs { return [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() }
function NowSec { return [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() }
function ToJson($value) { return (ConvertTo-Json -InputObject $value -Depth 12 -Compress) }

# Serverele FiveM care raporteaza (cheie licenta -> ultimul raport)
$Servers = @{}
$savedServers = Read-Text $ServersPath
if ($savedServers) {
    try {
        $obj = $savedServers | ConvertFrom-Json
        foreach ($p in $obj.PSObject.Properties) { $Servers[$p.Name] = $p.Value }
    } catch {}
}

$Mime = @{
    '.html' = 'text/html; charset=utf-8'; '.js' = 'application/javascript; charset=utf-8'
    '.css' = 'text/css; charset=utf-8'; '.svg' = 'image/svg+xml'; '.png' = 'image/png'
    '.jpg' = 'image/jpeg'; '.webp' = 'image/webp'; '.json' = 'application/json; charset=utf-8'
    '.ico' = 'image/x-icon'; '.webm' = 'video/webm'; '.mp4' = 'video/mp4'
}

function Send($ctx, [int]$code, [string]$type, [byte[]]$bytes) {
    $res = $ctx.Response
    $res.StatusCode = $code
    $res.ContentType = $type
    $res.Headers['Access-Control-Allow-Origin'] = '*'
    $res.Headers['Access-Control-Allow-Headers'] = 'Content-Type'
    $res.Headers['Access-Control-Allow-Methods'] = 'GET, POST, OPTIONS'
    $res.Headers['Cache-Control'] = 'no-store'
    $res.ContentLength64 = $bytes.Length
    if ($bytes.Length -gt 0) { $res.OutputStream.Write($bytes, 0, $bytes.Length) }
    $res.OutputStream.Close()
}
function SendJson($ctx, [int]$code, [string]$json) {
    Send $ctx $code 'application/json; charset=utf-8' $Utf8.GetBytes($json)
}
function ReadBody($ctx) {
    $reader = New-Object IO.StreamReader($ctx.Request.InputStream, $Utf8)
    $text = $reader.ReadToEnd()
    $reader.Close()
    return $text
}

function Get-Db {
    $raw = Read-Text $DbPath
    if (-not $raw) { return $null }
    try { return ($raw | ConvertFrom-Json) } catch { return $null }
}

# Cauta o licenta dupa cheie in baza de date a panoului.
$SigPrefix = 'kapyac1'
$KeyPath = Join-Path $Root 'private_key.xml'
$script:Signer = $null

function Load-Signer {
    if (-not (Test-Path $KeyPath)) {
        Write-Host '[BLOW] LIPSESTE private_key.xml. Licentele NU pot fi semnate si serverele vor fi respinse.' -ForegroundColor Red
        return
    }
    $xmlText = [IO.File]::ReadAllText($KeyPath, $Utf8)
    try {
        $csp = New-Object System.Security.Cryptography.CspParameters 24
        $r = New-Object System.Security.Cryptography.RSACryptoServiceProvider $csp
        $r.PersistKeyInCsp = $false
        $r.FromXmlString($xmlText)
        [void]$r.SignData([byte[]](1,2,3), [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $script:Signer = $r
    } catch {
        $x = [xml]$xmlText; $kv = $x.RSAKeyValue
        $pm = New-Object System.Security.Cryptography.RSAParameters
        $pm.Modulus  = [Convert]::FromBase64String($kv.Modulus)
        $pm.Exponent = [Convert]::FromBase64String($kv.Exponent)
        $pm.D  = [Convert]::FromBase64String($kv.D)
        $pm.P  = [Convert]::FromBase64String($kv.P)
        $pm.Q  = [Convert]::FromBase64String($kv.Q)
        $pm.DP = [Convert]::FromBase64String($kv.DP)
        $pm.DQ = [Convert]::FromBase64String($kv.DQ)
        $pm.InverseQ = [Convert]::FromBase64String($kv.InverseQ)
        $rc = New-Object System.Security.Cryptography.RSACng
        $rc.ImportParameters($pm)
        $script:Signer = $rc
    }
}

function Sign-Text([string]$text) {
    if (-not $script:Signer) { return '' }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($text)
    $sig = $script:Signer.SignData($bytes, [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
    return [Convert]::ToBase64String($sig)
}

Load-Signer

function Save-Db($db) {
    Write-Text $DbPath (ConvertTo-Json -InputObject $db -Depth 40 -Compress)
}

function Format-Date([int64]$ms) {
    return [DateTimeOffset]::FromUnixTimeMilliseconds($ms).LocalDateTime.ToString('dd MMM yyyy', [Globalization.CultureInfo]::InvariantCulture)
}

function Check-License([string]$key, [string]$hostName = '') {
    $result = @{ valid = $false; reason = 'Cheie inexistenta.' }
    if (-not $key -or $key -notmatch '^BLOW-[A-Z0-9]{4}-[A-Z0-9]{4}-[A-Z0-9]{4}$') {
        $result.reason = 'Format cheie invalid.'
        return $result
    }
    $db = Get-Db
    if (-not $db -or -not $db.users) { return $result }
    foreach ($u in $db.users.PSObject.Properties) {
        $acc = $u.Value
        foreach ($lic in @($acc.licenses)) {
            if ($lic -and $lic.key -eq $key) {
                $result.owner = $u.Name
                $result.plan = $lic.plan
                $result.server = $lic.server
                $result.expires = $lic.expires
                if ($acc.banned) { $result.reason = 'Contul proprietarului este banat.'; return $result }
                if (-not $lic.active) { $result.reason = 'Licenta este dezactivata.'; return $result }
                if ($lic.expTs -and [int64]$lic.expTs -lt (NowMs)) { $result.reason = 'Licenta a expirat.'; return $result }
                $result.valid = $true
                $result.reason = 'OK'
                return $result
            }
        }
    }
    # Cheile din Key generator merg direct in config.lua, fara Redeem.
    # Zilele se numara de la prima pornire a serverului cu cheia respectiva.
    foreach ($k in @($db.keys)) {
        if ($k -and $k.key -eq $key) {
            $result.plan = $k.plan
            $result.owner = 'generator'
            if (-not $k.active) { $result.reason = 'Cheia este dezactivata.'; return $result }
            $now = NowMs
            if (-not $k.activatedTs) {
                if (-not $hostName) { $result.reason = 'Cheia nu a fost inca pornita pe un server.'; return $result }
                $k | Add-Member -NotePropertyName activatedTs -NotePropertyValue $now -Force
                $k | Add-Member -NotePropertyName claimedBy -NotePropertyValue ('FiveM: ' + $hostName) -Force
                Save-Db $db
                Write-Host ("[BLOW] Cheie generata activata pe serverul {0}: {1}" -f $hostName, $key) -ForegroundColor Cyan
            }
            $days = 30
            if ($k.days) { $days = [int64]$k.days }
            $expires = [int64]$k.activatedTs + $days * 86400000
            $result.expires = Format-Date $expires
            $result.server = $k.claimedBy
            if ($expires -lt $now) { $result.reason = 'Licenta a expirat.'; return $result }
            $result.valid = $true
            $result.reason = 'OK'
            return $result
        }
    }
    return $result
}

function Fresh-Servers {
    $limit = (NowSec) - 180
    $list = @()
    foreach ($key in @($Servers.Keys)) {
        $s = $Servers[$key]
        if ($s -and [int64]$s.ts -ge $limit) { $list += $s }
    }
    return ,$list
}

function Handle-Api($ctx, [string]$path, [string]$method) {
    if ($path -eq '/api/db') {
        if ($method -eq 'GET') {
            $raw = Read-Text $DbPath
            if (-not $raw) { $raw = 'null' }
            return SendJson $ctx 200 $raw
        }
        if ($method -eq 'POST') {
            $body = ReadBody $ctx
            if ($body.Length -gt 5242880) { return SendJson $ctx 413 '{"error":"prea mare"}' }
            try { $parsed = $body | ConvertFrom-Json } catch { return SendJson $ctx 400 '{"error":"json invalid"}' }
            if (-not $parsed -or -not $parsed.users) { return SendJson $ctx 400 '{"error":"format invalid"}' }
            Write-Text $DbPath $body
            return SendJson $ctx 200 '{"ok":true}'
        }
    }

    if ($path -eq '/api/license') {
        $key = $ctx.Request.QueryString['key']
        if ($key) { $key = $key.Trim().ToUpper() }
        $hostName = $ctx.Request.QueryString['host']
        if (-not $hostName) { $hostName = 'server FiveM' }
        $check = Check-License $key $hostName
        $nonce = $ctx.Request.QueryString['nonce']
        if (-not $nonce) { $nonce = '' }
        $validFlag = '0'; if ($check.valid) { $validFlag = '1' }
        $exp = ''; if ($check.expires) { $exp = [string]$check.expires }
        $canonical = ($SigPrefix + '|' + $key + '|' + $validFlag + '|' + $exp + '|' + $nonce)
        $check.nonce = $nonce
        $check.sig = Sign-Text $canonical
        if ($check.valid) {
            Write-Host ("[BLOW] Licenta OK: {0} ({1}) - {2}" -f $key, $check.plan, $hostName) -ForegroundColor Green
        } else {
            Write-Host ("[BLOW] Licenta refuzata: {0} - {1}" -f $key, $check.reason) -ForegroundColor Yellow
        }
        return SendJson $ctx 200 (ToJson $check)
    }

    if ($path -eq '/api/report' -and $method -eq 'POST') {
        try { $report = (ReadBody $ctx) | ConvertFrom-Json } catch { return SendJson $ctx 400 '{"error":"json invalid"}' }
        $key = [string]$report.key
        $check = Check-License $key.ToUpper()
        if (-not $check.valid) { return SendJson $ctx 403 (ToJson @{ ok = $false; reason = $check.reason }) }
        $report | Add-Member -NotePropertyName ts -NotePropertyValue (NowSec) -Force
        $report | Add-Member -NotePropertyName owner -NotePropertyValue $check.owner -Force
        $report.PSObject.Properties.Remove('key')
        $Servers[$key.ToUpper()] = $report
        Write-Text $ServersPath (ToJson $Servers)
        return SendJson $ctx 200 '{"ok":true}'
    }

    if ($path -eq '/api/stats') {
        $fresh = Fresh-Servers
        $sum = @{ online = 0; maxPlayers = 0; monitored = 0; bans = 0; detections24h = 0; detectionsTotal = 0; modulesActive = 0; modulesTotal = 0; uptime = 0; servers = $fresh.Count }
        foreach ($s in $fresh) {
            foreach ($f in @('online', 'maxPlayers', 'monitored', 'bans', 'detections24h', 'detectionsTotal', 'modulesActive', 'modulesTotal')) {
                if ($s.$f) { $sum[$f] += [int64]$s.$f }
            }
            if ($s.uptime -and [int64]$s.uptime -gt $sum.uptime) { $sum.uptime = [int64]$s.uptime }
        }
        return SendJson $ctx 200 (ToJson $sum)
    }

    if ($path -eq '/api/bans' -or $path -eq '/api/detections') {
        $field = if ($path -eq '/api/bans') { 'recentBans' } else { 'recentDetections' }
        $sortBy = if ($path -eq '/api/bans') { 'created' } else { 'ts' }
        $all = @()
        foreach ($s in (Fresh-Servers)) { foreach ($x in @($s.$field)) { if ($x -and $x.name) { $all += $x } } }
        $all = @($all | Sort-Object -Property { [int64]$_.$sortBy } -Descending | Select-Object -First 50)
        return SendJson $ctx 200 (ToJson $all)
    }

    if ($path -eq '/api/servers') {
        return SendJson $ctx 200 (ToJson @(Fresh-Servers))
    }

    return SendJson $ctx 404 '{"error":"Nu exista"}'
}

function Handle-File($ctx, [string]$path) {
    if ($path -eq '/' -or $path -eq '/index.html') { $path = '/index.html' }
    elseif ($path -eq '/panel' -or $path -eq '/panel/') { $path = '/panel.html' }
    if ($path.Contains('..')) { return SendJson $ctx 400 '{"error":"cale invalida"}' }
    $file = Join-Path $Www ($path.TrimStart('/').Replace('/', '\'))
    if (-not (Test-Path $file -PathType Leaf)) {
        return Send $ctx 404 'text/plain; charset=utf-8' $Utf8.GetBytes('404 - pagina nu exista')
    }
    $ext = [IO.Path]::GetExtension($file).ToLower()
    $type = $Mime[$ext]
    if (-not $type) { $type = 'application/octet-stream' }
    Send $ctx 200 $type ([IO.File]::ReadAllBytes($file))
}

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://localhost:$Port/")
try {
    $listener.Start()
} catch {
    Write-Host "[BLOW] Portul $Port este ocupat sau blocat. Schimba portul in config.json." -ForegroundColor Red
    Read-Host 'Apasa Enter ca sa inchizi'
    exit 1
}

Write-Host ''
Write-Host '  BLOW ANTICHEAT - SITE' -ForegroundColor Cyan
Write-Host "  Site:      http://localhost:$Port/"
Write-Host "  Panou:     http://localhost:$Port/panel"
Write-Host "  Licente:   http://localhost:$Port/api/license?key=BLOW-XXXX-XXXX-XXXX"
Write-Host '  Datele se salveaza in folderul data\. Inchide fereastra ca sa opresti site-ul.'
Write-Host ''
Start-Process "http://localhost:$Port/"

while ($listener.IsListening) {
    $ctx = $null
    try {
        $ctx = $listener.GetContext()
        $method = $ctx.Request.HttpMethod
        $path = $ctx.Request.Url.AbsolutePath
        if ($method -eq 'OPTIONS') { Send $ctx 204 'text/plain' ([byte[]]@()); continue }
        if ($path.StartsWith('/api/')) { Handle-Api $ctx $path $method } else { Handle-File $ctx $path }
    } catch {
        Write-Host ("[BLOW] Eroare: {0}" -f $_.Exception.Message) -ForegroundColor Red
        try { if ($ctx) { SendJson $ctx 500 '{"error":"eroare server"}' } } catch {}
    }
}
