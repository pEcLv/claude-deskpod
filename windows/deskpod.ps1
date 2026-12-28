<#
.SYNOPSIS
    DeskPod Windows manager (PowerShell 5.1+ compatible, zero external dependencies).
.DESCRIPTION
    Manages DeskPod isolated desktop containers on Windows: setup wizard, multi-instance
    creation, start/stop, browser launch, proxy reconfiguration, isolation doctor,
    Claude updates, and optional hostrun SSH bridge setup.
.NOTES
    License: MIT
#>

[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Command = "help",

    [Parameter(Position = 1)]
    [string]$Arg1 = "",

    [Parameter(Position = 2)]
    [string]$Arg2 = "",

    [Alias("Yes")]
    [switch]$Auto,
    [string]$ProxyType = "",
    [string]$ProxyHost = "",
    [int]$ProxyPort = 0,
    [string]$ProxyUser = "",
    [string]$ProxyPass = "",
    [string]$Timezone = "America/Los_Angeles",
    [int]$Port = 3000,
    [int]$Scale = 1,
    [string]$MemLimit = "6g",
    [switch]$Minimal,
    [switch]$NoBuild,
    [switch]$NoStart
)

$ErrorActionPreference = "Stop"

$ScriptDir    = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir      = Split-Path -Parent $ScriptDir
$ComposeFile  = Join-Path $RootDir "compose.yaml"
$InstancesDir = Join-Path $RootDir "instances"
$Utf8NoBom    = New-Object System.Text.UTF8Encoding($false)

function Write-Info([string]$Msg) { Write-Host "[deskpod] $Msg" -ForegroundColor Cyan }
function Write-Ok([string]$Msg)   { Write-Host "[ok]      $Msg" -ForegroundColor Green }
function Write-Warn([string]$Msg) { Write-Host "[warn]    $Msg" -ForegroundColor Yellow }
function Write-Err([string]$Msg)  { Write-Host "[error]   $Msg" -ForegroundColor Red }

function Fail([string]$Msg) {
    Write-Err $Msg
    exit 1
}

function Write-TextLf([string]$Path, [string]$Content) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $normalized = $Content -replace "`r`n", "`n"
    [System.IO.File]::WriteAllText($Path, $normalized, $Utf8NoBom)
}

function Require-Docker {
    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
        Fail "Docker CLI not found. Install Docker Desktop for Windows first: https://www.docker.com/products/docker-desktop/"
    }
    $null = & docker info 2>&1
    if ($LASTEXITCODE -ne 0) {
        Fail "Docker daemon is not running. Start Docker Desktop and wait until it is ready."
    }
    $null = & docker compose version 2>&1
    if ($LASTEXITCODE -ne 0) {
        Fail "'docker compose' plugin is unavailable. Update Docker Desktop."
    }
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
    if ($HostName -eq "host.docker.internal" -or $HostName -eq "localhost") {
        return $true
    }
    $ipObj = $null
    if ([System.Net.IPAddress]::TryParse($HostName, [ref]$ipObj)) {
        return $true
    }
    return $false
}

function Detect-LocalProxyPort {
    $ports = @(7897, 7890, 10808, 10809, 2080, 1080)
    foreach ($p in $ports) {
        $client = New-Object System.Net.Sockets.TcpClient
        try {
            $iar = $client.BeginConnect("127.0.0.1", $p, $null, $null)
            if ($iar.AsyncWaitHandle.WaitOne(150, $false) -and $client.Connected) {
                $client.EndConnect($iar)
                return $p
            }
        } catch {
            # ignore
        } finally {
            $client.Close()
        }
    }
    return 7897
}

function Read-EnvMap([string]$EnvPath) {
    $map = @{}
    if (-not (Test-Path $EnvPath)) { return $map }
    foreach ($line in [System.IO.File]::ReadAllLines($EnvPath)) {
        if ($line -match '^\s*#' -or $line -match '^\s*$') { continue }
        $idx = $line.IndexOf('=')
        if ($idx -le 0) { continue }
        $k = $line.Substring(0, $idx).Trim()
        $v = $line.Substring($idx + 1).Trim()
        if (($v.StartsWith('"') -and $v.EndsWith('"')) -or ($v.StartsWith("'") -and $v.EndsWith("'"))) {
            if ($v.Length -ge 2) { $v = $v.Substring(1, $v.Length - 2) }
        }
        $map[$k] = $v
    }
    return $map
}

function Set-EnvKey([string]$EnvPath, [string]$Key, [string]$Value) {
    $lines = New-Object System.Collections.Generic.List[string]
    $updated = $false
    if (Test-Path $EnvPath) {
        foreach ($line in [System.IO.File]::ReadAllLines($EnvPath)) {
            if (-not $updated -and $line -match "^\s*#?\s*$([regex]::Escape($Key))=") {
                $lines.Add("$Key=$Value")
                $updated = $true
            } else {
                $lines.Add($line)
            }
        }
    }
    if (-not $updated) {
        $lines.Add("$Key=$Value")
    }
    Write-TextLf $EnvPath (($lines -join "`n") + "`n")
}

function Get-InstanceMeta([string]$Name) {
    if ([string]::IsNullOrWhiteSpace($Name) -or $Name -eq "default") {
        return [pscustomobject]@{
            Name       = "default"
            Project    = "deskpod"
            EnvFile    = (Join-Path $RootDir ".env")
            SingboxRel = "./proxy/sing-box.json"
            Singbox    = (Join-Path $RootDir "proxy\sing-box.json")
        }
    }
    return [pscustomobject]@{
        Name       = $Name
        Project    = "deskpod-$Name"
        EnvFile    = (Join-Path $InstancesDir "$Name\.env")
        SingboxRel = "./instances/$Name/sing-box.json"
        Singbox    = (Join-Path $InstancesDir "$Name\sing-box.json")
    }
}

