#!/bin/bash
#==============================================================================
# VCF Offline Depot - Component uploader (to Fleet / VCF Operations)
#
# Phase 1 : Prepare the upload command for every component.
# Phase 2 : Execute the uploads one after another.
#           A failure never stops the remaining uploads.
# Phase 3 : Print the final summary (uploaded / failed, with versions).
#==============================================================================

#------------------------------- Variables ------------------------------------
VCF_DOWNLOAD_TOOL='/home/depot/vcf/bin/vcf-download-tool'
ACTIVATION_CODE_FILE='/home/depot/vcf/activation-code.txt'   # defined for reference; not used by the upload command
VCF_VERSION='9.1.1.0'
DEPOT_STORE='/var/www/html/depot-store'
DEPOT_FQDN='env01-md-fleetlcm-hyd.vcfpsoind.labs'            # Fleet depot FQDN
OPS_FQDN='env01-md-ops01-hyd.vcfpsoind.labs'                 # VCF Operations FQDN
OPS_USER='admin'
OPS_PASSWORD_FILE='/home/depot/vcf/vcfops.txt'
LOG_DIR="/home/depot/vcf/log/upload-$(date +%Y%m%d-%H%M%S)"

# All components stored in ONE variable
COMPONENTS="SUPERVISOR, SUPERVISOR_SERVICE_VKS, SUPERVISOR_SERVICE_LCI, SUPERVISOR_SERVICE_ARGOCD, SUPERVISOR_SERVICE_CONTOUR,
SUPERVISOR_SERVICE_SUPERVISOR_MANAGEMENT_PROXY, SUPERVISOR_SERVICE_METRICS_AGGREGATOR, SUPERVISOR_SERVICE_CA_CLUSTERISSUER, SUPERVISOR_SERVICE_EXTDNS, SUPERVISOR_SERVICE_VELERO,
SUPERVISOR_SERVICE_HARBOR, SUPERVISOR_SERVICE_NATIVE_OBJECT_STORE, SUPERVISOR_SERVICE_PAIS, VKR, VKS_STANDARD_PACKAGES, VKSM_EXTENSIONS, VCF_SERVICE_ARGOCD, VCF_SERVICE_HARBOR,
VCF_SERVICE_SECRET_STORE, VCF_SERVICE_METRICS_AGGREGATOR, VCF_SERVICE_DATA_SERVICES, VCF_SERVICE_PROTECTION_AND_RECOVERY, VCF_SERVICE_VKSM_AUTO_ATTACH, VCF_SERVICE_CONFIGURATION,
VCF_SERVICE_ENCRYPTION_MANAGEMENT, VCF_SERVICE_VSAN_BACKEND, VCF_SERVICE_NATIVE_OBJECT_STORE, VCF_CONSUMPTION_CLI, VCF_CONSUMPTION_CLI_PLUGINS, DSM"

#------------------------------- Pre-checks -----------------------------------
if [[ ! -x "$VCF_DOWNLOAD_TOOL" ]]; then
    echo "ERROR: vcf-download-tool not found or not executable: $VCF_DOWNLOAD_TOOL"
    exit 1
fi
if [[ ! -d "$DEPOT_STORE" ]]; then
    echo "ERROR: Depot store directory not found: $DEPOT_STORE"
    exit 1
fi
if [[ ! -f "$OPS_PASSWORD_FILE" ]]; then
    echo "ERROR: Ops password file not found: $OPS_PASSWORD_FILE"
    exit 1
fi
mkdir -p "$LOG_DIR" || { echo "ERROR: Cannot create $LOG_DIR"; exit 1; }

# Convert the single COMPONENTS variable into an array (strip commas/newlines)
read -r -a COMPONENT_LIST <<< "$(echo "$COMPONENTS" | tr ',\n' '  ')"

#------------------------------- Functions ------------------------------------
upload_args() {
    # $1 = component ; prints the argument list, one per line
    printf '%s\n' \
        depot artifacts upload \
        "--vcf-version=$VCF_VERSION" \
        "--component=$1" \
        "--depot-store=$DEPOT_STORE" \
        "--depot-fqdn=$DEPOT_FQDN" \
        "--ops-fqdn=$OPS_FQDN" \
        "--ops-user=$OPS_USER" \
        "--ops-user-password-file=$OPS_PASSWORD_FILE"
}

#------------------------------------------------------------------------------
# PHASE 1 : Prepare commands
#------------------------------------------------------------------------------
PREP_COMPONENTS=()
PREP_COMMANDS=()

