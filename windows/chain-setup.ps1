# DeskPod Secure Chained-Proxy Setup Dialog (Windows PowerShell 5.1+)
# Passwords and VPS URIs are entered locally in masked fields and written ONLY
# to local git-ignored files (.env and proxy/sing-box.json). Never logged.
# License: MIT

[CmdletBinding()]
param(
    [switch]$SelfTest
)

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir   = Split-Path -Parent $ScriptDir
$EnvFile   = Join-Path $RootDir ".env"
$SbFile    = Join-Path $RootDir "proxy\sing-box.json"
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Write-TextLf([string]$Path, [string]$Content) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $normalized = $Content -replace "`r`n", "`n"
    [System.IO.File]::WriteAllText($Path, $normalized, $Utf8NoBom)
}

function Test-PortListening([int]$Port) {
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $iar = $client.BeginConnect("127.0.0.1", $Port, $null, $null)
        if ($iar.AsyncWaitHandle.WaitOne(150, $false) -and $client.Connected) {
            $client.EndConnect($iar)
            return $true
        }
    } catch {} finally { $client.Close() }
    return $false
}

function Detect-LocalProxyPort {
    foreach ($p in @(7897, 7890, 10808, 10809, 2080, 1080)) {
        if (Test-PortListening $p) { return $p }
    }
    return 0
}

function Pick-FreeDesktopPort {
    foreach ($p in @(3000, 3001, 3002, 3003, 3004, 3005)) {
        if (-not (Test-PortListening $p)) { return $p }
    }
    return 3001
}

function New-RandomHostname {
    $prefixes = @("ws", "pc", "nb", "dev", "box", "work")
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $bytes = New-Object byte[] 5
    $rng.GetBytes($bytes)
    $rng.Dispose()
    $prefix = $prefixes[$bytes[0] % $prefixes.Length]
    $hex = ($bytes[1..4] | ForEach-Object { $_.ToString("x2") }) -join ""
    return "$prefix-$hex"
}

function Test-IsIpOrLocal([string]$HostName) {
    if ($HostName -eq "host.docker.internal" -or $HostName -eq "localhost") { return $true }
    $ipObj = $null
    return [System.Net.IPAddress]::TryParse($HostName, [ref]$ipObj)
}

function Decode-Base64Flexible([string]$Text) {
    $s = $Text.Trim().Replace('-', '+').Replace('_', '/')
    $mod = $s.Length % 4
    if ($mod -eq 2) { $s += "==" }
    elseif ($mod -eq 3) { $s += "=" }
    return [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($s))
}

function Parse-QueryString([string]$Query) {
    $map = @{}
    if ([string]::IsNullOrWhiteSpace($Query)) { return $map }
    $q = $Query.TrimStart('?')
    foreach ($pair in $q.Split('&')) {
        if ([string]::IsNullOrEmpty($pair)) { continue }
        $idx = $pair.IndexOf('=')
        if ($idx -lt 0) {
            $k = [Uri]::UnescapeDataString($pair)
            $map[$k] = ""
        } else {
            $k = [Uri]::UnescapeDataString($pair.Substring(0, $idx))
            $v = [Uri]::UnescapeDataString($pair.Substring($idx + 1))
            $map[$k] = $v
        }
    }
    return $map
}

