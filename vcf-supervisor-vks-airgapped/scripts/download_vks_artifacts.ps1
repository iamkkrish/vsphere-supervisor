<#
.SYNOPSIS
    VCF Offline Depot - Interactive component downloader (Windows PowerShell)

.DESCRIPTION
    Phase 1 : For each component ask whether to download it, list the available
              versions, let the user pick one and prepare the download command.
    Phase 2 : Execute all prepared download commands one after another.
              A failure never stops the remaining downloads.
    Phase 3 : Print the final summary (succeeded / failed / skipped).

    Run from PowerShell:  .\vcf_download.ps1
    If scripts are blocked: powershell -ExecutionPolicy Bypass -File .\vcf_download.ps1
#>

#------------------------------- Variables ------------------------------------
# >>> Adjust these paths for your Windows machine <<<
$VcfDownloadTool    = 'C:\depot\vcf\bin\vcf-download-tool.exe'
$ActivationCodeFile = 'C:\depot\vcf\activation-code.txt'
$VcfVersion         = '9.1.2.0'
$Sku                = 'VCF'
$DepotStore         = 'C:\depot\vcf\'
$LogDir             = Join-Path 'C:\depot\vcf\log' ("download-" + (Get-Date -Format 'yyyyMMdd-HHmmss'))

# All components stored in ONE variable
$Components = @"
SUPERVISOR, SUPERVISOR_SERVICE_VKS, SUPERVISOR_SERVICE_LCI, SUPERVISOR_SERVICE_ARGOCD, SUPERVISOR_SERVICE_CONTOUR,
SUPERVISOR_SERVICE_SUPERVISOR_MANAGEMENT_PROXY, SUPERVISOR_SERVICE_METRICS_AGGREGATOR, SUPERVISOR_SERVICE_CA_CLUSTERISSUER, SUPERVISOR_SERVICE_EXTDNS, SUPERVISOR_SERVICE_VELERO,
SUPERVISOR_SERVICE_HARBOR, SUPERVISOR_SERVICE_NATIVE_OBJECT_STORE, SUPERVISOR_SERVICE_PAIS, VKR, VKS_STANDARD_PACKAGES, VKSM_EXTENSIONS, VCF_SERVICE_ARGOCD, VCF_SERVICE_HARBOR,
VCF_SERVICE_SECRET_STORE, VCF_SERVICE_METRICS_AGGREGATOR, VCF_SERVICE_DATA_SERVICES, VCF_SERVICE_PROTECTION_AND_RECOVERY, VCF_SERVICE_VKSM_AUTO_ATTACH, VCF_SERVICE_CONFIGURATION,
VCF_SERVICE_ENCRYPTION_MANAGEMENT, VCF_SERVICE_VSAN_BACKEND, VCF_SERVICE_NATIVE_OBJECT_STORE, VCF_CONSUMPTION_CLI, VCF_CONSUMPTION_CLI_PLUGINS, DSM
"@

#------------------------------- Pre-checks -----------------------------------
if (-not (Test-Path -LiteralPath $VcfDownloadTool -PathType Leaf)) {
    Write-Host "ERROR: vcf-download-tool not found: $VcfDownloadTool" -ForegroundColor Red
    exit 1
}
if (-not (Test-Path -LiteralPath $ActivationCodeFile -PathType Leaf)) {
    Write-Host "ERROR: Activation code file not found: $ActivationCodeFile" -ForegroundColor Red
    exit 1
}
try {
    New-Item -ItemType Directory -Path $LogDir -Force -ErrorAction Stop | Out-Null
} catch {
    Write-Host "ERROR: Cannot create log directory $LogDir" -ForegroundColor Red
    exit 1
}

# Convert the single $Components variable into an array
$ComponentList = $Components -split '[,\s]+' | Where-Object { $_ -ne '' }

# Parallel lists holding what was prepared
$PrepComponents = New-Object System.Collections.Generic.List[string]
$PrepVersions   = New-Object System.Collections.Generic.List[string]
$PrepCommands   = New-Object System.Collections.Generic.List[string]   # prepared command text
$PrepArgs       = New-Object System.Collections.Generic.List[object]   # argument arrays used to execute
$Skipped        = New-Object System.Collections.Generic.List[string]
$NoVersion      = New-Object System.Collections.Generic.List[string]

