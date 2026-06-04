# Set console encoding to UTF8 for clean text rendering and Arabic support
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Clear-Host

Write-Host "====================================================" -ForegroundColor Cyan
Write-Host "     STEAM NUMBERED MENU MISSING MANIFESTS SCANNER  " -ForegroundColor Cyan
Write-Host "====================================================" -ForegroundColor Cyan
Write-Host ""

# 1. Locate Steam installation directory automatically
$registryPaths = @("HKLM:\SOFTWARE\WOW6432Node\Valve\Steam", "HKLM:\SOFTWARE\Valve\Steam", "HKCU:\SOFTWARE\Valve\Steam")
$steamPath = $null
foreach ($path in $registryPaths) {
    if (Test-Path $path) {
        $steamPath = (Get-ItemProperty -Path $path -ErrorAction SilentlyContinue).InstallPath
        if ($steamPath) { break }
    }
}

if (-not $steamPath -or -not (Test-Path $steamPath)) {
    Write-Host "[-] Error: Could not find Steam installation path on this system!" -ForegroundColor Red
    Write-Host "Press any key to exit..." -ForegroundColor DarkGray
    $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
    exit
}

$pluginPath = Join-Path $steamPath "config\stplug-in"
$depotCachePath = Join-Path $steamPath "depotcache"

if (-not (Test-Path $pluginPath)) {
    Write-Host "[-] Error: stplug-in directory not found at $pluginPath" -ForegroundColor Red
    Write-Host "Press any key to exit..." -ForegroundColor DarkGray
    $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
    exit
}

if (-not (Test-Path $depotCachePath)) {
    New-Item -ItemType Directory -Path $depotCachePath -Force | Out-Null
}

# 2. Scan for all Lua files
Write-Host "[*] Scanning your stplug-in folder, please wait..." -ForegroundColor Yellow
$luaFiles = Get-ChildItem -Path $pluginPath -Filter "*.lua"

if ($luaFiles.Count -eq 0) {
    Write-Host "[-] No Lua files found. No games are currently added." -ForegroundColor Red
    Write-Host "Press any key to exit..." -ForegroundColor DarkGray
    $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
    exit
}

Write-Host "[+] Found $($luaFiles.Count) game configuration(s). Analyzing status..." -ForegroundColor Green
Write-Host ""
Write-Host "----------------------------------------------------------------------------------------" -ForegroundColor DarkGray
Write-Host " #  | AppID         |   Game Name                                |   Status         " -ForegroundColor White
Write-Host "----------------------------------------------------------------------------------------" -ForegroundColor DarkGray

# Array to keep indexed order mapping (1 -> AppID)
$menuMapping = @()
$gamesDatabase = @{}
$menuIndex = 1

# Loop to fetch names and check missing status
foreach ($file in $luaFiles) {
    $appId = $file.BaseName
    if ($appId -notmatch '^\d+$') { continue }

    # Parse depot IDs from Lua
    $depotIds = @()
    $content = Get-Content -Path $file.FullName
    foreach ($line in $content) {
        if ($line -match 'addappid\s*\(\s*(\d+)\s*,') {
            $depotIds += $matches[1]
        }
    }
    $depotIds = $depotIds | Select-Object -Unique

    if ($depotIds.Count -eq 0) { continue }

    # Fetch game info from SteamCMD to get the real name and manifests data
    $steamCmdUrl = "https://api.steamcmd.net/v1/info/$appId"
    $gameName = "Unknown Game"
    $statusText = "Check Failed"
    $statusColor = "DarkYellow"
    $missingCount = 0

    try {
        $appInfo = Invoke-RestMethod -Uri $steamCmdUrl -Method Get -TimeoutSec 15
        if ($appInfo.status -eq "success") {
            $gameName = $appInfo.data.$appId.common.name
            if (-not $gameName) { $gameName = "AppID $appId" }

            # Calculate missing manifests
            foreach ($depotId in $depotIds) {
                $manifestId = $appInfo.data.$appId.depots.$depotId.manifests.public.gid
                if (-not $manifestId) { continue }

                $fileName = "${depotId}_${manifestId}.manifest"
                $targetPath = Join-Path $depotCachePath $fileName

                if (-not (Test-Path $targetPath) -or (Get-Item $targetPath).Length -eq 0) {
                    $missingCount++
                }
            }

            if ($missingCount -gt 0) {
                $statusText = "Missing ($missingCount) file(s)"
                $statusColor = "Red"
            } else {
                $statusText = "Completed ✔"
                $statusColor = "Green"
            }
        }
    } catch {
        $gameName = "AppID $appId (API Offline)"
        $statusText = "Skipped"
        $statusColor = "DarkGray"
    }

    # Save to databases
    $gamesDatabase[$appId] = @{
        Name = $gameName
        Depots = $depotIds
        Info = $appInfo
    }
    $menuMapping += $appId

    # Print formatted row
    $paddedIndex = $menuIndex.ToString().PadRight(3)
    $paddedAppId = $appId.PadRight(13).Substring(0,13)
    $paddedName  = $gameName.PadRight(42).Substring(0,42)
    
    Write-Host " $paddedIndex| $paddedAppId | $paddedName | " -NoNewline
    Write-Host $statusText -ForegroundColor $statusColor
    
    $menuIndex++
}