function Parse-VpsUriToOutbound([string]$RawUri, [string]$Tag = "transit") {
    $uriStr = $RawUri.Trim()
    if ([string]::IsNullOrWhiteSpace($uriStr)) {
        throw "VPS node URI cannot be empty."
    }

    if ($uriStr -match '^vless://') {
        $u = [Uri]$uriStr
        $uuid = [Uri]::UnescapeDataString($u.UserInfo)
        if ([string]::IsNullOrWhiteSpace($uuid)) { throw "VLESS URI missing UUID." }
        $srv  = $u.Host
        $port = if ($u.Port -gt 0) { $u.Port } else { 443 }
        $q    = Parse-QueryString $u.Query

        $out = [ordered]@{
            type        = "vless"
            tag         = $Tag
            server      = $srv
            server_port = $port
            uuid        = $uuid
        }
        if ($q["flow"]) { $out["flow"] = $q["flow"] }

        $sec = if ($q["security"]) { $q["security"].ToLowerInvariant() } else { "none" }
        if ($sec -eq "tls" -or $sec -eq "reality") {
            $tls = [ordered]@{ enabled = $true }
            $sni = if ($q["sni"]) { $q["sni"] } elseif ($q["servername"]) { $q["servername"] } else { $srv }
            $tls["server_name"] = $sni
            if ($q["fp"]) {
                $tls["utls"] = [ordered]@{ enabled = $true; fingerprint = $q["fp"] }
            }
            if ($q["alpn"]) {
                $tls["alpn"] = @($q["alpn"].Split(',') | Where-Object { $_ })
            }
            if ($sec -eq "reality") {
                if (-not $q["pbk"]) { throw "VLESS Reality URI missing public key (pbk)." }
                $reality = [ordered]@{
                    enabled    = $true
                    public_key = $q["pbk"]
                }
                if ($q["sid"]) { $reality["short_id"] = $q["sid"] }
                $tls["reality"] = $reality
                if (-not $tls.Contains("utls")) {
                    $tls["utls"] = [ordered]@{ enabled = $true; fingerprint = "chrome" }
                }
            }
            $out["tls"] = $tls
        }

        $netType = if ($q["type"]) { $q["type"].ToLowerInvariant() } else { "tcp" }
        if ($netType -eq "ws") {
            $tr = [ordered]@{ type = "ws" }
            if ($q["path"]) { $tr["path"] = $q["path"] }
            if ($q["host"]) { $tr["headers"] = [ordered]@{ Host = $q["host"] } }
            $out["transport"] = $tr
        } elseif ($netType -eq "grpc") {
            $tr = [ordered]@{ type = "grpc" }
            if ($q["serviceName"]) { $tr["service_name"] = $q["serviceName"] }
            $out["transport"] = $tr
        } elseif ($netType -eq "httpupgrade") {
            $tr = [ordered]@{ type = "httpupgrade" }
            if ($q["path"]) { $tr["path"] = $q["path"] }
            if ($q["host"]) { $tr["host"] = $q["host"] }
            $out["transport"] = $tr
        }
        return $out
    }

    if ($uriStr -match '^trojan://') {
        $u = [Uri]$uriStr
        $pwd = [Uri]::UnescapeDataString($u.UserInfo)
        if ([string]::IsNullOrWhiteSpace($pwd)) { throw "Trojan URI missing password." }
        $srv  = $u.Host
        $port = if ($u.Port -gt 0) { $u.Port } else { 443 }
        $q    = Parse-QueryString $u.Query

        $sni = if ($q["sni"]) { $q["sni"] } elseif ($q["peer"]) { $q["peer"] } else { $srv }
        $tls = [ordered]@{ enabled = $true; server_name = $sni }
        if ($q["fp"]) { $tls["utls"] = [ordered]@{ enabled = $true; fingerprint = $q["fp"] } }

        $out = [ordered]@{
            type        = "trojan"
            tag         = $Tag
            server      = $srv
            server_port = $port
            password    = $pwd
            tls         = $tls
        }
        $netType = if ($q["type"]) { $q["type"].ToLowerInvariant() } else { "tcp" }
        if ($netType -eq "ws") {
            $tr = [ordered]@{ type = "ws" }
            if ($q["path"]) { $tr["path"] = $q["path"] }
            if ($q["host"]) { $tr["headers"] = [ordered]@{ Host = $q["host"] } }
            $out["transport"] = $tr
        } elseif ($netType -eq "grpc") {
            $tr = [ordered]@{ type = "grpc" }
            if ($q["serviceName"]) { $tr["service_name"] = $q["serviceName"] }
            $out["transport"] = $tr
        }
        return $out
    }

    if ($uriStr -match '^ss://') {
        $body = $uriStr.Substring(5)
        $hashIdx = $body.IndexOf('#')
        if ($hashIdx -ge 0) { $body = $body.Substring(0, $hashIdx) }
        $qIdx = $body.IndexOf('?')
        if ($qIdx -ge 0) { $body = $body.Substring(0, $qIdx) }

        $method = ""; $pwd = ""; $srv = ""; $port = 0
        if ($body.Contains('@')) {
            $atIdx = $body.LastIndexOf('@')
            $userPart = $body.Substring(0, $atIdx)
            $hostPart = $body.Substring($atIdx + 1)
            $decoded = if ($userPart.Contains(':')) { [Uri]::UnescapeDataString($userPart) } else { Decode-Base64Flexible $userPart }
            $colonIdx = $decoded.IndexOf(':')
            if ($colonIdx -lt 0) { throw "Invalid Shadowsocks userinfo." }
            $method = $decoded.Substring(0, $colonIdx)
            $pwd    = $decoded.Substring($colonIdx + 1)
            $uTmp   = [Uri]("http://" + $hostPart)
            $srv    = $uTmp.Host
            $port   = $uTmp.Port
        } else {
            $decoded = Decode-Base64Flexible $body
            $atIdx = $decoded.LastIndexOf('@')
            if ($atIdx -lt 0) { throw "Invalid legacy Shadowsocks URI." }
            $cred = $decoded.Substring(0, $atIdx)
            $hostPart = $decoded.Substring($atIdx + 1)
            $colonIdx = $cred.IndexOf(':')
            $method = $cred.Substring(0, $colonIdx)
            $pwd    = $cred.Substring($colonIdx + 1)
            $uTmp   = [Uri]("http://" + $hostPart)
            $srv    = $uTmp.Host
            $port   = $uTmp.Port
        }
        return [ordered]@{
            type        = "shadowsocks"
            tag         = $Tag
            server      = $srv
            server_port = [int]$port
            method      = $method
            password    = $pwd
        }
    }

    if ($uriStr -match '^socks5?://') {
        $u = [Uri]$uriStr
        $out = [ordered]@{
            type        = "socks"
            tag         = $Tag
            server      = $u.Host
            server_port = if ($u.Port -gt 0) { $u.Port } else { 1080 }
            version     = "5"
        }
        if ($u.UserInfo) {
            $c = $u.UserInfo.IndexOf(':')
            if ($c -ge 0) {
                $out["username"] = [Uri]::UnescapeDataString($u.UserInfo.Substring(0, $c))
                $out["password"] = [Uri]::UnescapeDataString($u.UserInfo.Substring($c + 1))
            } else {
                $out["username"] = [Uri]::UnescapeDataString($u.UserInfo)
            }
        }
        return $out
    }

    throw "Unsupported URI scheme. Supported: vless://, trojan://, ss://, socks5://"
}