#------------------------------- Functions ------------------------------------
function Get-ComponentVersions {
    param([string]$Component)

    $output = & $VcfDownloadTool artifacts list `
        --sku $Sku `
        --depot-download-activation-code-file $ActivationCodeFile `
        "--component=$Component" `
        --vcf-version $VcfVersion 2>$null

    $versions = @()
    foreach ($line in $output) {
        $parts = ([string]$line) -split '\|' | ForEach-Object { $_.Trim() }
        # Table rows have 7 columns: ID | Component | Full Name | Version | Size | Date | Type
        if ($parts.Count -eq 7 -and $parts[1] -ne 'Component') {
            $versions += $parts[3]
        }
    }
    return $versions
}

#------------------------------------------------------------------------------
# PHASE 1 : Prepare commands
#------------------------------------------------------------------------------
Write-Host "=============================================================="
Write-Host " VCF Download Tool - Preparation phase"
Write-Host " VCF version : $VcfVersion"
Write-Host " Components  : $($ComponentList.Count)"
Write-Host "=============================================================="

foreach ($Component in $ComponentList) {
    Write-Host ""
    Write-Host "--------------------------------------------------------------"
    $answer = Read-Host "Download component $Component ? (yes/no)"
    if ($answer -notmatch '^(?i)(y|yes)$') {
        $Skipped.Add($Component)
        Write-Host "Skipped $Component"
        continue
    }

    Write-Host "Fetching available versions for $Component ..."
    $versions = @(Get-ComponentVersions -Component $Component)

    if ($versions.Count -eq 0) {
        Write-Host "No versions found for $Component (vcf-version $VcfVersion). Skipping." -ForegroundColor Yellow
        $NoVersion.Add($Component)
        continue
    }

    Write-Host ""
    "{0,-5} {1,-50} {2}" -f 'No.', 'Component', 'Version' | Write-Host
    for ($i = 0; $i -lt $versions.Count; $i++) {
        "{0,-5} {1,-50} {2}" -f ($i + 1), $Component, $versions[$i] | Write-Host
    }
    Write-Host ""

    $selected = $null
    while ($true) {
        $inputValue = Read-Host "Enter the Version Number (type version or list No., blank = skip)"
        if ([string]::IsNullOrWhiteSpace($inputValue)) {
            Write-Host "No version entered. Skipping $Component."
            $Skipped.Add($Component)
            break
        }
        $inputValue = $inputValue.Trim()

        # Selected by list number
        $n = 0
        if ([int]::TryParse($inputValue, [ref]$n) -and $n -ge 1 -and $n -le $versions.Count) {
            $selected = $versions[$n - 1]
            break
        }
        # Selected by exact version string
        if ($versions -contains $inputValue) {
            $selected = $inputValue
            break
        }
        Write-Host "Invalid selection '$inputValue'. Please choose from the list above." -ForegroundColor Yellow
    }
    if (-not $selected) { continue }

    # Prepare the download command (argument array) and its printable form
    $dlArgs = @(
        'artifacts', 'download',
        '--sku', $Sku,
        '--vcf-version', $VcfVersion,
        '--depot-download-activation-code-file', $ActivationCodeFile,
        "--component=$Component",
        "--component-version=$selected",
        "--depot-store=$DepotStore"
    )
    $dlCmd = "$VcfDownloadTool " + ($dlArgs -join ' ')

    $PrepComponents.Add($Component)
    $PrepVersions.Add($selected)
    $PrepCommands.Add($dlCmd)
    $PrepArgs.Add($dlArgs)
    Write-Host "Prepared: $Component -> $selected" -ForegroundColor Green
}

#------------------------------------------------------------------------------
# Show the prepared commands and confirm
#------------------------------------------------------------------------------
if ($PrepCommands.Count -eq 0) {
    Write-Host ""
    Write-Host "No downloads were prepared. Exiting."
    exit 0
}