function Require-Instance([string]$Name) {
    $meta = Get-InstanceMeta $Name
    if (-not (Test-Path $meta.EnvFile)) {
        if ($meta.Name -eq "default") {
            Fail "Default instance is not configured yet. Run windows\setup.bat first."
        } else {
            Fail "Instance '$($meta.Name)' does not exist. Run windows\new-instance.bat first."
        }
    }
    if (-not (Test-Path $meta.Singbox)) {
        Fail "Missing sing-box config: $($meta.Singbox). Run: deskpod.ps1 proxy $($meta.Name)"
    }
    return $meta
}

function Write-SingboxConfig {
    param(
        [string]$OutFile,
        [string]$ProxyType,
        [string]$ProxyServer,
        [int]$ProxyPort,
        [string]$ProxyUser = "",
        [string]$ProxyPass = "",
        [bool]$HostrunEnabled = $false,
        [int]$HostrunPort = 22
    )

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
    if (-not (Test-IsIpOrLocal $ProxyServer)) {
        [void]$dnsServers.Add([ordered]@{
            tag         = "dns-bootstrap"
            type        = "udp"
            server      = "1.1.1.1"
            server_port = 53
        })
        $defaultResolver = "dns-bootstrap"
    }

    $proxyOut = [ordered]@{
        type        = $(if ($ProxyType -eq "http") { "http" } else { "socks" })
        tag         = "proxy"
        server      = $ProxyServer
        server_port = $ProxyPort
    }
    if ($ProxyType -ne "http") {
        $proxyOut["version"] = "5"
    }
    if (-not [string]::IsNullOrEmpty($ProxyUser)) {
        $proxyOut["username"] = $ProxyUser
        $proxyOut["password"] = $ProxyPass
    }

    $outbounds = New-Object System.Collections.ArrayList
    [void]$outbounds.Add($proxyOut)
    if ($HostrunEnabled) {
        [void]$outbounds.Add([ordered]@{
            type = "direct"
            tag  = "direct-hostrun"
        })
    }

    $rules = New-Object System.Collections.ArrayList
    [void]$rules.Add([ordered]@{ action = "sniff" })
    [void]$rules.Add([ordered]@{ protocol = "dns"; action = "hijack-dns" })
    if ($HostrunEnabled) {
        [void]$rules.Add([ordered]@{
            domain   = @("host.docker.internal")
            port     = @($HostrunPort)
            network  = "tcp"
            outbound = "direct-hostrun"
        })
    }
    if ($ProxyType -eq "http") {
        [void]$rules.Add([ordered]@{ network = "udp"; action = "reject" })
    } else {
        [void]$rules.Add([ordered]@{ protocol = "quic"; action = "reject" })
    }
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

    $json = $cfg | ConvertTo-Json -Depth 12
    Write-TextLf $OutFile ($json + "`n")
}

function Invoke-Compose([pscustomobject]$Meta, [string[]]$ComposeArgs) {
    $fullArgs = @("compose", "-f", $ComposeFile, "-p", $Meta.Project, "--env-file", $Meta.EnvFile) + $ComposeArgs
    & docker @fullArgs
    if ($LASTEXITCODE -ne 0) {
        Fail "docker compose exited with code $LASTEXITCODE"
    }
}

function Ensure-DataVolume([string]$EnvPath) {
    $envMap = Read-EnvMap $EnvPath
    if ($envMap.ContainsKey("DP_DATA_DIR") -and -not [string]::IsNullOrWhiteSpace($envMap["DP_DATA_DIR"])) {
        if (-not (Test-Path $envMap["DP_DATA_DIR"])) {
            New-Item -ItemType Directory -Path $envMap["DP_DATA_DIR"] -Force | Out-Null
        }
        return
    }
    $vol = if ($envMap.ContainsKey("DP_DATA_VOLUME") -and $envMap["DP_DATA_VOLUME"]) { $envMap["DP_DATA_VOLUME"] } else { "deskpod_config" }
    $null = & docker volume inspect $vol 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Info "Creating external data volume '$vol'..."
        $null = & docker volume create $vol
    }
}

function Get-AllInstanceNames {
    $list = New-Object System.Collections.Generic.List[string]
    if (Test-Path (Join-Path $RootDir ".env")) {
        $list.Add("default")
    }
    if (Test-Path $InstancesDir) {
        Get-ChildItem -Path $InstancesDir -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            if (Test-Path (Join-Path $_.FullName ".env")) {
                $list.Add($_.Name)
            }
        }
    }
    return $list
}

function Get-NextFreePort {
    $used = New-Object System.Collections.Generic.HashSet[int]
    foreach ($n in (Get-AllInstanceNames)) {
        $m = Get-InstanceMeta $n
        $e = Read-EnvMap $m.EnvFile
        if ($e.ContainsKey("DP_PORT") -and ($e["DP_PORT"] -match '^\d+$')) {
            [void]$used.Add([int]$e["DP_PORT"])
        }
    }
    $cand = 3001
    while ($used.Contains($cand)) { $cand++ }
    return $cand
}

function Prompt-WithDefault([string]$Label, [string]$Default) {
    $val = Read-Host "$Label [$Default]"
    if ([string]::IsNullOrWhiteSpace($val)) { return $Default }
    return $val.Trim()
}