function Build-ChainSingboxJson {
    param(
        [hashtable]$LandingOutbound,
        [hashtable]$TransitOutbound = $null
    )

    $outbounds = New-Object System.Collections.ArrayList
    $needBootstrap = $false

    if ($null -ne $TransitOutbound) {
        $LandingOutbound["detour"] = "transit"
        [void]$outbounds.Add($LandingOutbound)
        [void]$outbounds.Add($TransitOutbound)
        if (-not (Test-IsIpOrLocal ([string]$TransitOutbound["server"]))) { $needBootstrap = $true }
        if (-not (Test-IsIpOrLocal ([string]$LandingOutbound["server"]))) { $needBootstrap = $true }
    } else {
        [void]$outbounds.Add($LandingOutbound)
        if (-not (Test-IsIpOrLocal ([string]$LandingOutbound["server"]))) { $needBootstrap = $true }
    }

    $dnsServers = New-Object System.Collections.ArrayList
    [void]$dnsServers.Add([ordered]@{
        tag  = "dns-hosts"
        type = "hosts"
        path = @("/etc/hosts")
    })
    [void]$dnsServers.Add([ordered]@{
        tag         = "dns-remote"
        type        = "https"
        server      = "1.1.1.1"
        server_port = 443
        path        = "/dns-query"
        detour      = "proxy"
        tls         = [ordered]@{
            enabled     = $true
            server_name = "cloudflare-dns.com"
        }
    })
    $defaultResolver = "dns-hosts"
    if ($needBootstrap) {
        [void]$dnsServers.Add([ordered]@{
            tag         = "dns-bootstrap"
            type        = "udp"
            server      = "1.1.1.1"
            server_port = 53
        })
        $defaultResolver = "dns-bootstrap"
    }

    $rules = New-Object System.Collections.ArrayList
    [void]$rules.Add([ordered]@{ action = "sniff" })
    [void]$rules.Add([ordered]@{ protocol = "dns"; action = "hijack-dns" })
    [void]$rules.Add([ordered]@{ protocol = "quic"; action = "reject" })
    [void]$rules.Add([ordered]@{ ip_is_private = $true; action = "reject" })

    $cfg = [ordered]@{
        log = [ordered]@{
            level     = "warn"
            timestamp = $true
        }
        dns = [ordered]@{
            servers           = $dnsServers
            rules             = @(
                [ordered]@{
                    domain = @("host.docker.internal")
                    server = "dns-hosts"
                }
            )
            final             = "dns-remote"
            strategy          = "ipv4_only"
        }
        inbounds = @(
            [ordered]@{
                type                  = "tun"
                tag                   = "tun-in"
                interface_name        = "tun0"
                address               = @("198.18.0.1/30", "fdfe:dcba:9876::1/126")
                mtu                   = 1500
                auto_route            = $true
                strict_route          = $true
                stack                 = "gvisor"
                route_exclude_address = @("127.0.0.0/8", "172.16.0.0/12", "::1/128")
            }
        )
        outbounds = $outbounds
        route = [ordered]@{
            auto_detect_interface   = $true
            default_domain_resolver = $defaultResolver
            rules                   = $rules
            final                   = "proxy"
        }
    }

    return ($cfg | ConvertTo-Json -Depth 12) + "`n"
}

