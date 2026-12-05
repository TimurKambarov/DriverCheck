#Requires -Version 5.1
<#
.SYNOPSIS
    Read-only driver / firmware / software update checker for ASUS laptops.

.DESCRIPTION
    Nothing is downloaded or installed. The script only LOOKS and writes a report.

    Sources it checks:
      - Windows Update ............ pending driver + software updates (search only)
      - ASUS support API .......... latest BIOS + official drivers for your model
      - NVIDIA driver lookup ...... latest GeForce Game Ready driver
      - GitHub (seerge/g-helper) .. latest G-Helper release
      - winget .................... apps with newer versions
      - Intel / SSD baseline ...... versions researched manually (see $IntelBaseline,
                                    edit when you re-check; Intel has no public API)
      - Device Manager ............ devices reporting errors

    Output: DriverReport_<yyyy-MM-dd_HHmm>.html next to this script (opens automatically).

.EXAMPLE
    Double-click Run-DriverCheck.cmd
    -- or --
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Check-Updates.ps1
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Check-Updates.ps1 -SkipWindowsUpdate -NoOpen
#>
[CmdletBinding()]
param(
    [switch]$NoOpen,
    [switch]$SkipWindowsUpdate,
    [switch]$SkipWinget,
    [string]$OutDir
)

if (-not $OutDir) { $OutDir = $PSScriptRoot }
if (-not $OutDir) { $OutDir = (Get-Location).Path }
$ErrorActionPreference = 'Continue'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
$UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) DriverCheck/1.0'

# =====================================================================================
#  BASELINES & NOTES
# =====================================================================================
# Date (yyyy-MM-dd) when the baseline versions below were last checked by hand.
# Update it together with the version numbers. After $BaselineMaxAgeDays the Intel/SSD rows
# stop saying "up to date" (they become "check") because the baseline may be outdated.
$BaselineDate = '2026-12-05'
$BaselineMaxAgeDays = 90

$IntelBaseline = @(
    [pscustomobject]@{
        Name = 'Intel UHD Graphics (iGPU)'; Match = '^Intel\(R\) (UHD|Iris)'
        Latest = '32.0.101.7095'; Date = '2026-12-04'; IfOlder = 'optional'
        Summary = 'Driver for the integrated GPU. It draws the desktop on battery and in G-Helper Eco mode. Newer versions fix bugs and improve stability. ASUS''s own package is usually older than Intel''s, which is fine.'
        Link = 'https://www.intel.com/content/www/us/en/download/864990/intel-11th-14th-gen-processor-graphics-windows.html'
    }
    [pscustomobject]@{
        Name = 'Intel Wi-Fi'; Match = '^Intel\(R\) Wi-Fi'
        Latest = '24.80.0'; Date = '2026-10-20'; IfOlder = 'update'
        Summary = 'Wi-Fi adapter driver. Updates fix disconnects and speed issues and patch Wi-Fi security vulnerabilities.'
        Link = 'https://www.intel.com/content/www/us/en/download/19351/intel-wireless-wi-fi-drivers-for-windows-10-and-windows-11.html'
    }
    [pscustomobject]@{
        Name = 'Intel Bluetooth'; Match = '^Intel\(R\) Wireless Bluetooth'
        Latest = '24.80.0.2'; Date = '2026-10-20'; IfOlder = 'update'
        Summary = 'Bluetooth driver (headphones, mice, controllers). Updates improve audio stability and pairing and fix security issues. Intel recommends keeping Wi-Fi and Bluetooth on the same release.'
        Link = 'https://www.intel.com/content/www/us/en/download/18649/intel-wireless-bluetooth-drivers-for-windows-10-and-windows-11.html'
    }
    [pscustomobject]@{
        Name = 'Intel Management Engine'; Match = 'Management Engine Interface'
        Latest = $null; Date = $null; IfOlder = 'check'
        Summary = 'Driver for the Intel ME, a small controller in the chipset. Intel''s ME updates often include security fixes. There is no reliable way to check the latest version automatically, so let Intel Driver & Support Assistant check it.'
        Link = 'https://www.intel.com/content/www/us/en/download/682431/intel-management-engine-drivers-for-windows-10-and-windows-11.html'
    }
    [pscustomobject]@{
        Name = 'Intel Ethernet'; Match = '^Intel\(R\) Ethernet'
        Latest = $null; Date = $null; IfOlder = 'info'
        Summary = 'Wired LAN port. Only matters if you use a network cable. Intel DSA will offer a newer version if one exists.'
        Link = 'https://www.intel.com/content/www/us/en/support/intel-driver-support-assistant.html'
    }
)

$SsdBaseline = @(
    [pscustomobject]@{
        Match = 'SSDPEKNU'; Latest = '003C'; Name = 'Intel/Solidigm 670p'
        Summary = 'SSD firmware. 003C is the latest generic 670p firmware. ASUS ships this drive as an OEM part, so check first that Solidigm Storage Tool offers the update for your drive. Back up first and keep the charger plugged in. Interrupting a firmware update can break the drive.'
        Link = 'https://www.solidigm.com/support-page/drivers-downloads/ka-00085.html'
    }
)

# Short notes for specific versions, keyed 'Component|Version'
$Notes = @{
    'NVIDIA|621.47' = 'Dec 1, 2026: fixes a sleep/wake failure on some gaming laptops and adds Path of Exile 2 support. It also includes the 621.40 fix for an SSD write bug reported on earlier R620 drivers.'
    'BIOS|320'      = 'ASUS publishes 320 only as an EZ Flash package (no Windows .exe installer), and ASUS posts no changelog. BIOS updates usually include Intel CPU microcode / security fixes and stability fixes.'
}