function Prompt-Proxy {
    $detectedPort = Detect-LocalProxyPort
    Write-Host ""
    Write-Host "--- Upstream Proxy Configuration ---" -ForegroundColor White
    Write-Host "  [1] Local proxy app (Clash Verge / Mihomo / sing-box / v2rayN) - Recommended, NO VPS needed"
    Write-Host "  [2] Custom / Remote proxy or VPS IP (SOCKS5 / HTTP)"
    Write-Host ""

    $mode = Prompt-WithDefault "Select proxy mode (1 or 2)" "1"

    if ($mode -eq "2") {
        $pType = (Prompt-WithDefault "Proxy protocol (socks / http)" "socks").ToLowerInvariant()
        if ($pType -eq "socks5") { $pType = "socks" }
        if ($pType -eq "https")  { $pType = "http" }
        if ($pType -ne "socks" -and $pType -ne "http") {
            Fail "Unsupported proxy protocol '$pType'. Use 'socks' or 'http'."
        }

        $pServer = (Read-Host "Remote proxy / VPS IP or domain").Trim()
        if ([string]::IsNullOrWhiteSpace($pServer)) {
            Fail "Remote proxy server address is required."
        }

        $pPortStr = Prompt-WithDefault "Proxy port" "1080"
        if ($pPortStr -notmatch '^\d+$') { Fail "Invalid port: $pPortStr" }
        $pPort = [int]$pPortStr

        $pUser = (Read-Host "Proxy username (press Enter if none)").Trim()
        $pPass = ""
        if (-not [string]::IsNullOrEmpty($pUser)) {
            $sec = Read-Host "Proxy password" -AsSecureString
            $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
            try { $pPass = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr) }
            finally { [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
        }
    } else {
        Write-Host "  Tip: Enable 'Allow LAN' in your local proxy app (no VPS required)." -ForegroundColor Gray
        $pServer = "host.docker.internal"

        $pType = (Prompt-WithDefault "Local proxy protocol (socks / http)" "socks").ToLowerInvariant()
        if ($pType -eq "socks5") { $pType = "socks" }
        if ($pType -eq "https")  { $pType = "http" }
        if ($pType -ne "socks" -and $pType -ne "http") {
            Fail "Unsupported proxy protocol '$pType'. Use 'socks' or 'http'."
        }

        $pPortStr = Prompt-WithDefault "Local proxy port (auto-detected: $detectedPort)" "$detectedPort"
        if ($pPortStr -notmatch '^\d+$') { Fail "Invalid port: $pPortStr" }
        $pPort = [int]$pPortStr
        $pUser = ""
        $pPass = ""
    }

    return [pscustomobject]@{
        Type   = $pType
        Server = $pServer
        Port   = $pPort
        User   = $pUser
        Pass   = $pPass
    }
}

function Normalize-DockerHostPath([string]$WinPath) {
    if ([string]::IsNullOrWhiteSpace($WinPath)) { return "" }
    $resolved = $WinPath.Trim().Trim('"')
    return ($resolved -replace '\\', '/')
}

function Invoke-Setup {
    Require-Docker
    Write-Host "============================================" -ForegroundColor Cyan
    Write-Host "  DeskPod - Isolated Desktop Setup Wizard"   -ForegroundColor Cyan
    Write-Host "============================================" -ForegroundColor Cyan

    $meta = Get-InstanceMeta "default"
    $existingHost = ""
    if (Test-Path $meta.EnvFile) {
        $oldEnv = Read-EnvMap $meta.EnvFile
        if ($oldEnv.ContainsKey("DP_HOSTNAME")) { $existingHost = $oldEnv["DP_HOSTNAME"] }
        Write-Warn "Existing .env found. Updating config while preserving your data volume."
    }

    $hostCode   = ""
    $hostSkills = ""

    if ($Auto) {
        $pType   = if (-not [string]::IsNullOrWhiteSpace($ProxyType)) { $ProxyType.ToLowerInvariant() } else { "socks" }
        if ($pType -eq "socks5") { $pType = "socks" }
        if ($pType -eq "https")  { $pType = "http" }
        $pServer = if (-not [string]::IsNullOrWhiteSpace($ProxyHost)) { $ProxyHost } else { "host.docker.internal" }
        $pPort   = if ($ProxyPort -gt 0) { $ProxyPort } else { Detect-LocalProxyPort }

        $proxy = [pscustomobject]@{
            Type   = $pType
            Server = $pServer
            Port   = $pPort
            User   = $ProxyUser
            Pass   = $ProxyPass
        }

        $tzVal    = $Timezone
        $portVal  = "$Port"
        $scaleVal = "$Scale"
        $memVal   = $MemLimit
        $instCC   = if ($Minimal) { "false" } else { "true" }
        $instCD   = if ($Minimal) { "false" } else { "true" }
        $instExt  = if ($Minimal) { "false" } else { "true" }

        Write-Info "Auto mode: proxy=$($proxy.Type)://$($proxy.Server):$($proxy.Port), port=$portVal, tz=$tzVal"
    } else {
        $proxy = Prompt-Proxy

        Write-Host ""
        Write-Host "--- Desktop Environment ---" -ForegroundColor White
        $tzVal    = Prompt-WithDefault "Timezone" "America/Los_Angeles"
        $portVal  = Prompt-WithDefault "Local browser port" "3000"
        $scaleVal = Prompt-WithDefault "Display scale (1=normal, 2=HiDPI)" "1"
        $memVal   = Prompt-WithDefault "Desktop memory limit" "6g"

        $instCC  = if ((Prompt-WithDefault "Install Claude Code CLI in image? (y/n)" "y") -match '^[Nn]') { "false" } else { "true" }
        $instCD  = if ((Prompt-WithDefault "Install Claude Desktop in image? (y/n)" "y") -match '^[Nn]') { "false" } else { "true" }
        $instExt = if ((Prompt-WithDefault "Auto-install Claude in Chrome extension? (y/n)" "y") -match '^[Nn]') { "false" } else { "true" }

        Write-Host ""
        Write-Host "--- Optional Shared Host Directories (press Enter to skip) ---" -ForegroundColor White
        $hostCode   = (Read-Host "Host code directory (-> /workspace/code)").Trim().Trim('"')
        $hostSkills = (Read-Host "Host skills directory (-> /skills)").Trim().Trim('"')
    }

    $hostnameVal = if (-not [string]::IsNullOrWhiteSpace($existingHost)) { $existingHost } else { New-RandomHostname }
    $buildProxy  = if (-not [string]::IsNullOrEmpty($proxy.User)) {
        "http://$($proxy.User):$($proxy.Pass)@$($proxy.Server):$($proxy.Port)"
    } else {
        "http://$($proxy.Server):$($proxy.Port)"
    }

    $envLines = @(
        "# Generated by windows/deskpod.ps1 setup"
        "DP_TZ=$tzVal"
        "DP_LANG=en_US.UTF-8"
        "DP_BUILD_PROXY=$buildProxy"
        "DP_INSTALL_CLAUDE_CODE=$instCC"
        "DP_INSTALL_CLAUDE_DESKTOP=$instCD"
        "DP_INSTALL_CHROME_EXT=$instExt"
        "DP_HOSTNAME=$hostnameVal"
        "DP_DATA_VOLUME=deskpod_config"
        "DP_INSTANCE=default"
        "DP_PORT=$portVal"
        "DP_UI_TITLE=DeskPod"
        "DP_SCALE=$scaleVal"
        "DP_MAC_CMD_AS_CTRL=true"
        "DP_MEM_LIMIT=$memVal"
        "DP_SINGBOX_CONFIG=./proxy/sing-box.json"
        "DP_IMAGE=deskpod-desktop:latest"
        "DP_PROXY_TYPE=$($proxy.Type)"
        "DP_PROXY_SERVER=$($proxy.Server)"
        "DP_PROXY_PORT=$($proxy.Port)"
        "DP_PROXY_USER=$($proxy.User)"
        "DP_PROXY_PASS=$($proxy.Pass)"
        "DP_HOSTRUN_ENABLED=false"
        "DP_HOSTRUN_SSH_PORT=22"
    )
    if ($hostCode) {
        $envLines += "DP_CODE_DIR=$(Normalize-DockerHostPath $hostCode)"
        $envLines += "DP_HOST_CODE_DIR=$hostCode"
    }
    if ($hostSkills) {
        $envLines += "DP_SKILLS_DIR=$(Normalize-DockerHostPath $hostSkills)"
        $envLines += "DP_HOST_SKILLS_DIR=$hostSkills"
    }

    Write-TextLf $meta.EnvFile (($envLines -join "`n") + "`n")
    Write-SingboxConfig -OutFile $meta.Singbox -ProxyType $proxy.Type -ProxyServer $proxy.Server -ProxyPort $proxy.Port -ProxyUser $proxy.User -ProxyPass $proxy.Pass -HostrunEnabled $false -HostrunPort 22
    Ensure-DataVolume $meta.EnvFile

    Write-Ok "Generated .env (hostname=$hostnameVal, port=$portVal)"
    Write-Ok "Generated proxy/sing-box.json ($($proxy.Type)://$($proxy.Server):$($proxy.Port))"

    if ($Auto) {
        if (-not $NoBuild) {
            Write-Info "Building deskpod-desktop:latest (first build may take a few minutes)..."
            Invoke-Compose $meta @("build", "desktop")
            Write-Ok "Desktop image built."
        }
        if (-not $NoStart) {
            Invoke-Start "default" $false
        }
        return
    }

    Write-Host ""
    if ((Prompt-WithDefault "Build the desktop image now? (y/n)" "y") -notmatch '^[Nn]') {
        Write-Info "Building deskpod-desktop:latest (first build may take a few minutes)..."
        Invoke-Compose $meta @("build", "desktop")
        Write-Ok "Desktop image built."

        Write-Host ""
        if ((Prompt-WithDefault "Start DeskPod and open browser now? (y/n)" "y") -notmatch '^[Nn]') {
            Invoke-Start "default" $true
        }
    }
}

function Invoke-Start([string]$Name, [bool]$OpenBrowser = $false) {
    Require-Docker
    $meta = Require-Instance $Name
    Ensure-DataVolume $meta.EnvFile
    Write-Info "Starting instance '$($meta.Name)'..."
    Invoke-Compose $meta @("up", "-d")
    $envMap = Read-EnvMap $meta.EnvFile
    $port = if ($envMap["DP_PORT"]) { $envMap["DP_PORT"] } else { "3000" }
    $url = "http://127.0.0.1:$port"
    Write-Ok "Instance '$($meta.Name)' is running at $url"
    if ($OpenBrowser) {
        Start-Sleep -Seconds 2
        Start-Process $url
    }
}

function Invoke-Stop([string]$Name) {
    Require-Docker
    if ($Name -eq "--all") {
        foreach ($n in (Get-AllInstanceNames)) {
            $m = Get-InstanceMeta $n
            Write-Info "Stopping '$n'..."
            & docker compose -f $ComposeFile -p $m.Project --env-file $m.EnvFile down
        }
        Write-Ok "All instances stopped (data volumes preserved)."
        return
    }
    $meta = Require-Instance $Name
    Write-Info "Stopping instance '$($meta.Name)'..."
    Invoke-Compose $meta @("down")
    Write-Ok "Instance '$($meta.Name)' stopped (data volume preserved)."
}

function Invoke-Status {
    Require-Docker
    $names = Get-AllInstanceNames
    if ($names.Count -eq 0) {
        Write-Host "No instances configured yet. Run windows\setup.bat first."
        return
    }
    $rows = foreach ($n in $names) {
        $m = Get-InstanceMeta $n
        $e = Read-EnvMap $m.EnvFile
        $running = & docker ps --filter "label=com.docker.compose.project=$($m.Project)" --filter "label=com.docker.compose.service=desktop" --format "{{.State}}" 2>$null
        $state = if ($running -contains "running") { "running" } else { "stopped" }
        [pscustomobject]@{
            Instance = $n
            State    = $state
            URL      = "http://127.0.0.1:$($e['DP_PORT'])"
            Hostname = $e['DP_HOSTNAME']
            Proxy    = "$($e['DP_PROXY_SERVER']):$($e['DP_PROXY_PORT'])"
            Volume   = $e['DP_DATA_VOLUME']
        }
    }
    $rows | Format-Table -AutoSize
}

function Invoke-NewInstance([string]$Name) {
    Require-Docker
    if ([string]::IsNullOrWhiteSpace($Name)) {
        $Name = (Read-Host "New instance name (lowercase letters, digits, '-' or '_')").Trim()
    }
    if ($Name -notmatch '^[a-z0-9][a-z0-9_-]{0,31}$' -or $Name -eq "default") {
        Fail "Invalid instance name '$Name'."
    }
    $meta = Get-InstanceMeta $Name
    if (Test-Path $meta.EnvFile) {
        Fail "Instance '$Name' already exists."
    }

    $suggestedPort = Get-NextFreePort
    $hostnameVal   = New-RandomHostname
    $volName       = "deskpod_$($Name -replace '-', '_')_config"

    Write-Host "============================================" -ForegroundColor Cyan
    Write-Host "  Create New Isolated Instance: $Name"        -ForegroundColor Cyan
    Write-Host "============================================" -ForegroundColor Cyan

    $proxy    = Prompt-Proxy
    $portVal  = Prompt-WithDefault "Local browser port" "$suggestedPort"
    $tzVal    = Prompt-WithDefault "Timezone" "America/Los_Angeles"
    $scaleVal = Prompt-WithDefault "Display scale (1 or 2)" "1"
    $memVal   = Prompt-WithDefault "Desktop memory limit" "6g"

    $envLines = @(
        "# DeskPod instance: $Name"
        "DP_TZ=$tzVal"
        "DP_LANG=en_US.UTF-8"
        "DP_HOSTNAME=$hostnameVal"
        "DP_DATA_VOLUME=$volName"
        "DP_INSTANCE=$Name"
        "DP_PORT=$portVal"
        "DP_UI_TITLE=DeskPod ($Name)"
        "DP_SCALE=$scaleVal"
        "DP_MAC_CMD_AS_CTRL=true"
        "DP_MEM_LIMIT=$memVal"
        "DP_SINGBOX_CONFIG=$($meta.SingboxRel)"
        "DP_IMAGE=deskpod-desktop:latest"
        "DP_PROXY_TYPE=$($proxy.Type)"
        "DP_PROXY_SERVER=$($proxy.Server)"
        "DP_PROXY_PORT=$($proxy.Port)"
        "DP_PROXY_USER=$($proxy.User)"
        "DP_PROXY_PASS=$($proxy.Pass)"
        "DP_HOSTRUN_ENABLED=false"
        "DP_HOSTRUN_SSH_PORT=22"
    )
    Write-TextLf $meta.EnvFile (($envLines -join "`n") + "`n")
    Write-SingboxConfig -OutFile $meta.Singbox -ProxyType $proxy.Type -ProxyServer $proxy.Server -ProxyPort $proxy.Port -ProxyUser $proxy.User -ProxyPass $proxy.Pass -HostrunEnabled $false -HostrunPort 22
    Ensure-DataVolume $meta.EnvFile

    Write-Ok "Created instance '$Name' (hostname=$hostnameVal, port=$portVal, volume=$volName)"
    if ((Prompt-WithDefault "Start instance '$Name' now? (y/n)" "y") -notmatch '^[Nn]') {
        Invoke-Start $Name $true
    }
}

function Invoke-RemoveInstance([string]$Name, [string]$Flag) {
    Require-Docker
    if ([string]::IsNullOrWhiteSpace($Name) -or $Name -eq "default") {
        Fail "Specify a named instance to remove (cannot delete 'default')."
    }
    $meta = Require-Instance $Name
    $envMap = Read-EnvMap $meta.EnvFile
    $vol  = $envMap["DP_DATA_VOLUME"]

    & docker compose -f $ComposeFile -p $meta.Project --env-file $meta.EnvFile down
    Remove-Item -Path (Split-Path -Parent $meta.EnvFile) -Recurse -Force
    Write-Ok "Removed instance '$Name'."

    if ($Flag -eq "--purge-data" -and $vol) {
        $confirm = Read-Host "Permanently delete data volume '$vol'? Type YES"
        if ($confirm -eq "YES") {
            & docker volume rm $vol
            Write-Ok "Deleted volume '$vol'."
        } else {
            Write-Info "Kept volume '$vol'."
        }
    } else {
        Write-Info "Data volume '$vol' was preserved."
    }
}

function Invoke-ProxyUpdate([string]$Name) {
    Require-Docker
    $meta   = Require-Instance $Name
    $envMap = Read-EnvMap $meta.EnvFile
    $proxy  = Prompt-Proxy

    $hrEnabled = ($envMap["DP_HOSTRUN_ENABLED"] -eq "true")
    $hrPort    = if ($envMap["DP_HOSTRUN_SSH_PORT"] -match '^\d+$') { [int]$envMap["DP_HOSTRUN_SSH_PORT"] } else { 22 }

    Set-EnvKey $meta.EnvFile "DP_PROXY_TYPE"   $proxy.Type
    Set-EnvKey $meta.EnvFile "DP_PROXY_SERVER" $proxy.Server
    Set-EnvKey $meta.EnvFile "DP_PROXY_PORT"   "$($proxy.Port)"
    Set-EnvKey $meta.EnvFile "DP_PROXY_USER"   $proxy.User
    Set-EnvKey $meta.EnvFile "DP_PROXY_PASS"   $proxy.Pass

    Write-SingboxConfig -OutFile $meta.Singbox -ProxyType $proxy.Type -ProxyServer $proxy.Server -ProxyPort $proxy.Port -ProxyUser $proxy.User -ProxyPass $proxy.Pass -HostrunEnabled $hrEnabled -HostrunPort $hrPort
    Write-Ok "Updated $($meta.Singbox)"

    $running = & docker ps --filter "label=com.docker.compose.project=$($meta.Project)" -q 2>$null
    if ($running) {
        Invoke-Compose $meta @("restart", "net")
        Write-Ok "Restarted 'net' gateway."
    }
}

# OpenSSH connects by IP after DNS resolution. Match only Docker's host gateway,
# even when the TUN sees no domain. Use the same host-gateway mapping as net.
function Get-HostrunGateway {
    $hosts = & docker run --rm --pull never --network none --add-host host.docker.internal:host-gateway --entrypoint cat ghcr.io/sagernet/sing-box:latest /etc/hosts
    if ($LASTEXITCODE -ne 0) { throw "Cannot resolve Docker host gateway." }
    foreach ($line in $hosts) {
        if ($line -match '^(\d+\.\d+\.\d+\.\d+)\s+host\.docker\.internal\s*$') {
            return ([ipaddress]$Matches[1]).IPAddressToString
        }
    }
    throw "Docker host gateway has no IPv4 address."
}

# Edit the instance's live configuration, never reconstruct upstreams from .env.
function Set-HostrunRoute([string]$Path, [bool]$Enabled, [int]$Port = 22) {
    if ($Port -lt 1 -or $Port -gt 65535) { throw "Invalid SSH port." }
    $raw = [IO.File]::ReadAllText($Path)
    try { $cfg = ConvertFrom-Json -InputObject $raw -ErrorAction Stop }
    catch { throw "Invalid sing-box JSON. Configuration left unchanged." }
    if ($cfg.outbounds -isnot [array] -or $cfg.route.rules -isnot [array]) {
        throw "Expected sing-box outbounds and route.rules arrays."
    }

    $tag = "direct-hostrun"
    $owned = @($cfg.outbounds | Where-Object { $_.tag -ceq $tag })
    $routes = @($cfg.route.rules | Where-Object { $_.outbound -ceq $tag })
    if (!$Enabled -and !$owned.Count -and !$routes.Count) { return }
    if ($owned.Count -gt 1 -or $routes.Count -gt 1 -or $owned.Count -ne $routes.Count -or
        ($owned.Count -and ($owned[0].type -cne "direct" -or $routes[0].network -cne "tcp" -or
         ($routes[0].domain -join ',') -cne "host.docker.internal" -or $cfg.route.final -ceq $tag))) {
        throw "Conflicting direct-hostrun entries. Configuration left unchanged."
    }

    $cfg.outbounds = @($cfg.outbounds | Where-Object { $_.tag -cne $tag })
    $rules = New-Object System.Collections.ArrayList
    foreach ($rule in $cfg.route.rules) {
        if ($rule.outbound -cne $tag) { [void]$rules.Add($rule) }
    }
    if ($Enabled) {
        $gateway = Get-HostrunGateway
        $cfg.outbounds += [ordered]@{ type = "direct"; tag = $tag }
        # Preserve sniff and DNS handling, then match SSH before private-IP rejection.
        $i = 0
        while ($i -lt $rules.Count -and $rules[$i].action -in @("sniff", "hijack-dns")) { $i++ }
        $rules.Insert($i, [ordered]@{
            domain = @("host.docker.internal")
            ip_cidr = @("$gateway/32")
            port = @($Port)
            network = "tcp"
            outbound = $tag
        })
    }
    $cfg.route.rules = $rules.ToArray()
    $json = ((ConvertTo-Json -InputObject $cfg -Depth 64) -replace "`r`n", "`n") + "`n"
    if ($json -ceq $raw) { return }
    $tmp = "$Path.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllText($tmp, $json, $Utf8NoBom)
        [IO.File]::Replace($tmp, $Path, [System.Management.Automation.Language.NullString]::Value)
    } finally {
        if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) }
    }
}

