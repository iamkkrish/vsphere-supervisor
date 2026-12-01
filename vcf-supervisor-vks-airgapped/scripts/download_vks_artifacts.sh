#!/bin/bash
#==============================================================================
# VCF Offline Depot - Interactive component downloader
#
# Phase 1 : For each component ask whether to download it, list the available
#           versions, let the user pick one and prepare the download command.
# Phase 2 : Execute all prepared download commands one after another.
#           A failure never stops the remaining downloads.
# Phase 3 : Print the final summary (succeeded / failed / skipped).
#==============================================================================

#------------------------------- Variables ------------------------------------
VCF_DOWNLOAD_TOOL='/home/depot/vcf/bin/vcf-download-tool'
ACTIVATION_CODE_FILE='/home/depot/vcf/activation-code.txt'
VCF_VERSION='9.1.2.0'
SKU='VCF'
DEPOT_STORE='/home/depot/vcf/'
LOG_DIR="/home/depot/vcf/log/download-$(date +%Y%m%d-%H%M%S)"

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
if [[ ! -f "$ACTIVATION_CODE_FILE" ]]; then
    echo "ERROR: Activation code file not found: $ACTIVATION_CODE_FILE"
    exit 1
fi
mkdir -p "$LOG_DIR" || { echo "ERROR: Cannot create $LOG_DIR"; exit 1; }

# Convert the single COMPONENTS variable into an array (strip commas/newlines)
read -r -a COMPONENT_LIST <<< "$(echo "$COMPONENTS" | tr ',\n' '  ')"

# Parallel arrays holding what was prepared
PREP_COMPONENTS=()
PREP_VERSIONS=()
PREP_COMMANDS=()      # the prepared download command for each component
SKIPPED=()            # components user chose not to download
NO_VERSION=()         # components for which no version could be listed

#------------------------------- Functions ------------------------------------
list_versions() {
    # $1 = component ; prints one version per line
    "$VCF_DOWNLOAD_TOOL" artifacts list \
        --sku "$SKU" \
        --depot-download-activation-code-file "$ACTIVATION_CODE_FILE" \
        --component="$1" \
        --vcf-version "$VCF_VERSION" 2>/dev/null \
    | awk -F' *\\| *' 'NF==7 && $2!="Component" {print $4}'
}

#------------------------------------------------------------------------------
# PHASE 1 : Prepare commands
#------------------------------------------------------------------------------
echo "=============================================================="
echo " VCF Download Tool - Preparation phase"
echo " VCF version : $VCF_VERSION"
echo " Components  : ${#COMPONENT_LIST[@]}"
echo "=============================================================="