# Apps where updating matters for security (pattern on winget Id -> note + link)
$AppNotes = @(
    @{ Id = '^RARLab\.WinRAR$'; Status = 'update'; Note = 'Versions before 7.13 have actively exploited path-traversal bugs (CVE-2025-6218, CVE-2025-8088). Opening a malicious archive can plant malware. Update now.'; Link = 'https://nvd.nist.gov/vuln/detail/CVE-2025-8088' }
    @{ Id = '^Git\.Git$'; Status = 'update'; Note = 'Git for Windows releases regularly patch security issues (malicious repos, credential leaks).'; Link = 'https://github.com/git-for-windows/git/releases' }
    @{ Id = '^Python\.Python\.3\.(8|9|10)$'; Status = 'update'; Note = 'This Python branch is end-of-life (no more security fixes). Uninstall it if nothing needs it, or move to 3.13/3.14.'; Link = 'https://devguide.python.org/versions/' }
    @{ Id = '^Microsoft\.DotNet\..*\.(5|6|7)$'; Status = 'update'; Note = 'This .NET version is out of support (no security patches). Uninstall it unless an old app needs it.'; Link = 'https://dotnet.microsoft.com/en-us/platform/support/policy/dotnet-core' }
    @{ Id = '^Docker\.DockerDesktop$'; Status = 'update'; Note = 'Docker Desktop updates often fix container-escape and other security bugs.'; Link = 'https://docs.docker.com/desktop/release-notes/' }
    @{ Id = '^Logitech\.GHUB$'; Status = 'optional'; Note = 'Mouse/keyboard software. Updates add device support and fixes. G HUB usually updates itself.'; Link = 'https://support.logi.com/hc/en-us/articles/360025298133' }
    @{ Id = '^Microsoft\.WSL$'; Status = 'optional'; Note = 'Windows Subsystem for Linux. A major version jump, so read the release notes first.'; Link = 'https://github.com/microsoft/WSL/releases' }
)

# =====================================================================================
#  HELPERS
# =====================================================================================
function Step($msg) { Write-Host "==> $msg" -ForegroundColor Cyan }
function Enc($s) { if ($null -eq $s) { '' } else { [System.Net.WebUtility]::HtmlEncode([string]$s) } }
function EncMulti($v) {
    if ($null -eq $v) { return '' }
    (@($v) | ForEach-Object { Enc $_ }) -join '<br>'
}
function To-Version($s) {
    if (-not $s) { return $null }
    $m = [regex]::Match([string]$s, '\d+(\.\d+){0,3}')
    if (-not $m.Success) { return $null }
    $v = $m.Value; if ($v -notmatch '\.') { $v += '.0' }
    try { return [version]$v } catch { return $null }
}
# -1 = installed older, 0 = same, 1 = installed newer, $null = can't tell
function Compare-Ver($installed, $latest) {
    $a = To-Version $installed; $b = To-Version $latest
    if ($a -and $b) { return [math]::Sign($a.CompareTo($b)) }
    return $null
}
function Get-Json($url) {
    try { return Invoke-RestMethod -Uri $url -UserAgent $UA -TimeoutSec 30 -ErrorAction Stop }
    catch { Write-Warning "Request failed: $url ($($_.Exception.Message))"; return $null }
}

$Rows = New-Object System.Collections.Generic.List[object]
function Add-Row {
    param($Category, $Component, $Installed, $Latest, $Status, $Summary, $Link, $LinkText = 'Learn more')
    $Rows.Add([pscustomobject]@{
        Category = $Category; Component = $Component; Installed = $Installed; Latest = $Latest
        Status = $Status; Summary = $Summary; Link = $Link; LinkText = $LinkText })
}

# =====================================================================================
#  1. SYSTEM INVENTORY
# =====================================================================================
Step 'Collecting hardware and driver inventory...'
$cs      = Get-CimInstance Win32_ComputerSystem
$bios    = Get-CimInstance Win32_BIOS
$os      = Get-CimInstance Win32_OperatingSystem
$cpu     = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim()
$gpus    = @(Get-CimInstance Win32_VideoController)
$disks   = @(Get-PhysicalDisk -ErrorAction SilentlyContinue)
$drivers = @(Get-CimInstance Win32_PnPSignedDriver | Where-Object { $_.DeviceName })
function Find-Driver($pattern) { $drivers | Where-Object { $_.DeviceName -match $pattern } | Select-Object -First 1 }

$secureBoot = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\State' -ErrorAction SilentlyContinue).UEFISecureBootEnabled
$ramGB = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)

$biosRaw = [string]$bios.SMBIOSBIOSVersion
$asusModel = $null; $biosNum = $null
if ($biosRaw -match '^([A-Z0-9]+)\.(\d+)$') { $asusModel = $Matches[1]; $biosNum = $Matches[2] }
elseif ($cs.Model -match '([A-Z]{2,}\d{3,}[A-Z0-9]*)') { $asusModel = $Matches[1] }