Write-Host "----------------------------------------------------------------------------------------" -ForegroundColor DarkGray
Write-Host ""

# 3. User Interaction - Select by list number
$choiceIndex = 0
while ($true) {
    $inputChoice = Read-Host " -> Enter the game NUMBER from the list (1 to $($menuMapping.Count))"
    if ($inputChoice -match '^\d+$') {
        $choiceIndex = [int]$inputChoice
        if ($choiceIndex -ge 1 -and $choiceIndex -le $menuMapping.Count) {
            break
        }
    }
    Write-Host "[-] Invalid selection! Please enter a number between 1 and $($menuMapping.Count)." -ForegroundColor Red
}

# Map choice back to AppID
$selectedAppId = $menuMapping[$choiceIndex - 1]
$gameData = $gamesDatabase[$selectedAppId]

Write-Host ""
Write-Host "[*] Starting download for: $($gameData.Name) [AppID: $selectedAppId] ..." -ForegroundColor Cyan

$totalDownloaded = 0
$appInfo = $gameData.Info

foreach ($depotId in $gameData.Depots) {
    try {
        $manifestId = $appInfo.data.$selectedAppId.depots.$depotId.manifests.public.gid
        if (-not $manifestId) { continue }

        $fileName = "${depotId}_${manifestId}.manifest"
        $targetPath = Join-Path $depotCachePath $fileName

        # Check if already exists
        if (Test-Path $targetPath) {
            if ((Get-Item $targetPath).Length -gt 0) {
                Write-Host "  [=] Depot $depotId already up-to-date. Skipping." -ForegroundColor DarkCyan
                continue
            }
        }

        Write-Host "  [*] Downloading Missing Manifest for Depot $depotId..." -ForegroundColor Yellow
        $downloadUrl = "https://raw.githubusercontent.com/qwe213312/k25FCdfEOoEJ42S6/main/$fileName"
        
        Invoke-WebRequest -Uri $downloadUrl -Method Get -OutFile $targetPath -TimeoutSec 60 -ErrorAction Stop
        
        if (Test-Path $targetPath) {
            Write-Host "  [+] Successfully deployed: $fileName" -ForegroundColor Green
            $totalDownloaded++
        }
    }
    catch {
        Write-Host "  [-] Depot $depotId is unavailable on the mirror or download failed." -ForegroundColor DarkRed
    }
}

Write-Host ""
Write-Host "====================================================" -ForegroundColor Green
Write-Host "[✓] Finished processing $($gameData.Name)!" -ForegroundColor Green
Write-Host "[✓] Total missing manifest files downloaded: $totalDownloaded" -ForegroundColor White
Write-Host "====================================================" -ForegroundColor Green

Write-Host ""
Write-Host "Press any key to exit..." -ForegroundColor DarkGray
$null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