if ($SelfTest) {
    $vless = Parse-VpsUriToOutbound "vless://11111111-2222-3333-4444-555555555555@1.2.3.4:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=www.microsoft.com&fp=chrome&pbk=TESTPUBKEY&sid=abcd1234&type=tcp#vps1"
    if ($vless.type -ne "vless" -or $vless.tls.reality.public_key -ne "TESTPUBKEY") { throw "VLESS test failed" }
    $ssCred = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("aes-256-gcm:mysecret"))
    $ss = Parse-VpsUriToOutbound ("ss://" + $ssCred + "@5.6.7.8:8388#ss1")
    if ($ss.type -ne "shadowsocks" -or $ss.method -ne "aes-256-gcm" -or $ss.password -ne "mysecret") { throw "SS test failed" }
    $tr = Parse-VpsUriToOutbound "trojan://pass123@vps.example.com:443?sni=vps.example.com&type=ws&path=%2Fws#tr1"
    if ($tr.type -ne "trojan" -or $tr.transport.path -ne "/ws") { throw "Trojan test failed" }
    $landing = [ordered]@{ type = "socks"; tag = "proxy"; server = "9.9.9.9"; server_port = 1080; version = "5"; username = "u"; password = "p" }
    $j = Build-ChainSingboxJson -LandingOutbound $landing -TransitOutbound $vless
    $parsed = $j | ConvertFrom-Json
    if ($parsed.outbounds.Count -ne 2 -or $parsed.outbounds[0].detour -ne "transit") { throw "Chain JSON test failed" }
    Write-Output "SELF-TEST PASSED (VLESS Reality, Shadowsocks, Trojan, Chain JSON)"
    exit 0
}

# ==============================================================================
# Native Windows Forms Secure Input GUI
# ==============================================================================
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$detectedProxy = Detect-LocalProxyPort
$suggestedPort = Pick-FreeDesktopPort

$form = New-Object System.Windows.Forms.Form
$form.Text = "DeskPod Secure Chained-Proxy Setup (Local Only)"
$form.Size = New-Object System.Drawing.Size(560, 620)
$form.StartPosition = "CenterScreen"
$form.FormBorderStyle = "FixedDialog"
$form.MaximizeBox = $false
$form.Font = New-Object System.Drawing.Font("Segoe UI", 9.5)

$lblBanner = New-Object System.Windows.Forms.Label
$lblBanner.Text = "All passwords/URIs stay ONLY on your PC (.env & proxy/sing-box.json, git-ignored)."
$lblBanner.ForeColor = [System.Drawing.Color]::FromArgb(21, 128, 61)
$lblBanner.Location = New-Object System.Drawing.Point(18, 12)
$lblBanner.Size = New-Object System.Drawing.Size(515, 22)
$form.Controls.Add($lblBanner)