for COMPONENT in "${COMPONENT_LIST[@]}"; do
    mapfile -t ARGS < <(upload_args "$COMPONENT")
    PREP_COMPONENTS+=("$COMPONENT")
    PREP_COMMANDS+=("$VCF_DOWNLOAD_TOOL ${ARGS[*]}")
done

echo "=============================================================="
echo " VCF Upload Tool - Prepared upload commands (${#PREP_COMMANDS[@]})"
echo " VCF version : $VCF_VERSION"
echo " Depot store : $DEPOT_STORE"
echo " Depot FQDN  : $DEPOT_FQDN"
echo " Ops FQDN    : $OPS_FQDN"
echo "=============================================================="
for i in "${!PREP_COMMANDS[@]}"; do
    printf "%2d) %s\n" "$((i+1))" "${PREP_COMMANDS[$i]}"
done
echo
read -r -p "Start sequential upload of all the above components? (yes/no): " GO
case "${GO,,}" in
    y|yes) ;;
    *) echo "Upload cancelled."; exit 0 ;;
esac

#------------------------------------------------------------------------------
# PHASE 2 : Execute uploads sequentially (never exit on failure)
#------------------------------------------------------------------------------
SUCCESS_LIST=()
FAILED_LIST=()
TOTAL=${#PREP_COMPONENTS[@]}

for i in "${!PREP_COMPONENTS[@]}"; do
    COMPONENT="${PREP_COMPONENTS[$i]}"
    LOG_FILE="$LOG_DIR/${COMPONENT}_${VCF_VERSION}.log"
    mapfile -t ARGS < <(upload_args "$COMPONENT")

    echo
    echo "=============================================================="
    echo " [$((i+1))/$TOTAL] Uploading $COMPONENT  (vcf-version $VCF_VERSION)"
    echo " Log: $LOG_FILE"
    echo "=============================================================="

    "$VCF_DOWNLOAD_TOOL" "${ARGS[@]}" 2>&1 | tee "$LOG_FILE"
    RC=${PIPESTATUS[0]}

    # Success if exit code is 0 AND the tool reports no failed artifacts
    if [[ $RC -eq 0 ]] && ! grep -Eq '(^|[^0-9])[1-9][0-9]* FAILED' "$LOG_FILE"; then
        SUCCESS_LIST+=("$COMPONENT|$VCF_VERSION")
        echo ">>> $COMPONENT $VCF_VERSION : UPLOAD SUCCESS"
    else
        FAILED_LIST+=("$COMPONENT|$VCF_VERSION")
        echo ">>> $COMPONENT $VCF_VERSION : UPLOAD FAILED (exit code $RC) - continuing with next component"
    fi
done

#------------------------------------------------------------------------------
# PHASE 3 : Final summary
#------------------------------------------------------------------------------
echo
echo "=============================================================="
echo "                     FINAL UPLOAD SUMMARY"
echo "=============================================================="
echo " VCF version      : $VCF_VERSION"
echo " Total attempted  : $TOTAL"
echo " Uploaded         : ${#SUCCESS_LIST[@]}"
echo " Failed           : ${#FAILED_LIST[@]}"
echo "--------------------------------------------------------------"

echo "UPLOADED COMPONENTS (${#SUCCESS_LIST[@]}):"
if [[ ${#SUCCESS_LIST[@]} -gt 0 ]]; then
    printf "  %-50s %s\n" "Component" "Version"
    for item in "${SUCCESS_LIST[@]}"; do
        printf "  %-50s %s\n" "${item%%|*}" "${item##*|}"
    done
else
    echo "  None"
fi

echo "--------------------------------------------------------------"
echo "FAILED UPLOADS (${#FAILED_LIST[@]}):"
if [[ ${#FAILED_LIST[@]} -gt 0 ]]; then
    printf "  %-50s %s\n" "Component" "Version"
    for item in "${FAILED_LIST[@]}"; do
        printf "  %-50s %s\n" "${item%%|*}" "${item##*|}"
    done
else
    echo "  None"
fi

echo "--------------------------------------------------------------"
echo " Logs directory : $LOG_DIR"
echo " Tool log       : /home/depot/vcf/log/vdt.log"
echo "=============================================================="

# Non-zero exit code if any upload failed (after everything has finished)
[[ ${#FAILED_LIST[@]} -eq 0 ]] || exit 1
exit 0