# =====================================================================================
#  2. WINDOWS UPDATE (search only)
# =====================================================================================
$wu = @()
if (-not $SkipWindowsUpdate) {
    Step 'Searching Windows Update (can take 1-3 minutes, nothing is installed)...'
    try {
        $session  = New-Object -ComObject Microsoft.Update.Session
        $searcher = $session.CreateUpdateSearcher()
        $res = $searcher.Search('IsInstalled=0 and IsHidden=0')
        foreach ($u in $res.Updates) {
            $wu += [pscustomobject]@{
                Title = $u.Title
                Type  = $(if ($u.Type -eq 2) { 'Driver' } else { 'Software' })
                Desc  = $u.Description
                Url   = $(if ($u.SupportUrl) { $u.SupportUrl } else { 'https://www.catalog.update.microsoft.com/Search.aspx?q=' + [uri]::EscapeDataString($u.Title) })
            }
        }
    } catch { Write-Warning "Windows Update search failed: $($_.Exception.Message)" }
}

# =====================================================================================
#  3. ASUS: BIOS + official driver list
# =====================================================================================
$asusDrivers = @()
$asusSupportUrl = 'https://www.asus.com/support/'
if ($asusModel) {
    $asusSupportUrl = "https://www.asus.com/supportonly/$asusModel/helpdesk_bios/"
    Step "Checking ASUS support site for $asusModel..."
    $b = Get-Json "https://rog.asus.com/support/webapi/product/GetPDBIOS?website=global&model=$asusModel&cpu=$asusModel"
    $biosFiles = @()
    if ($b -and $b.Result) {
        foreach ($o in $b.Result.Obj) { foreach ($f in $o.Files) {
            $biosFiles += [pscustomobject]@{ Type = $o.Name; Version = [string]$f.Version; Date = $f.ReleaseDate; Url = $f.DownloadUrl.Global }
        } }
    }
    if ($biosFiles.Count -gt 0) {
        $latestB = $biosFiles | Sort-Object { [int](($_.Version -replace '\D', '') + '0') } -Descending | Select-Object -First 1
        $kinds = ($biosFiles | Where-Object { $_.Version -eq $latestB.Version } | ForEach-Object { $_.Type }) -join ', '
        $st = 'ok'
        if ($biosNum -and ([int]$biosNum -lt [int]($latestB.Version -replace '\D', ''))) { $st = 'update' }
        $sum = "BIOS $($latestB.Version) ($($latestB.Date)) is out (ASUS package: $kinds). "
        if ($Notes.ContainsKey("BIOS|$($latestB.Version)")) { $sum += $Notes["BIOS|$($latestB.Version)"] + ' ' }
        if ($st -eq 'update') { $sum += 'How to: copy the .zip contents to a FAT32 USB stick, plug in the charger, open BIOS (F2 at boot), then Advanced > ASUS EZ Flash. Or use G-Helper > Updates.' }
        Add-Row 'Firmware' "BIOS ($asusModel)" $biosRaw $latestB.Version $st $sum $asusSupportUrl 'ASUS BIOS page'
    } else {
        Add-Row 'Firmware' "BIOS ($asusModel)" $biosRaw '?' 'check' 'Could not reach the ASUS API. Check the ASUS support page manually.' $asusSupportUrl 'ASUS BIOS page'
    }

    $d = Get-Json "https://rog.asus.com/support/webapi/product/GetPDDrivers?website=global&model=$asusModel&cpu=$asusModel&osid=52"
    # Map ASUS category -> regex for the matching installed device
    $asusMap = @{
        'Audio' = 'C-Media\(R\) Audio|Realtek.*Audio|Smart Sound|Cirrus'
        'Pointing Device' = 'Precision Touchpad|TouchPad'
        'Bluetooth' = '^Intel\(R\) Wireless Bluetooth'
        'Networking' = '^Intel\(R\) Ethernet'
        'Chipset' = 'Intel\(R\) SMBus'
        'Graphics' = 'NVIDIA GeForce'
        'Wireless' = '^Intel\(R\) Wi-Fi'
    }
    if ($d -and $d.Result) {
        foreach ($o in $d.Result.Obj) {
            $f = $o.Files | Select-Object -First 1
            if (-not $f) { continue }
            $inst = $null
            if ($asusMap.ContainsKey($o.Name)) {
                $m = Find-Driver $asusMap[$o.Name]
                if ($m) { $inst = $m.DriverVersion }
            }
            $asusDrivers += [pscustomobject]@{ Category = $o.Name; Title = $f.Title; Version = $f.Version; Date = $f.ReleaseDate; Installed = $inst }
        }
    }
}

# ASUS-specific drivers worth a row
$sci = Find-Driver 'ASUS System Control Interface'
if ($sci) {
    $wuSci = $wu | Where-Object { $_.Title -match 'ASUSTeK.*System' } | Select-Object -First 1
    if ($wuSci) {
        $newV = [regex]::Match($wuSci.Title, '\(([\d\.]+)\)').Groups[1].Value
        Add-Row 'ASUS' 'ASUS System Control Interface' $sci.DriverVersion $newV 'update' 'Core ASUS driver that G-Helper uses for fan curves, performance modes and keyboard hotkeys. Windows Update has a newer version. Install it from Settings > Windows Update > Advanced options > Optional updates.' 'https://github.com/seerge/g-helper/wiki/Requirements'
    } else {
        Add-Row 'ASUS' 'ASUS System Control Interface' $sci.DriverVersion $sci.DriverVersion 'ok' 'Core ASUS driver that G-Helper uses for fan curves, performance modes and hotkeys. It updates through Windows Update.' 'https://github.com/seerge/g-helper/wiki/Requirements'
    }
}