# --- Group 1: Second Hop (Landing SOCKS5 IP) ---
$grpLanding = New-Object System.Windows.Forms.GroupBox
$grpLanding.Text = "Step 1: Landing SOCKS5 IP (Final Exit IP)"
$grpLanding.Location = New-Object System.Drawing.Point(16, 42)
$grpLanding.Size = New-Object System.Drawing.Size(512, 148)
$form.Controls.Add($grpLanding)

function Add-Row($Parent, [string]$LabelText, [int]$Y, [string]$DefaultVal = "", [bool]$IsPassword = $false) {
    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = $LabelText
    $lbl.Location = New-Object System.Drawing.Point(14, ($Y + 3))
    $lbl.Size = New-Object System.Drawing.Size(145, 22)
    $Parent.Controls.Add($lbl)

    $tb = New-Object System.Windows.Forms.TextBox
    $tb.Text = $DefaultVal
    $tb.Location = New-Object System.Drawing.Point(165, $Y)
    $tb.Size = New-Object System.Drawing.Size(325, 24)
    if ($IsPassword) { $tb.UseSystemPasswordChar = $true }
    $Parent.Controls.Add($tb)
    return $tb
}

$tbLandHost = Add-Row $grpLanding "Landing IP / Host:" 24 "" $false
$tbLandPort = Add-Row $grpLanding "Landing Port:"      54 "1080" $false
$tbLandUser = Add-Row $grpLanding "Username (opt):"    84 "" $false
$tbLandPass = Add-Row $grpLanding "Password (masked):" 114 "" $true

# --- Group 2: First Hop (Transit) ---
$grpTransit = New-Object System.Windows.Forms.GroupBox
$grpTransit.Text = "Step 2: First Hop / Transit (Optional)"
$grpTransit.Location = New-Object System.Drawing.Point(16, 200)
$grpTransit.Size = New-Object System.Drawing.Size(512, 210)
$form.Controls.Add($grpTransit)

$lblMode = New-Object System.Windows.Forms.Label
$lblMode.Text = "Transit Mode:"
$lblMode.Location = New-Object System.Drawing.Point(14, 27)
$lblMode.Size = New-Object System.Drawing.Size(145, 22)
$grpTransit.Controls.Add($lblMode)

$cbMode = New-Object System.Windows.Forms.ComboBox
$cbMode.DropDownStyle = "DropDownList"
$cbMode.Location = New-Object System.Drawing.Point(165, 24)
$cbMode.Size = New-Object System.Drawing.Size(325, 24)
[void]$cbMode.Items.Add("1. Local Clash Verge / Mihomo (host.docker.internal)")
[void]$cbMode.Items.Add("2. VPS Node URI (vless://, trojan://, ss://, socks5://)")
[void]$cbMode.Items.Add("3. VPS SOCKS5 (IP + Port + User/Pass)")
[void]$cbMode.Items.Add("4. Direct single-hop (No transit)")
$cbMode.SelectedIndex = 0
$grpTransit.Controls.Add($cbMode)

$tbTrHost = Add-Row $grpTransit "Transit Host / URI:" 60 "host.docker.internal" $false
$tbTrPort = Add-Row $grpTransit "Transit Port:"       90 ($(if ($detectedProxy -gt 0) { "$detectedProxy" } else { "7897" })) $false
$tbTrUser = Add-Row $grpTransit "Transit User (opt):" 120 "" $false
$tbTrPass = Add-Row $grpTransit "Transit Pass (opt):" 150 "" $true

$lblTrHint = New-Object System.Windows.Forms.Label
$lblTrHint.Text = "Tip: Enable 'Allow LAN' in Clash Verge when using mode 1."
$lblTrHint.ForeColor = [System.Drawing.Color]::DimGray
$lblTrHint.Location = New-Object System.Drawing.Point(14, 182)
$lblTrHint.Size = New-Object System.Drawing.Size(480, 20)
$grpTransit.Controls.Add($lblTrHint)