function Invoke-HostrunEnable([string]$Name) {
    Require-Docker
    $meta   = Require-Instance $Name

    $hrUser    = Prompt-WithDefault "Windows SSH username" $env:USERNAME
    $hrPortStr = Prompt-WithDefault "Windows OpenSSH port" "22"
    if ($hrPortStr -notmatch '^\d+$') { Fail "Invalid SSH port." }
    $hrPort = [int]$hrPortStr

    Set-HostrunRoute -Path $meta.Singbox -Enabled $true -Port $hrPort
    Set-EnvKey $meta.EnvFile "DP_HOSTRUN_ENABLED"  "true"
    Set-EnvKey $meta.EnvFile "DP_HOSTRUN_USER"     $hrUser
    Set-EnvKey $meta.EnvFile "DP_HOSTRUN_SSH_PORT" "$hrPort"

    Write-Ok "Enabled surgical SSH route (host.docker.internal:$hrPort) in $($meta.Singbox)"

    Invoke-Compose $meta @("up", "-d", "--force-recreate")
    Start-Sleep -Seconds 2
    Invoke-Compose $meta @("exec", "-u", "abc", "desktop", "/usr/local/bin/deskpod-hostrun-setup", "--user", $hrUser, "--port", "$hrPort", "--os", "windows", "--non-interactive")

    Write-Host ""
    $sshd = Get-Service -Name sshd -ErrorAction SilentlyContinue
    if (-not $sshd) {
        Write-Warn "Windows OpenSSH Server (sshd) is not installed yet."
        Write-Host "  Install in an elevated PowerShell:"
        Write-Host "    Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0"
        Write-Host "    Start-Service sshd; Set-Service -Name sshd -StartupType Automatic"
    } elseif ($sshd.Status -ne "Running") {
        Write-Warn "Windows OpenSSH Server (sshd) is installed but not running (Status=$($sshd.Status))."
        Write-Host "  Start in an elevated PowerShell: Start-Service sshd"
    } else {
        Write-Ok "Windows OpenSSH Server (sshd) is running."
    }

    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    Write-Host ""
    Write-Host "Windows OpenSSH key authorization note:" -ForegroundColor Yellow
    if ($isAdmin) {
        Write-Host "  Because your user is in the Administrators group, Windows OpenSSH reads:"
        Write-Host "    C:\ProgramData\ssh\administrators_authorized_keys"
        Write-Host "  (Ensure ACLs allow only SYSTEM and Administrators; otherwise sshd ignores it.)"
    } else {
        Write-Host "  Append the public key printed above to:"
        Write-Host "    $env:USERPROFILE\.ssh\authorized_keys"
    }
}