# =====================================================================================
#  4. NVIDIA
# =====================================================================================
$nv = $gpus | Where-Object { $_.Name -match 'NVIDIA' } | Select-Object -First 1
if ($nv) {
    Step 'Checking NVIDIA for the latest Game Ready driver...'
    $digits = ($nv.DriverVersion -replace '\.', '')
    $last5 = $digits.Substring($digits.Length - 5)
    $nvInstalled = '{0}.{1}' -f $last5.Substring(0, 3), $last5.Substring(3)
    # psid 123 / pfid 938 = GeForce RTX 30 series (notebooks). The Game Ready version is the same for all GeForce cards.
    $r = Get-Json 'https://gfwsl.geforce.com/services_toolkit/services/com/nvidia/services/AjaxDriverService.php?func=DriverManualLookup&psid=123&pfid=938&osID=57&languageCode=1033&isWHQL=1&dch=1&upCRD=0&sort1=0&numberOfResults=1'
    if ($r -and $r.IDS) {
        $info = $r.IDS[0].downloadInfo
        $nvLatest = [string]$info.Version
        $cmp = Compare-Ver $nvInstalled $nvLatest
        $st = 'ok'; if ($cmp -lt 0) { $st = 'update' }
        $sum = "$($nv.Name). The Game Ready driver brings game optimizations, bug fixes and security fixes. Update with the NVIDIA app, or download it and pick 'Custom > Clean installation' if you have problems."
        if ($Notes.ContainsKey("NVIDIA|$nvLatest")) { $sum = $Notes["NVIDIA|$nvLatest"] + ' ' + $sum }
        $link = 'https://www.nvidia.com/en-us/geforce/drivers/'
        if ($info.DetailsURL) { $link = [uri]::UnescapeDataString([string]$info.DetailsURL) }
        Add-Row 'GPU' 'NVIDIA GPU driver' "$nvInstalled ($($nv.DriverVersion))" "$nvLatest ($([uri]::UnescapeDataString([string]$info.ReleaseDateTime)))" $st $sum $link 'Release details'
    } else {
        Add-Row 'GPU' 'NVIDIA GPU driver' $nvInstalled '?' 'check' 'Could not reach NVIDIA. Check the NVIDIA app or the drivers page.' 'https://www.nvidia.com/en-us/geforce/drivers/'
    }
}

# =====================================================================================
#  5. INTEL (baseline) + OEM-tuned Intel components + SSD firmware
# =====================================================================================
Step 'Comparing Intel drivers and SSD firmware with the baseline...'

# Newest release date among the baseline drivers (computed, nothing to maintain by hand)
$newestBaseline = $IntelBaseline | Where-Object { $_.Date } | Sort-Object Date -Descending | Select-Object -First 1 -ExpandProperty Date