$cbMode.Add_SelectedIndexChanged({
    switch ($cbMode.SelectedIndex) {
        0 {
            $tbTrHost.Enabled = $true;  $tbTrHost.UseSystemPasswordChar = $false; $tbTrHost.Text = "host.docker.internal"
            $tbTrPort.Enabled = $true;  $tbTrPort.Text = $(if ($detectedProxy -gt 0) { "$detectedProxy" } else { "7897" })
            $tbTrUser.Enabled = $false; $tbTrUser.Text = ""
            $tbTrPass.Enabled = $false; $tbTrPass.Text = ""
            $lblTrHint.Text = "Tip: Enable 'Allow LAN' in Clash Verge (auto-detected port: $detectedProxy)."
        }
        1 {
            $tbTrHost.Enabled = $true;  $tbTrHost.UseSystemPasswordChar = $true;  $tbTrHost.Text = ""
            $tbTrPort.Enabled = $false; $tbTrPort.Text = ""
            $tbTrUser.Enabled = $false; $tbTrUser.Text = ""
            $tbTrPass.Enabled = $false; $tbTrPass.Text = ""
            $lblTrHint.Text = "Paste vless://, trojan://, ss://, or socks5:// link into Transit Host/URI (masked)."
        }
        2 {
            $tbTrHost.Enabled = $true;  $tbTrHost.UseSystemPasswordChar = $false; $tbTrHost.Text = ""
            $tbTrPort.Enabled = $true;  $tbTrPort.Text = "1080"
            $tbTrUser.Enabled = $true;  $tbTrUser.Text = ""
            $tbTrPass.Enabled = $true;  $tbTrPass.Text = ""
            $lblTrHint.Text = "Enter your transit VPS SOCKS5 IP, port, and optional credentials."
        }
        3 {
            $tbTrHost.Enabled = $false; $tbTrHost.UseSystemPasswordChar = $false; $tbTrHost.Text = ""
            $tbTrPort.Enabled = $false; $tbTrPort.Text = ""
            $tbTrUser.Enabled = $false; $tbTrUser.Text = ""
            $tbTrPass.Enabled = $false; $tbTrPass.Text = ""
            $lblTrHint.Text = "Single-hop: DeskPod connects directly to your Landing SOCKS5 IP."
        }
    }
})

# Trigger initial mode state
$tbTrUser.Enabled = $false
$tbTrPass.Enabled = $false

# --- Group 3: DeskPod Container Settings ---
$grpDesk = New-Object System.Windows.Forms.GroupBox
$grpDesk.Text = "Step 3: DeskPod Instance Settings (Coexists safely with goldcage)"
$grpDesk.Location = New-Object System.Drawing.Point(16, 420)
$grpDesk.Size = New-Object System.Drawing.Size(512, 112)
$form.Controls.Add($grpDesk)

$tbDeskPort = Add-Row $grpDesk "Browser Port:"  24 "$suggestedPort" $false
$tbDeskMem  = Add-Row $grpDesk "Memory Limit:"  54 "4g" $false
$tbDeskTz   = Add-Row $grpDesk "Timezone:"      84 "America/Los_Angeles" $false

# --- Buttons ---
$btnSave = New-Object System.Windows.Forms.Button
$btnSave.Text = "Save Config Securely"
$btnSave.Location = New-Object System.Drawing.Point(258, 544)
$btnSave.Size = New-Object System.Drawing.Size(165, 32)
$form.Controls.Add($btnSave)

$btnCancel = New-Object System.Windows.Forms.Button
$btnCancel.Text = "Cancel"
$btnCancel.Location = New-Object System.Drawing.Point(433, 544)
$btnCancel.Size = New-Object System.Drawing.Size(95, 32)
$btnCancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
$form.Controls.Add($btnCancel)

$savedOk = $false