function Invoke-HostrunDisable([string]$Name) {
    Require-Docker
    $meta   = Require-Instance $Name
    Set-HostrunRoute -Path $meta.Singbox -Enabled $false
    Set-EnvKey $meta.EnvFile "DP_HOSTRUN_ENABLED" "false"
    Invoke-Compose $meta @("up", "-d", "--force-recreate", "net", "desktop")
    Write-Ok "Disabled hostrun SSH bridge on '$($meta.Name)'."
}

function Find-ChromiumBrowser {
    $candidates = @(
        (Join-Path $env:ProgramFiles "Google\Chrome\Application\chrome.exe"),
        (Join-Path ${env:ProgramFiles(x86)} "Google\Chrome\Application\chrome.exe"),
        (Join-Path $env:LOCALAPPDATA "Google\Chrome\Application\chrome.exe"),
        (Join-Path ${env:ProgramFiles(x86)} "Microsoft\Edge\Application\msedge.exe"),
        (Join-Path $env:ProgramFiles "Microsoft\Edge\Application\msedge.exe")
    )
    foreach ($c in $candidates) {
        if ($c -and (Test-Path $c)) { return $c }
    }
    return ""
}

function Show-GuiError([string]$Msg) {
    Write-Err $Msg
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue
        [System.Windows.Forms.MessageBox]::Show(
            $Msg,
            "DeskPod",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        ) | Out-Null
    } catch {}
}