Write-Host ""
Write-Host "=============================================================="
Write-Host " Prepared download commands ($($PrepCommands.Count))"
Write-Host "=============================================================="
for ($i = 0; $i -lt $PrepCommands.Count; $i++) {
    "{0,2}) {1}" -f ($i + 1), $PrepCommands[$i] | Write-Host
}
Write-Host ""
$go = Read-Host "Start sequential download of all the above components? (yes/no)"
if ($go -notmatch '^(?i)(y|yes)$') {
    Write-Host "Download cancelled."
    exit 0
}

#------------------------------------------------------------------------------
# PHASE 2 : Execute downloads sequentially (never exit on failure)
#------------------------------------------------------------------------------
$SuccessList = New-Object System.Collections.Generic.List[object]
$FailedList  = New-Object System.Collections.Generic.List[object]
$Total       = $PrepCommands.Count

for ($i = 0; $i -lt $Total; $i++) {
    $Component = $PrepComponents[$i]
    $Version   = $PrepVersions[$i]
    $dlArgs    = $PrepArgs[$i]
    $safeVer   = $Version -replace '[^A-Za-z0-9._-]', '_'
    $LogFile   = Join-Path $LogDir "${Component}_${safeVer}.log"

    Write-Host ""
    Write-Host "=============================================================="
    Write-Host " [$($i + 1)/$Total] Downloading $Component  version $Version"
    Write-Host " Log: $LogFile"
    Write-Host "=============================================================="

    $rc = 1
    try {
        # Run the prepared command, show output live and save it to a log
        & $VcfDownloadTool @dlArgs 2>&1 | Tee-Object -FilePath $LogFile
        $rc = $LASTEXITCODE
    } catch {
        Write-Host "Exception while running download: $_" -ForegroundColor Red
        $rc = 1
    }

    # Success if exit code is 0 AND the tool reports no failed artifacts
    $logText = ''
    if (Test-Path -LiteralPath $LogFile) { $logText = Get-Content -LiteralPath $LogFile -Raw }
    $hasFailed  = $logText -match '(?<![0-9])[1-9][0-9]* FAILED'
    $hasSuccess = $logText -match '(?<![0-9])[1-9][0-9]* (SUCCESS|ALREADY_DOWNLOADED)'

    if (($rc -eq 0) -and (-not $hasFailed) -and $hasSuccess) {
        $SuccessList.Add([pscustomobject]@{ Component = $Component; Version = $Version })
        Write-Host ">>> $Component $Version : SUCCESS" -ForegroundColor Green
    } else {
        $FailedList.Add([pscustomobject]@{ Component = $Component; Version = $Version })
        Write-Host ">>> $Component $Version : FAILED (exit code $rc) - continuing with next component" -ForegroundColor Red
    }
}

#------------------------------------------------------------------------------
# PHASE 3 : Final summary
#------------------------------------------------------------------------------
Write-Host ""
Write-Host "=============================================================="
Write-Host "                    FINAL DOWNLOAD SUMMARY"
Write-Host "=============================================================="
Write-Host " VCF version          : $VcfVersion"
Write-Host " Total attempted      : $Total"
Write-Host " Downloaded (success) : $($SuccessList.Count)"
Write-Host " Failed               : $($FailedList.Count)"
Write-Host " Skipped by user      : $($Skipped.Count)"
Write-Host " No version available : $($NoVersion.Count)"
Write-Host "--------------------------------------------------------------"

Write-Host "SUCCESSFUL DOWNLOADS ($($SuccessList.Count)):"
if ($SuccessList.Count -gt 0) {
    $SuccessList | Format-Table -AutoSize | Out-String | Write-Host
} else {
    Write-Host "  None"
}

Write-Host "--------------------------------------------------------------"
Write-Host "FAILED DOWNLOADS ($($FailedList.Count)):"
if ($FailedList.Count -gt 0) {
    $FailedList | Format-Table -AutoSize | Out-String | Write-Host
} else {
    Write-Host "  None"
}

if ($NoVersion.Count -gt 0) {
    Write-Host "--------------------------------------------------------------"
    Write-Host "NO VERSIONS FOUND ($($NoVersion.Count)): $($NoVersion -join ', ')"
}

Write-Host "--------------------------------------------------------------"
Write-Host " Logs directory : $LogDir"
Write-Host "=============================================================="

# Non-zero exit code if any download failed (after everything has finished)
if ($FailedList.Count -gt 0) { exit 1 }
exit 0