$btnSave.Add_Click({
    try {
        $lHost = $tbLandHost.Text.Trim()
        $lPortStr = $tbLandPort.Text.Trim()
        if ([string]::IsNullOrWhiteSpace($lHost)) { throw "Landing SOCKS5 IP/Host is required." }
        if ($lPortStr -notmatch '^\d+$') { throw "Landing Port must be a number." }

        $landing = [ordered]@{
            type        = "socks"
            tag         = "proxy"
            server      = $lHost
            server_port = [int]$lPortStr
            version     = "5"
        }
        if (-not [string]::IsNullOrWhiteSpace($tbLandUser.Text)) {
            $landing["username"] = $tbLandUser.Text.Trim()
            $landing["password"] = $tbLandPass.Text
        }

        $transit = $null
        switch ($cbMode.SelectedIndex) {
            0 {
                $tHost = $tbTrHost.Text.Trim()
                $tPortStr = $tbTrPort.Text.Trim()
                if ($tPortStr -notmatch '^\d+$') { throw "Local proxy port must be a number." }
                $transit = [ordered]@{
                    type        = "socks"
                    tag         = "transit"
                    server      = $tHost
                    server_port = [int]$tPortStr
                    version     = "5"
                }
            }
            1 {
                $transit = Parse-VpsUriToOutbound $tbTrHost.Text "transit"
            }
            2 {
                $tHost = $tbTrHost.Text.Trim()
                $tPortStr = $tbTrPort.Text.Trim()
                if ([string]::IsNullOrWhiteSpace($tHost)) { throw "Transit VPS IP/Host is required." }
                if ($tPortStr -notmatch '^\d+$') { throw "Transit VPS Port must be a number." }
                $transit = [ordered]@{
                    type        = "socks"
                    tag         = "transit"
                    server      = $tHost
                    server_port = [int]$tPortStr
                    version     = "5"
                }
                if (-not [string]::IsNullOrWhiteSpace($tbTrUser.Text)) {
                    $transit["username"] = $tbTrUser.Text.Trim()
                    $transit["password"] = $tbTrPass.Text
                }
            }
            3 { $transit = $null }
        }

        $dPortStr = $tbDeskPort.Text.Trim()
        if ($dPortStr -notmatch '^\d+$') { throw "Browser Port must be a number." }
        $dMem = $tbDeskMem.Text.Trim()
        $dTz  = $tbDeskTz.Text.Trim()

        $sbJson = Build-ChainSingboxJson -LandingOutbound $landing -TransitOutbound $transit
        Write-TextLf $SbFile $sbJson

        $hostnameVal = New-RandomHostname
        $buildProxy = ""
        if ($detectedProxy -gt 0) {
            $buildProxy = "http://host.docker.internal:$detectedProxy"
        }

        $envLines = @(
            "# Generated locally by windows/chain-setup.ps1 (git-ignored)"
            "DP_TZ=$dTz"
            "DP_LANG=en_US.UTF-8"
            "DP_BUILD_PROXY=$buildProxy"
            "DP_INSTALL_CLAUDE_CODE=true"
            "DP_INSTALL_CLAUDE_DESKTOP=true"
            "DP_INSTALL_CHROME_EXT=true"
            "DP_HOSTNAME=$hostnameVal"
            "DP_DATA_VOLUME=deskpod_config"
            "DP_INSTANCE=default"
            "DP_PORT=$dPortStr"
            "DP_UI_TITLE=DeskPod"
            "DP_SCALE=1"
            "DP_MAC_CMD_AS_CTRL=true"
            "DP_MEM_LIMIT=$dMem"
            "DP_SINGBOX_CONFIG=./proxy/sing-box.json"
            "DP_IMAGE=deskpod-desktop:latest"
            "DP_HOSTRUN_ENABLED=false"
            "DP_HOSTRUN_SSH_PORT=22"
        )
        Write-TextLf $EnvFile (($envLines -join "`n") + "`n")

        $script:savedOk = $true
        [System.Windows.Forms.MessageBox]::Show(
            "Saved securely to local .env and proxy/sing-box.json!`n`nBrowser URL after start: http://127.0.0.1:$dPortStr`nHostname: $hostnameVal`n`nYou can now close this window and tell your assistant to build & start DeskPod.",
            "DeskPod Setup Saved",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Information
        ) | Out-Null
        $form.DialogResult = [System.Windows.Forms.DialogResult]::OK
        $form.Close()
    } catch {
        [System.Windows.Forms.MessageBox]::Show(
            $_.Exception.Message,
            "Invalid Configuration",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
    }
})

$form.AcceptButton = $btnSave
$form.CancelButton = $btnCancel
[void]$form.ShowDialog()

if ($savedOk) {
    Write-Host "[ok] Saved local .env and proxy/sing-box.json (secrets not displayed)." -ForegroundColor Green
} else {
    Write-Host "[info] Setup cancelled." -ForegroundColor Yellow
}