function Wait-ForDesktopHttp([int]$Port, [int]$TimeoutSec = 25) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        try {
            $req = [System.Net.HttpWebRequest]::Create("http://127.0.0.1:$Port/")
            $req.Timeout = 1500
            $req.Method = "HEAD"
            $resp = $req.GetResponse()
            $resp.Close()
            return $true
        } catch [System.Net.WebException] {
            if ($null -ne $_.Exception.Response) {
                $_.Exception.Response.Close()
                return $true
            }
        } catch {}
        Start-Sleep -Milliseconds 600
    }
    return $false
}

function Invoke-OpenApp([string]$Name) {
    $null = & docker info 2>&1
    if ($LASTEXITCODE -ne 0) {
        Show-GuiError "Docker Desktop is not running. Please start Docker Desktop first, then double-click DeskPod again."
        exit 1
    }

    $meta = Get-InstanceMeta $Name
    if (-not (Test-Path $meta.EnvFile) -or -not (Test-Path $meta.Singbox)) {
        Show-GuiError "DeskPod instance '$($meta.Name)' is not configured yet. Run windows\setup.bat or windows\chain-setup.bat first."
        exit 1
    }

    $envMap = Read-EnvMap $meta.EnvFile
    $port = if ($envMap["DP_PORT"] -match '^\d+$') { [int]$envMap["DP_PORT"] } else { 3000 }
    $url  = "http://127.0.0.1:$port"

    $running = & docker ps --filter "label=com.docker.compose.project=$($meta.Project)" --filter "label=com.docker.compose.service=desktop" --format "{{.State}}" 2>$null
    if (-not ($running -contains "running")) {
        Write-Info "Starting instance '$($meta.Name)'..."
        Ensure-DataVolume $meta.EnvFile
        Invoke-Compose $meta @("up", "-d")
        Write-Info "Waiting for DeskPod web desktop on $url..."
        [void](Wait-ForDesktopHttp -Port $port -TimeoutSec 25)
    }

    $browser = Find-ChromiumBrowser
    if ($browser) {
        Start-Process -FilePath $browser -ArgumentList @("--app=$url", "--window-size=1440,900")
        Write-Ok "Opened DeskPod '$($meta.Name)' in standalone app window ($url)."
    } else {
        Start-Process $url
        Write-Ok "Opened DeskPod '$($meta.Name)' in default browser ($url)."
    }
}