# Is the hand-researched baseline too old to trust an "up to date" answer?
$baselineStale = $false; $baselineAge = $null
try {
    $bd = [datetime]::ParseExact($BaselineDate, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
    $baselineAge = [int]((Get-Date) - $bd).TotalDays
    if ($baselineAge -gt $BaselineMaxAgeDays) { $baselineStale = $true }
} catch { $baselineStale = $true }
$staleNote = ''
if ($baselineStale) { $staleNote = ' Note: the built-in version list is old, so a newer version may exist. Check the link to be sure.' }

foreach ($bl in $IntelBaseline) {
    $d = Find-Driver $bl.Match
    if (-not $d) { continue }
    if ($bl.Latest) {
        $cmp = Compare-Ver $d.DriverVersion $bl.Latest
        $st = $bl.IfOlder
        if ($null -ne $cmp -and $cmp -ge 0) { $st = 'ok'; if ($baselineStale) { $st = 'check' } }
        $latest = "$($bl.Latest) ($($bl.Date))"
    } else { $st = $bl.IfOlder; $latest = 'Check with Intel DSA' }
    $blSummary = $bl.Summary; if ($bl.Latest) { $blSummary += $staleNote }
    Add-Row 'Intel' $d.DeviceName $d.DriverVersion $latest $st $blSummary $bl.Link
}

$oemPatterns = 'Dynamic Tuning Technology$', 'RST VMD Controller', 'Serial IO I2C', 'HID Event Filter', 'Intel\(R\) SMBus', 'GNA Scoring'
$oemLines = foreach ($p in $oemPatterns) { $x = Find-Driver $p; if ($x) { "$($x.DeviceName): $($x.DriverVersion)" } }
if ($oemLines) {
    Add-Row 'Intel' 'Intel platform drivers (ASUS-tuned)' $oemLines 'Keep ASUS versions' 'info' 'Chipset, storage (RST/VMD), Serial IO, power/thermal (Dynamic Tuning) drivers. ASUS tunes these for your laptop. Newer generic Intel versions rarely help and can break sleep, fans or booting (RST). Only update them from ASUS or if you have a specific problem. Skip them if Intel DSA offers them.' 'https://www.intel.com/content/www/us/en/support/articles/000005533/software/chipset-software.html' 'Intel chipset INF FAQ'
}

foreach ($disk in $disks) {
    foreach ($sb in $SsdBaseline) {
        if ($disk.FriendlyName -match $sb.Match) {
            $a = [int](($disk.FirmwareVersion -replace '\D', '') + '0'); $bv = [int](($sb.Latest -replace '\D', '') + '0')
            $st = 'ok'; if ($baselineStale) { $st = 'check' }
            if ($a -lt $bv) { $st = 'optional' }
            Add-Row 'Storage' "SSD firmware - $($disk.FriendlyName)" $disk.FirmwareVersion $sb.Latest $st ($sb.Summary + $staleNote) $sb.Link 'Solidigm Storage Tool'
        }
    }
}

# =====================================================================================
#  6. G-HELPER
# =====================================================================================
Step 'Checking G-Helper on GitHub...'
$ghPath = $null
$proc = Get-Process -Name GHelper -ErrorAction SilentlyContinue | Where-Object { $_.Path } | Select-Object -First 1
if ($proc) { $ghPath = $proc.Path }
if (-not $ghPath) {
    $cands = @("${env:ProgramFiles(x86)}\ASUS\GHelper.exe", "$env:ProgramFiles\GHelper\GHelper.exe", "$env:USERPROFILE\Downloads\GHelper.exe",
               "$env:USERPROFILE\Desktop\GHelper.exe", "$env:LOCALAPPDATA\GHelper\GHelper.exe")
    $ghPath = $cands | Where-Object { Test-Path $_ } | Select-Object -First 1
}
$ghInstalled = $null
if ($ghPath) { $ghInstalled = (Get-Item $ghPath).VersionInfo.FileVersion }
$rel = Get-Json 'https://api.github.com/repos/seerge/g-helper/releases/latest'
if ($rel) {
    $ghLatest = [string]$rel.tag_name
    $heads = ([regex]::Matches([string]$rel.body, '(?m)^#{2,3}\s*(.+?)\s*$') | ForEach-Object { ($_.Groups[1].Value -replace '\[|\]\(.*?\)|\]', '').Trim() }) | Select-Object -First 8
    $highlights = ($heads | ForEach-Object { ($_ -replace '[^\p{L}\p{N}\s\-/&,\.]', '').Trim() } | Where-Object { $_ }) -join '; '
    $st = 'ok'
    if (-not $ghInstalled) { $st = 'check'; $ghInstalled = 'not found' }
    elseif ((Compare-Ver $ghInstalled $ghLatest) -lt 0) { $st = 'update' }
    $sum = "Lightweight replacement for Armoury Crate (performance modes, fans, GPU modes, keyboard light). Release $ghLatest ($(([datetime]$rel.published_at).ToString('yyyy-MM-dd'))). Highlights: $highlights. To update: G-Helper > Updates, or download the new GHelper.exe and replace the old one."
    Add-Row 'Software' 'G-Helper' $ghInstalled $ghLatest $st $sum $rel.html_url 'Release notes'
} else {
    Add-Row 'Software' 'G-Helper' $ghInstalled '?' 'check' 'Could not reach GitHub.' 'https://github.com/seerge/g-helper/releases'
}

# =====================================================================================
#  7. WINGET
# =====================================================================================
$apps = @(); $wingetRaw = $null
if (-not $SkipWinget -and (Get-Command winget -ErrorAction SilentlyContinue)) {
    Step 'Asking winget for app updates...'
    # winget prints in the console's code page, so keep the default decoding
    $wingetRaw = (& winget upgrade --include-unknown --accept-source-agreements --disable-interactivity 2>$null) | Out-String
    $lines = $wingetRaw -split "`r?`n" | ForEach-Object { ($_ -split "`r")[-1] }
    $colId = -1
    foreach ($ln in $lines) {
        if ($ln -match '\bName\b.*\bId\b.*\bVersion\b.*\bAvailable\b') {
            $colId = [regex]::Match($ln, '\bId\b').Index; $colVer = [regex]::Match($ln, '\bVersion\b').Index
            $colAv = [regex]::Match($ln, '\bAvailable\b').Index; $colSrc = [regex]::Match($ln, '\bSource\b').Index
            continue
        }
        if ($colId -lt 0 -or $ln -match '^-{5,}' -or $ln.Length -le $colAv) { continue }
        if ($ln -match '^\d+ (upgrades?|package)') { $colId = -1; continue }
        $name = $ln.Substring(0, $colId).Trim()
        $id   = $ln.Substring($colId, $colVer - $colId).Trim()
        $ver  = $ln.Substring($colVer, $colAv - $colVer).Trim()
        if ($colSrc -gt $colAv -and $ln.Length -gt $colSrc) { $av = $ln.Substring($colAv, $colSrc - $colAv).Trim() } else { $av = $ln.Substring($colAv).Trim() }
        if ($id -and $av -and $id -notmatch '\s') {
            $apps += [pscustomobject]@{ Name = $name; Id = $id; Installed = $ver; Available = $av }
        }
    }
    foreach ($a in $apps) {
        $st = 'optional'; $note = 'Regular update. Run: winget upgrade --id ' + $a.Id; $link = "https://winstall.app/apps/$($a.Id)"
        foreach ($n in $AppNotes) {
            if ($a.Id -match $n.Id) { $st = $n.Status; $note = $n.Note + ' Run: winget upgrade --id ' + $a.Id; $link = $n.Link; break }
        }
        Add-Row 'Apps (winget)' $a.Name $a.Installed $a.Available $st $note $link
    }
}

# Windows Update rows
foreach ($u in $wu) {
    $st = 'optional'
    if ($u.Type -eq 'Software' -or $u.Title -match 'ASUSTeK') { $st = 'update' }
    $desc = [string]$u.Desc; if ($desc.Length -gt 220) { $desc = $desc.Substring(0, 220) + '...' }
    if ($u.Type -eq 'Driver') { $desc = 'Optional driver from Windows Update. Install via Settings > Windows Update > Advanced options > Optional updates. ' + $desc }
    Add-Row 'Windows Update' $u.Title $u.Type 'Pending' $st $desc $u.Url 'Details'
}

# =====================================================================================
#  8. DEVICE HEALTH
# =====================================================================================
Step 'Checking Device Manager for problem devices...'
$codeText = @{ 1 = 'Not configured correctly'; 3 = 'Driver may be corrupted'; 10 = 'Device cannot start'; 12 = 'Not enough resources';
               18 = 'Reinstall the drivers'; 19 = 'Registry problem'; 22 = 'Device is disabled'; 28 = 'No driver installed';
               31 = 'Driver failed to load'; 39 = 'Driver corrupted or missing'; 43 = 'Stopped after reporting problems'; 45 = 'Not connected' }
$bad = Get-CimInstance Win32_PnPEntity | Where-Object { $_.ConfigManagerErrorCode -ne 0 -and $_.ConfigManagerErrorCode -ne 45 }
foreach ($p in $bad) {
    $c = [int]$p.ConfigManagerErrorCode
    $txt = $codeText[$c]; if (-not $txt) { $txt = 'Error' }
    $hint = 'Open Device Manager, right-click the device > Properties to see details.'
    if ($p.PNPDeviceID -like 'BTHENUM*') { $hint = 'A paired Bluetooth device that fails to start, usually an old pairing. Remove it in Settings > Bluetooth & devices and pair it again, or just remove it if you no longer use it.' }
    if ($c -eq 22) { $hint = 'Disabled on purpose (by you or its app). Ignore it unless you need it.' }
    $st = 'check'; if ($c -eq 22) { $st = 'info' }
    Add-Row 'Device health' $p.Name "Code $c" $txt $st $hint 'https://learn.microsoft.com/en-us/windows-hardware/drivers/install/device-manager-error-messages' 'Error codes'
}

# ASUS background services next to G-Helper
$asusSvcs = @(Get-Service -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^(Asus|ASUS)' -and $_.Status -eq 'Running' })
$armoury = Get-Process -Name 'ArmouryCrate*' -ErrorAction SilentlyContinue

# =====================================================================================
#  9. HTML REPORT
# =====================================================================================
Step 'Writing HTML report...'
$order = @{ 'update' = 0; 'check' = 1; 'optional' = 2; 'info' = 3; 'ok' = 4 }
$label = @{ 'update' = 'Update recommended'; 'check' = 'Check manually'; 'optional' = 'Optional'; 'info' = 'Info'; 'ok' = 'Up to date' }
$counts = @{}; foreach ($k in $label.Keys) { $counts[$k] = @($Rows | Where-Object { $_.Status -eq $k }).Count }

$gpuText = ($gpus | ForEach-Object { $_.Name }) -join ' + '
$diskText = ($disks | ForEach-Object { "$($_.FriendlyName) (fw $($_.FirmwareVersion))" }) -join ', '
$sbText = 'Unknown'; if ($secureBoot -eq 1) { $sbText = 'On' } elseif ($secureBoot -eq 0) { $sbText = 'Off' }
$now = Get-Date

$sb = New-Object System.Text.StringBuilder
function W($s) { [void]$sb.AppendLine($s) }

W @"
<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Driver Update Report</title>
<style>
:root{--bg:#f6f7f9;--card:#fff;--fg:#1d2330;--muted:#5d6675;--line:#e3e6eb;--accent:#2f6fdf;
--update:#c2410c;--update-bg:#fdeee5;--check:#1d4ed8;--check-bg:#e6edfd;--optional:#8a6a00;--optional-bg:#fbf3d6;
--info:#555f6e;--info-bg:#eceef2;--ok:#1f7a3f;--ok-bg:#e3f4e8}
@media (prefers-color-scheme:dark){:root{--bg:#14171c;--card:#1c2027;--fg:#e6e9ee;--muted:#9aa3b2;--line:#2c323c;--accent:#6ea0ff;
--update:#ff9a62;--update-bg:#3a2419;--check:#8fb1ff;--check-bg:#1d2a45;--optional:#e6c55a;--optional-bg:#352e14;
--info:#b3bbc8;--info-bg:#2a2f37;--ok:#6fd492;--ok-bg:#17301f}}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--fg);font:14px/1.5 "Segoe UI",system-ui,sans-serif}
.wrap{max-width:1250px;margin:0 auto;padding:24px 16px 60px}
h1{font-size:24px;margin:0 0 4px}h2{font-size:17px;margin:32px 0 10px}.muted{color:var(--muted)}
.card{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:14px 16px}
.sys{display:grid;grid-template-columns:repeat(auto-fit,minmax(230px,1fr));gap:8px 20px;margin-top:14px}
.sys div b{display:block;font-size:12px;color:var(--muted);font-weight:600;text-transform:uppercase;letter-spacing:.03em}
.chips{display:flex;flex-wrap:wrap;gap:8px;margin:18px 0 6px}
.chip{border:1px solid var(--line);background:var(--card);color:var(--fg);border-radius:999px;padding:6px 12px;cursor:pointer;font:inherit}
.chip.active{outline:2px solid var(--accent)}
.badge{display:inline-block;white-space:nowrap;border-radius:6px;padding:2px 8px;font-size:12px;font-weight:600}
.s-update{color:var(--update);background:var(--update-bg)}.s-check{color:var(--check);background:var(--check-bg)}
.s-optional{color:var(--optional);background:var(--optional-bg)}.s-info{color:var(--info);background:var(--info-bg)}.s-ok{color:var(--ok);background:var(--ok-bg)}
.tbl{overflow-x:auto;background:var(--card);border:1px solid var(--line);border-radius:10px}
table{border-collapse:collapse;width:100%;min-width:900px}th,td{text-align:left;vertical-align:top;padding:9px 12px;border-bottom:1px solid var(--line)}
th{font-size:12px;color:var(--muted);text-transform:uppercase;letter-spacing:.03em;background:var(--card);position:sticky;top:0}
tr:last-child td{border-bottom:0}td.v{font-family:Consolas,monospace;font-size:13px;white-space:nowrap}
td.sum{max-width:520px}a{color:var(--accent)}code{font-family:Consolas,monospace;font-size:12.5px;background:var(--info-bg);padding:1px 5px;border-radius:4px}
.cat{font-size:12px;color:var(--muted)}details{margin-top:10px}summary{cursor:pointer;color:var(--accent)}
.tips{display:grid;grid-template-columns:repeat(auto-fit,minmax(300px,1fr));gap:12px}.tips h3{margin:0 0 4px;font-size:15px}.tips p{margin:0 0 6px}
</style></head><body><div class="wrap">
<h1>Driver &amp; Software Update Report</h1>
<div class="muted">Generated $(Enc $now.ToString('yyyy-MM-dd HH:mm')) by Check-Updates.ps1. Read-only check: nothing was installed. Intel/SSD version list last checked by hand on $(Enc $BaselineDate); newest driver in it was released $(Enc $newestBaseline).</div>
$(if ($baselineStale) { '<div class="card" style="margin-top:10px;border-color:var(--update)"><b>The built-in Intel/SSD version list is out of date.</b> Those rows show "Check manually" instead of "Up to date". Use the links to see the latest versions.</div>' })
<div class="card sys">
<div><b>Laptop</b>$(Enc $cs.Model)</div><div><b>BIOS</b>$(Enc $biosRaw) ($(Enc ($bios.ReleaseDate.ToString('yyyy-MM-dd'))))</div>
<div><b>CPU</b>$(Enc $cpu)</div><div><b>GPU</b>$(Enc $gpuText)</div>
<div><b>RAM</b>$ramGB GB</div><div><b>Storage</b>$(Enc $diskText)</div>
<div><b>Windows</b>$(Enc $os.Caption) (build $(Enc $os.BuildNumber))</div><div><b>Secure Boot</b>$sbText</div>
</div>
<div class="chips" id="chips">
<button class="chip active" data-f="all">All ($($Rows.Count))</button>
"@
foreach ($k in ($order.Keys | Sort-Object { $order[$_] })) {
    if ($counts[$k] -gt 0) { W "<button class=""chip"" data-f=""$k""><span class=""badge s-$k"">$($label[$k])</span> $($counts[$k])</button>" }
}
W '</div><div class="muted" style="margin-bottom:8px">Tip: click a filter. Rows are sorted by priority.</div>'

$catOrder = @('Firmware', 'GPU', 'Intel', 'ASUS', 'Storage', 'Software', 'Windows Update', 'Device health', 'Apps (winget)')
foreach ($cat in $catOrder) {
    $rs = @($Rows | Where-Object { $_.Category -eq $cat } | Sort-Object { $order[$_.Status] })
    if ($rs.Count -eq 0) { continue }
    $title = @{ 'Firmware' = 'BIOS / firmware'; 'GPU' = 'Graphics (NVIDIA)'; 'Intel' = 'Intel drivers (iGPU, Wi-Fi, Bluetooth, platform)'; 'ASUS' = 'ASUS drivers';
                'Storage' = 'Storage'; 'Software' = 'G-Helper'; 'Windows Update' = 'Pending in Windows Update'; 'Device health' = 'Device health (Device Manager)'; 'Apps (winget)' = 'Installed apps with updates (winget)' }[$cat]
    W "<h2>$(Enc $title)</h2><div class=""tbl""><table><thead><tr><th>Component</th><th>Installed</th><th>Latest</th><th>Status</th><th>Summary</th><th>More</th></tr></thead><tbody>"
    foreach ($r in $rs) {
        $sumHtml = (Enc $r.Summary) -replace 'Run: (winget upgrade --id \S+)', 'Run: <code>$1</code>'
        W "<tr data-s=""$($r.Status)""><td>$(Enc $r.Component)</td><td class=""v"">$(EncMulti $r.Installed)</td><td class=""v"">$(EncMulti $r.Latest)</td><td><span class=""badge s-$($r.Status)"">$($label[$r.Status])</span></td><td class=""sum"">$sumHtml</td><td><a href=""$(Enc $r.Link)"" target=""_blank"" rel=""noopener"">$(Enc $r.LinkText)</a></td></tr>"
    }
    W '</tbody></table></div>'
}

if ($asusDrivers.Count -gt 0) {
    W "<details><summary>ASUS's official driver list for $(Enc $asusModel) (for reference)</summary><div class=""tbl"" style=""margin-top:8px""><table><thead><tr><th>Category</th><th>Package</th><th>ASUS version</th><th>Released</th><th>Installed</th></tr></thead><tbody>"
    foreach ($a in $asusDrivers) { W "<tr><td>$(Enc $a.Category)</td><td>$(Enc $a.Title)</td><td class=""v"">$(Enc $a.Version)</td><td class=""v"">$(Enc $a.Date)</td><td class=""v"">$(Enc $a.Installed)</td></tr>" }
    W "</tbody></table></div><p class=""muted"">ASUS often publishes older versions than Intel/NVIDIA. If your installed version is newer than ASUS's, that's fine.</p></details>"
}

# ---------- Recommendations ----------
W '<h2>Recommended tools &amp; tips</h2><div class="tips">'
W '<div class="card"><h3>Intel Driver &amp; Support Assistant</h3><p>Intel''s official tool. It finds Wi-Fi, Bluetooth, iGPU and ME updates for your hardware. Install those, but <b>skip</b> chipset, RST, Serial IO and Dynamic Tuning drivers (keep ASUS''s versions).</p><a href="https://www.intel.com/content/www/us/en/support/intel-driver-support-assistant.html" target="_blank">intel.com/dsa</a></div>'
W '<div class="card"><h3>NVIDIA app</h3><p>Replaces GeForce Experience. It notifies you about new drivers and can do clean installs. For a lighter setup, download drivers manually and choose <i>Custom &gt; Clean installation</i>.</p><a href="https://www.nvidia.com/en-us/software/nvidia-app/" target="_blank">nvidia.com/nvidia-app</a></div>'
W '<div class="card"><h3>G-Helper &gt; Updates</h3><p>The <b>Updates</b> button in G-Helper lists ASUS BIOS and drivers for your exact model, with direct download links. It''s the easiest way to keep the ASUS parts current.</p><a href="https://github.com/seerge/g-helper#-faq" target="_blank">G-Helper FAQ</a></div>'
if ($asusSvcs.Count -gt 0 -or $armoury) {
    $svcNames = ($asusSvcs | ForEach-Object { $_.Name }) -join ', '
    W "<div class=""card""><h3>ASUS background services ($($asusSvcs.Count) running)</h3><p>Running: <code>$(Enc $svcNames)</code>. These are MyASUS/Armoury services. G-Helper doesn't need them, and they use RAM/CPU in the background. G-Helper > <i>Extra</i> > <i>Asus Services: Stop</i> can turn them off (and back on).</p><a href=""https://github.com/seerge/g-helper/wiki/FAQ"" target=""_blank"">G-Helper wiki</a></div>"
}
W '<div class="card"><h3>Windows optional updates</h3><p>Driver updates in Windows Update are <i>optional</i> and are not installed automatically. Check <i>Settings &gt; Windows Update &gt; Advanced options &gt; Optional updates</i> about once a month.</p><a href="https://support.microsoft.com/en-us/windows/install-optional-updates-in-windows-c6d74c7c-e0c4-47f5-a6c9-ee2f7f4e2d5a" target="_blank">Microsoft support</a></div>'
W '<div class="card"><h3>HWiNFO + CrystalDiskInfo</h3><p>Free monitoring tools. HWiNFO shows temperatures, clocks and power (useful when tuning fan curves in G-Helper). CrystalDiskInfo shows SSD health and wear.</p><a href="https://www.hwinfo.com/" target="_blank">hwinfo.com</a> &middot; <a href="https://crystalmark.info/en/software/crystaldiskinfo/" target="_blank">CrystalDiskInfo</a></div>'
W '<div class="card"><h3>Update apps in one go</h3><p>Update every app winget knows about: <code>winget upgrade --all</code>. Or one app: <code>winget upgrade --id &lt;Id&gt;</code>. Close the app first.</p><a href="https://learn.microsoft.com/en-us/windows/package-manager/winget/upgrade" target="_blank">winget docs</a></div>'
W '<div class="card"><h3>Before BIOS / firmware updates</h3><p>Plug in the charger. Suspend BitLocker if it''s on (Control Panel &gt; BitLocker &gt; Suspend protection) so it won''t ask for the recovery key after the update. Don''t turn the laptop off during the flash.</p><a href="https://www.asus.com/support/faq/1008859/" target="_blank">ASUS EZ Flash guide</a></div>'
W '</div>'

if ($wingetRaw) { W "<details><summary>Raw winget output</summary><pre style=""overflow-x:auto"">$(Enc $wingetRaw)</pre></details>" }

W @'
<script>
document.querySelectorAll('#chips .chip').forEach(function(b){b.addEventListener('click',function(){
  document.querySelectorAll('#chips .chip').forEach(function(x){x.classList.remove('active')}); b.classList.add('active');
  var f=b.getAttribute('data-f');
  document.querySelectorAll('tr[data-s]').forEach(function(r){r.style.display=(f==='all'||r.getAttribute('data-s')===f)?'':'none'});
  document.querySelectorAll('.tbl').forEach(function(t){var rows=t.querySelectorAll('tr[data-s]'); if(!rows.length)return;
    var vis=Array.prototype.some.call(rows,function(r){return r.style.display!=='none'}); t.style.display=vis?'':'none';
    var h=t.previousElementSibling; if(h&&h.tagName==='H2')h.style.display=vis?'':'none';});
})});
</script>
</div></body></html>
'@

$outFile = Join-Path $OutDir ("DriverReport_{0}.html" -f $now.ToString('yyyy-MM-dd_HHmm'))
[IO.File]::WriteAllText($outFile, $sb.ToString(), (New-Object Text.UTF8Encoding($false)))
Write-Host ''
Write-Host ("Report: {0}" -f $outFile) -ForegroundColor Green
Write-Host ("  Update recommended: {0} | Check manually: {1} | Optional: {2} | Up to date: {3}" -f $counts['update'], $counts['check'], $counts['optional'], $counts['ok'])
if (-not $NoOpen) { Start-Process $outFile }
