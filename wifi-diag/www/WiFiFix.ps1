# WiFi driver updater for the HP PC (Realtek RTL8821CE) — one-shot, no persistent access.
# Finds a newer RTL8821CE driver in Windows Update, installs it, uploads the log.

$ErrorActionPreference = 'Continue'
$url = 'https://blog.axkirillov.com/wifi/WiFiFix.ps1'
$logPath = Join-Path ([Environment]::GetFolderPath('Desktop')) 'wifi-driver-fix.txt'
$log = New-Object System.Collections.Generic.List[string]

function Log([string]$m) {
    $line = "$(Get-Date -Format 'HH:mm:ss') $m"
    [void]$log.Add($line)
    Write-Host $line
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "Not elevated - relaunching as Administrator (click Yes on the UAC prompt)..."
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $tmp = Join-Path $env:TEMP 'WiFiFix.ps1'
        (New-Object Net.WebClient).DownloadFile($url, $tmp)
        Start-Process powershell.exe -Verb RunAs -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $tmp)
    } catch {
        Write-Host "Elevation failed: $($_.Exception.Message)"
        Read-Host "Press Enter to close"
    }
    exit
}

$rebootRequired = $false
try {
    Log "=== WiFi driver update ==="
    Log "Date: $(Get-Date)"

    $cs = Get-CimInstance Win32_ComputerSystem
    $bios = Get-CimInstance Win32_BIOS
    $os = Get-CimInstance Win32_OperatingSystem
    Log "Model: $($cs.Manufacturer) $($cs.Model) | BIOS: $($bios.SMBIOSBIOSVersion)"
    Log "OS: $($os.Caption) $($os.Version)"

    function Get-WifiDriverInfo {
        Get-CimInstance Win32_PnPSignedDriver |
            Where-Object { $_.DeviceName -match 'RTL8821|Realtek.*(WLAN|Wireless|802\.11)' } |
            ForEach-Object { "$($_.DeviceName) | version $($_.DriverVersion) | date $($_.DriverDate) | $($_.DriverProviderName)" }
    }

    Log "--- driver before ---"
    $before = @(Get-WifiDriverInfo)
    if ($before.Count -eq 0) { Log "(no Realtek RTL8821CE driver entry found)" }
    $before | ForEach-Object { Log "  $_" }

    Log "--- wireless interface ---"
    (netsh wlan show interfaces) | ForEach-Object {
        if ($_ -match 'Name\s*:|Beschreibung|Description|Status|SSID|BSSID|Funktyp|Radio type|Authentifizierung|Authentication|Verschlüsselung|Cipher|Kanal|Channel|Signal|Empfangsrate|Receive rate|Übertragungsrate|Transmit rate|Physische Adresse|Physical address') {
            Log "  $($_.Trim())"
        }
    }

    Log "--- searching Windows Update for newer driver ---"
    $session = New-Object -ComObject Microsoft.Update.Session
    $searcher = $session.CreateUpdateSearcher()
    try { $searcher.Online = $true } catch {}

    $searchResult = $searcher.Search("IsInstalled=0 and Type='Driver'")
    Log "Driver updates offered by Windows Update: $($searchResult.Updates.Count)"

    $matches = New-Object -ComObject Microsoft.Update.UpdateColl
    for ($i = 0; $i -lt $searchResult.Updates.Count; $i++) {
        $u = $searchResult.Updates.Item($i)
        $title = [string]$u.Title
        $hw = ''
        try { $hw = [string]$u.DriverHardwareID } catch {}
        $isMatch = ($hw -match 'DEV_C821' -or $title -match 'RTL8821|Realtek.*(WLAN|Wireless|Wi-Fi|802\.11)')
        if ($isMatch) {
            Log "MATCH: $title | hw=$hw"
            try { if (-not $u.EulaAccepted) { $u.AcceptEula() } } catch {}
            try { [void]$matches.Add($u) } catch { Log "  could not add update: $($_.Exception.Message)" }
        } else {
            Log "  other driver: $title"
        }
    }

    if ($matches.Count -eq 0) {
        Log "RESULT: no newer RTL8821CE driver offered by Windows Update."
    } else {
        $downloader = $session.CreateUpdateDownloader()
        $downloader.Updates = $matches
        Log "Downloading $($matches.Count) driver update(s)..."
        $dlResult = $downloader.Download()
        Log "Download result: $($dlResult.ResultCode) (2=Succeeded)"

        if ($dlResult.ResultCode -eq 2 -or $dlResult.ResultCode -eq 3) {
            $installer = $session.CreateUpdateInstaller()
            $installer.Updates = $matches
            Log "Installing driver..."
            $instResult = $installer.Install()
            Log "Install result: $($instResult.ResultCode) (2=Succeeded, 3=SucceededWithErrors)"
            $rebootRequired = [bool]$instResult.RebootRequired
            Log "RebootRequired: $rebootRequired"
            try {
                for ($j = 0; $j -lt $instResult.Updates.Count; $j++) {
                    $ur = $instResult.Updates.Item($j)
                    Log "  update: $($ur.Title) -> result $($ur.ResultCode) / reboot $($ur.RebootRequired)"
                }
            } catch {}
        } else {
            Log "Download failed (result $($dlResult.ResultCode))."
        }
    }

    Log "--- driver after ---"
    $after = @(Get-WifiDriverInfo)
    if ($after.Count -eq 0) { Log "(no Realtek RTL8821CE driver entry found)" }
    $after | ForEach-Object { Log "  $_" }
} catch {
    Log "ERROR: $($_.Exception.Message)"
}

# Save + upload the log (retries through the brief Wi-Fi drop during install)
try {
    $logText = ($log -join "`r`n")
    Set-Content -Path $logPath -Value $logText -Encoding UTF8
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $uploadBase = 'https://blog.axkirillov.com/wifi-api/submit'
    $sent = $false
    for ($i = 1; $i -le 20; $i++) {
        try {
            $r = Invoke-WebRequest -Uri "${uploadBase}?name=driver-fix.txt" -Method Post -InFile $logPath -ContentType 'text/plain' -TimeoutSec 30 -UseBasicParsing
            Write-Host "SENT driver-fix.txt : $($r.StatusCode) $($r.Content)"
            $sent = $true
            break
        } catch {
            Write-Host "upload retry $i : $($_.Exception.Message)"
            Start-Sleep -Seconds 3
        }
    }
    if (-not $sent) { Write-Host "Upload failed; log is on Desktop as wifi-driver-fix.txt" }
} catch {
    Write-Host "Could not save/upload log: $($_.Exception.Message)"
}

if ($rebootRequired) {
    Write-Host ""
    Write-Host "Driver installed. The PC will restart in 60 seconds to finish."
    Write-Host "Run 'shutdown /a' in this window to cancel the restart."
    shutdown.exe /r /t 60 /c "Wi-Fi driver updated - restarting in 60 seconds. Run 'shutdown /a' to cancel."
} else {
    Write-Host ""
    Write-Host "Done. No reboot required."
}