function Invoke-CreateShortcut([string]$Name) {
    $meta = Require-Instance $Name
    $envMap = Read-EnvMap $meta.EnvFile
    $port = if ($envMap["DP_PORT"]) { $envMap["DP_PORT"] } else { "3000" }

    $desktopDir = [Environment]::GetFolderPath("Desktop")
    if ([string]::IsNullOrWhiteSpace($desktopDir)) {
        $desktopDir = Join-Path $env:USERPROFILE "Desktop"
    }
    $lnkName = if ($meta.Name -eq "default") { "DeskPod.lnk" } else { "DeskPod ($($meta.Name)).lnk" }
    $lnkPath = Join-Path $desktopDir $lnkName
    $psExe   = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    $psScript = Join-Path $ScriptDir "deskpod.ps1"

    $icoPath = Join-Path $ScriptDir "deskpod.ico"
    $iconLoc = if (Test-Path $icoPath) { "$icoPath,0" } else { "$env:SystemRoot\System32\imageres.dll,109" }

    $wsh = New-Object -ComObject WScript.Shell
    $sc  = $wsh.CreateShortcut($lnkPath)
    $sc.TargetPath       = $psExe
    $sc.Arguments        = "-WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File `"$psScript`" app $($meta.Name)"
    $sc.WorkingDirectory = $RootDir
    $sc.Description      = "Launch DeskPod isolated desktop ($($meta.Name)) at http://127.0.0.1:$port"
    $sc.IconLocation     = $iconLoc
    $sc.WindowStyle      = 7
    $sc.Save()

    try {
        Add-Type -Namespace DeskPodWin32 -Name ShellNotify -MemberDefinition '[System.Runtime.InteropServices.DllImport("shell32.dll")] public static extern void SHChangeNotify(int wEventId, int uFlags, System.IntPtr dwItem1, System.IntPtr dwItem2);' -ErrorAction SilentlyContinue
        [DeskPodWin32.ShellNotify]::SHChangeNotify(0x08000000, 0, [IntPtr]::Zero, [IntPtr]::Zero)
    } catch {}

    Write-Ok "Created Desktop shortcut: $lnkPath"
    Write-Info "Double-click it anytime to auto-start DeskPod ($($meta.Name)) and open a standalone window."
}

function Show-Help {
    Write-Host @"
DeskPod Windows CLI (MIT)

Usage: powershell -File windows\deskpod.ps1 <command> [args]

Commands:
  setup [-Auto ...]           Interactive wizard (or -Auto for unattended setup)
  start | up [instance]       Start instance and open browser
  app [instance]              Auto-start instance and open in standalone app window
  shortcut [instance]         Create a Windows Desktop shortcut for one-click launch
  stop | down [inst | --all]  Stop instance (or --all); preserves data volumes
  restart [instance]          Restart instance
  open [instance]             Open instance desktop in default browser
  status | ps                 Show all configured instances and states
  logs [instance] [svc]       Follow container logs
  doctor [instance]           Run proxy, DNS, LAN isolation, and identity self-check
  new [name]                  Create a new isolated multi-instance desktop
  rm <name> [--purge-data]    Remove named instance
  proxy [instance]            Reconfigure upstream proxy
  build [--no-cache]          Build or rebuild desktop image
  update-claude [instance]    Update Claude Code CLI & Claude Desktop inside container
  hostrun-enable [instance]   Enable optional SSH bridge to Windows host
  hostrun-disable [instance]  Disable SSH bridge and restore full isolation
"@
}

$instArg = if ([string]::IsNullOrWhiteSpace($Arg1)) { "default" } else { $Arg1 }

switch ($Command.ToLowerInvariant()) {
    "setup"           { Invoke-Setup }
    "start"           { Invoke-Start $instArg $true }
    "up"              { Invoke-Start $instArg $false }
    "app"             { Invoke-OpenApp $instArg }
    "shortcut"        { Invoke-CreateShortcut $instArg }
    "stop"            { Invoke-Stop $instArg }
    "down"            { Invoke-Stop $instArg }
    "restart"         { Require-Docker; $m = Require-Instance $instArg; Invoke-Compose $m @("restart"); Write-Ok "Restarted '$($m.Name)'." }
    "open"            { $m = Require-Instance $instArg; $e = Read-EnvMap $m.EnvFile; Start-Process "http://127.0.0.1:$($e['DP_PORT'])" }
    "status"          { Invoke-Status }
    "ps"              { Invoke-Status }
    "logs"            { Require-Docker; $m = Require-Instance $instArg; $a = @("logs", "-f", "--tail=100"); if ($Arg2) { $a += $Arg2 }; Invoke-Compose $m $a }
    "doctor"          { Require-Docker; $m = Require-Instance $instArg; Invoke-Compose $m @("exec", "-u", "abc", "desktop", "/usr/local/bin/deskpod-netcheck") }
    "new"             { Invoke-NewInstance $Arg1 }
    "rm"              { Invoke-RemoveInstance $Arg1 $Arg2 }
    "proxy"           { Invoke-ProxyUpdate $instArg }
    "build"           { Require-Docker; $m = Require-Instance "default"; $a = @("build"); if ($Arg1 -eq "--no-cache") { $a += "--no-cache" }; $a += "desktop"; Invoke-Compose $m $a; Write-Ok "Build complete." }
    "update-claude"   { Require-Docker; $m = Require-Instance $instArg; Invoke-Compose $m @("exec", "-u", "abc", "desktop", "/usr/local/bin/deskpod-update-claude") }
    "hostrun-enable"  { Invoke-HostrunEnable $instArg }
    "hostrun-disable" { Invoke-HostrunDisable $instArg }
    "help"            { Show-Help }
    "-h"              { Show-Help }
    "--help"          { Show-Help }
    default           { Write-Err "Unknown command: $Command"; Show-Help; exit 2 }
}
