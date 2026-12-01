<#
.SYNOPSIS
    VCF Offline Depot - Component uploader (Windows PowerShell)

.DESCRIPTION
    Phase 1 : Prepare the upload command for every component.
    Phase 2 : Execute the uploads one after another.
              A failure never stops the remaining uploads.
    Phase 3 : Print the final summary (uploaded / failed, with versions).

    Run from PowerShell:  .\vcf_upload.ps1
    If scripts are blocked: powershell -ExecutionPolicy Bypass -File .\vcf_upload.ps1
#>

#------------------------------- Variables ------------------------------------
# >>> Adjust these values for your Windows machine <<<
$VcfDownloadTool    = 'C:\depot\vcf\bin\vcf-download-tool.exe'
$ActivationCodeFile = 'C:\depot\vcf\activation-code.txt'   # defined for reference; not used by the upload command
$VcfVersion         = '9.1.1.0'
$DepotStore         = 'C:\depot\depot-store'
$DepotFqdn          = 'env01-md-fleetlcm-hyd.vcfpsoind.labs'   # Fleet depot FQDN
$OpsFqdn            = 'env01-md-ops01-hyd.vcfpsoind.labs'      # VCF Operations FQDN
$OpsUser            = 'admin'
$OpsPasswordFile    = 'C:\depot\vcf\vcfops.txt'
$LogDir             = Join-Path 'C:\depot\vcf\log' ("upload-" + (Get-Date -Format 'yyyyMMdd-HHmmss'))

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
if (-not (Test-Path -LiteralPath $DepotStore -PathType Container)) {
    Write-Host "ERROR: Depot store directory not found: $DepotStore" -ForegroundColor Red
    exit 1
}
if (-not (Test-Path -LiteralPath $OpsPasswordFile -PathType Leaf)) {
    Write-Host "ERROR: Ops password file not found: $OpsPasswordFile" -ForegroundColor Red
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

#------------------------------- Functions ------------------------------------
function Get-UploadArgs {
    param([string]$Component)
    return @(
        'depot', 'artifacts', 'upload',
        "--vcf-version=$VcfVersion",
        "--component=$Component",
        "--depot-store=$DepotStore",
        "--depot-fqdn=$DepotFqdn",
        "--ops-fqdn=$OpsFqdn",
        "--ops-user=$OpsUser",
        "--ops-user-password-file=$OpsPasswordFile"
    )
}

#------------------------------------------------------------------------------
# PHASE 1 : Prepare commands
#------------------------------------------------------------------------------
$PrepComponents = New-Object System.Collections.Generic.List[string]
$PrepCommands   = New-Object System.Collections.Generic.List[string]

foreach ($Component in $ComponentList) {
    $ulArgs = Get-UploadArgs -Component $Component
    $PrepComponents.Add($Component)
    $PrepCommands.Add("$VcfDownloadTool " + ($ulArgs -join ' '))
}

Write-Host "=============================================================="
Write-Host " VCF Upload Tool - Prepared upload commands ($($PrepCommands.Count))"
Write-Host " VCF version : $VcfVersion"
Write-Host " Depot store : $DepotStore"
Write-Host " Depot FQDN  : $DepotFqdn"
Write-Host " Ops FQDN    : $OpsFqdn"
Write-Host "=============================================================="
for ($i = 0; $i -lt $PrepCommands.Count; $i++) {
    "{0,2}) {1}" -f ($i + 1), $PrepCommands[$i] | Write-Host
}
Write-Host ""
$go = Read-Host "Start sequential upload of all the above components? (yes/no)"
if ($go -notmatch '^(?i)(y|yes)$') {
    Write-Host "Upload cancelled."
    exit 0
}

#------------------------------------------------------------------------------
# PHASE 2 : Execute uploads sequentially (never exit on failure)
#------------------------------------------------------------------------------
$SuccessList = New-Object System.Collections.Generic.List[object]
$FailedList  = New-Object System.Collections.Generic.List[object]
$Total       = $PrepComponents.Count

for ($i = 0; $i -lt $Total; $i++) {
    $Component = $PrepComponents[$i]
    $ulArgs    = Get-UploadArgs -Component $Component
    $LogFile   = Join-Path $LogDir "${Component}_${VcfVersion}.log"

    Write-Host ""
    Write-Host "=============================================================="
    Write-Host " [$($i + 1)/$Total] Uploading $Component  (vcf-version $VcfVersion)"
    Write-Host " Log: $LogFile"
    Write-Host "=============================================================="

    $rc = 1
    try {
        & $VcfDownloadTool @ulArgs 2>&1 | Tee-Object -FilePath $LogFile
        $rc = $LASTEXITCODE
    } catch {
        Write-Host "Exception while running upload: $_" -ForegroundColor Red
        $rc = 1
    }

    # Success if exit code is 0 AND the tool reports no failed artifacts
    $logText = ''
    if (Test-Path -LiteralPath $LogFile) { $logText = Get-Content -LiteralPath $LogFile -Raw }
    $hasFailed = $logText -match '(?<![0-9])[1-9][0-9]* FAILED'

    if (($rc -eq 0) -and (-not $hasFailed)) {
        $SuccessList.Add([pscustomobject]@{ Component = $Component; Version = $VcfVersion })
        Write-Host ">>> $Component $VcfVersion : UPLOAD SUCCESS" -ForegroundColor Green
    } else {
        $FailedList.Add([pscustomobject]@{ Component = $Component; Version = $VcfVersion })
        Write-Host ">>> $Component $VcfVersion : UPLOAD FAILED (exit code $rc) - continuing with next component" -ForegroundColor Red
    }
}

#------------------------------------------------------------------------------
# PHASE 3 : Final summary
#------------------------------------------------------------------------------
Write-Host ""
Write-Host "=============================================================="
Write-Host "                     FINAL UPLOAD SUMMARY"
Write-Host "=============================================================="
Write-Host " VCF version      : $VcfVersion"
Write-Host " Total attempted  : $Total"
Write-Host " Uploaded         : $($SuccessList.Count)"
Write-Host " Failed           : $($FailedList.Count)"
Write-Host "--------------------------------------------------------------"

Write-Host "UPLOADED COMPONENTS ($($SuccessList.Count)):"
if ($SuccessList.Count -gt 0) {
    $SuccessList | Format-Table -AutoSize | Out-String | Write-Host
} else {
    Write-Host "  None"
}

Write-Host "--------------------------------------------------------------"
Write-Host "FAILED UPLOADS ($($FailedList.Count)):"
if ($FailedList.Count -gt 0) {
    $FailedList | Format-Table -AutoSize | Out-String | Write-Host
} else {
    Write-Host "  None"
}

Write-Host "--------------------------------------------------------------"
Write-Host " Logs directory : $LogDir"
Write-Host "=============================================================="

# Non-zero exit code if any upload failed (after everything has finished)
if ($FailedList.Count -gt 0) { exit 1 }
exit 0