for COMPONENT in "${COMPONENT_LIST[@]}"; do
    echo
    echo "--------------------------------------------------------------"
    read -r -p "Download component $COMPONENT ? (yes/no): " ANSWER
    case "${ANSWER,,}" in
        y|yes) ;;
        *) SKIPPED+=("$COMPONENT"); echo "Skipped $COMPONENT"; continue ;;
    esac

    echo "Fetching available versions for $COMPONENT ..."
    mapfile -t VERSIONS < <(list_versions "$COMPONENT")

    if [[ ${#VERSIONS[@]} -eq 0 ]]; then
        echo "No versions found for $COMPONENT (vcf-version $VCF_VERSION). Skipping."
        NO_VERSION+=("$COMPONENT")
        continue
    fi

    printf "\n%-5s %-50s %s\n" "No." "Component" "Version"
    for i in "${!VERSIONS[@]}"; do
        printf "%-5s %-50s %s\n" "$((i+1))" "$COMPONENT" "${VERSIONS[$i]}"
    done
    echo

    SELECTED=""
    while true; do
        read -r -p "Enter the Version Number (type version or list No., blank = skip): " INPUT
        if [[ -z "$INPUT" ]]; then
            echo "No version entered. Skipping $COMPONENT."
            SKIPPED+=("$COMPONENT")
            break
        fi
        # Selected by list number
        if [[ "$INPUT" =~ ^[0-9]+$ ]] && (( INPUT >= 1 && INPUT <= ${#VERSIONS[@]} )); then
            SELECTED="${VERSIONS[$((INPUT-1))]}"
            break
        fi
        # Selected by exact version string
        for v in "${VERSIONS[@]}"; do
            [[ "$v" == "$INPUT" ]] && SELECTED="$v" && break
        done
        [[ -n "$SELECTED" ]] && break
        echo "Invalid selection '$INPUT'. Please choose from the list above."
    done
    [[ -z "$SELECTED" ]] && continue

    # Prepare the download command and store it in a variable
    DOWNLOAD_CMD="$VCF_DOWNLOAD_TOOL artifacts download --sku $SKU --vcf-version $VCF_VERSION --depot-download-activation-code-file $ACTIVATION_CODE_FILE --component=$COMPONENT --component-version=$SELECTED --depot-store=$DEPOT_STORE"

    PREP_COMPONENTS+=("$COMPONENT")
    PREP_VERSIONS+=("$SELECTED")
    PREP_COMMANDS+=("$DOWNLOAD_CMD")
    echo "Prepared: $COMPONENT -> $SELECTED"
done

#------------------------------------------------------------------------------
# Show the prepared commands and confirm
#------------------------------------------------------------------------------
if [[ ${#PREP_COMMANDS[@]} -eq 0 ]]; then
    echo
    echo "No downloads were prepared. Exiting."
    exit 0
fi

echo
echo "=============================================================="
echo " Prepared download commands (${#PREP_COMMANDS[@]})"
echo "=============================================================="
for i in "${!PREP_COMMANDS[@]}"; do
    printf "%2d) %s\n" "$((i+1))" "${PREP_COMMANDS[$i]}"
done
echo
read -r -p "Start sequential download of all the above components? (yes/no): " GO
case "${GO,,}" in
    y|yes) ;;
    *) echo "Download cancelled."; exit 0 ;;
esac

#------------------------------------------------------------------------------
# PHASE 2 : Execute downloads sequentially (never exit on failure)
#------------------------------------------------------------------------------
SUCCESS_LIST=()
FAILED_LIST=()
TOTAL=${#PREP_COMMANDS[@]}

for i in "${!PREP_COMMANDS[@]}"; do
    COMPONENT="${PREP_COMPONENTS[$i]}"
    VERSION="${PREP_VERSIONS[$i]}"
    CMD="${PREP_COMMANDS[$i]}"
    LOG_FILE="$LOG_DIR/${COMPONENT}_${VERSION//+/_}.log"

    echo
    echo "=============================================================="
    echo " [$((i+1))/$TOTAL] Downloading $COMPONENT  version $VERSION"
    echo " Log: $LOG_FILE"
    echo "=============================================================="

    # Run the prepared command, show output live and save it to a log
    eval "$CMD" 2>&1 | tee "$LOG_FILE"
    RC=${PIPESTATUS[0]}

    # Success if exit code is 0 AND the tool reports no failed artifacts
    if [[ $RC -eq 0 ]] \
       && ! grep -Eq '(^|[^0-9])[1-9][0-9]* FAILED' "$LOG_FILE" \
       && grep -Eq '(^|[^0-9])[1-9][0-9]* (SUCCESS|ALREADY_DOWNLOADED)' "$LOG_FILE"; then
        SUCCESS_LIST+=("$COMPONENT|$VERSION")
        echo ">>> $COMPONENT $VERSION : SUCCESS"
    else
        FAILED_LIST+=("$COMPONENT|$VERSION")
        echo ">>> $COMPONENT $VERSION : FAILED (exit code $RC) - continuing with next component"
    fi
done

#------------------------------------------------------------------------------
# PHASE 3 : Final summary
#------------------------------------------------------------------------------
echo
echo "=============================================================="
echo "                    FINAL DOWNLOAD SUMMARY"
echo "=============================================================="
echo " VCF version          : $VCF_VERSION"
echo " Total attempted      : $TOTAL"
echo " Downloaded (success) : ${#SUCCESS_LIST[@]}"
echo " Failed               : ${#FAILED_LIST[@]}"
echo " Skipped by user      : ${#SKIPPED[@]}"
echo " No version available : ${#NO_VERSION[@]}"
echo "--------------------------------------------------------------"

echo "SUCCESSFUL DOWNLOADS (${#SUCCESS_LIST[@]}):"
if [[ ${#SUCCESS_LIST[@]} -gt 0 ]]; then
    printf "  %-50s %s\n" "Component" "Version"
    for item in "${SUCCESS_LIST[@]}"; do
        printf "  %-50s %s\n" "${item%%|*}" "${item##*|}"
    done
else
    echo "  None"
fi

echo "--------------------------------------------------------------"
echo "FAILED DOWNLOADS (${#FAILED_LIST[@]}):"
if [[ ${#FAILED_LIST[@]} -gt 0 ]]; then
    printf "  %-50s %s\n" "Component" "Version"
    for item in "${FAILED_LIST[@]}"; do
        printf "  %-50s %s\n" "${item%%|*}" "${item##*|}"
    done
else
    echo "  None"
fi

if [[ ${#NO_VERSION[@]} -gt 0 ]]; then
    echo "--------------------------------------------------------------"
    echo "NO VERSIONS FOUND (${#NO_VERSION[@]}): ${NO_VERSION[*]}"
fi

echo "--------------------------------------------------------------"
echo " Logs directory : $LOG_DIR"
echo " Tool log       : /home/depot/vcf/log/vdt.log"
echo "=============================================================="

# Non-zero exit code if any download failed (after everything has finished)
[[ ${#FAILED_LIST[@]} -eq 0 ]] || exit 1
exit 0
