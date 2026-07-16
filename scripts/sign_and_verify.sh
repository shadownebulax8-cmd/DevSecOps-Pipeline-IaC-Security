#!/bin/bash
# Artifact Signing and Verification Script for Zero Trust Framework
# This script handles signing artifacts and verifying signatures using cosign

set -euo pipefail

# Configuration
IMAGE_NAME="${IMAGE_NAME:-localhost:5000/myapp:latest}"
COSIGN_KEY="${COSIGN_KEY:-cosign.key}"
COSIGN_PASSWORD="${COSIGN_PASSWORD:-}"
KEYLESS="${KEYLESS:-false}"

# Logging function
log() {
    echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] $1"
}

# Error handling
trap 'echo "Error occurred in sign_and_verify script at line $LINENO. Exit code: $?" >&2' ERR

# Initialize variables
COSIGN_PASSWORD=""

log "Starting artifact signing and verification process"

# Function to sign an image
sign_image() {
    local image="$1"
    local key="$2"
    local password="$3"
    
    log "Signing image: ${image}"
    
    if [ "$KEYLESS" = "true" ]; then
        # Keyless signing (uses OIDC)
        cosign sign --yes "${image}"
    else
        # Traditional signing with key
        if [ -n "${password}" ]; then
            echo "${password}" | cosign sign --key "${key}" --yes "${image}"
        else
            cosign sign --key "${key}" --yes "${image}"
        fi
    fi
    
    log "Image signed successfully: ${image}"
}

# Function to verify an image signature
verify_image() {
    local image="$1"
    local key="$2"
    
    log "Verifying image signature: ${image}"
    
    if [ "$KEYLESS" = "true" ]; then
        # Keyless verification
        cosign verify "${image}"
    else
        # Traditional verification with public key
        # Assuming public key is named cosign.pub
        local pub_key="${key%.key}.pub"
        if [ ! -f "${pub_key}" ]; then
            # Extract public key from private key if needed
            ssh-keygen -y -f "${key}" > "${pub_key}"
        fi
        cosign verify --key "${pub_key}" "${image}"
    fi
    
    log "Image verified successfully: ${image}"
}

# Function to check if image is signed
check_signature() {
    local image="$1"
    local key="$2"
    
    log "Checking signature for image: ${image}"
    
    if [ "$KEYLESS" = "true" ]; then
        cosign verify "${image}" > /dev/null 2>&1 && return 0 || return 1
    else
        local pub_key="${key%.key}.pub"
        if [ ! -f "${pub_key}" ]; then
            ssh-keygen -y -f "${key}" > "${pub_key}"
        fi
        cosign verify --key "${pub_key}" "${image}" > /dev/null 2>&1 && return 0 || return 1
    fi
}

# Main execution
case "${1:-}" in
    sign)
        sign_image "${IMAGE_NAME}" "${COSIGN_KEY}" "${COSIGN_PASSWORD}"
        ;;
    verify)
        verify_image "${IMAGE_NAME}" "${COSIGN_KEY}"
        ;;
    check)
        if check_signature "${IMAGE_NAME}" "${COSIGN_KEY}"; then
            log "Image signature is valid"
            exit 0
        else
            log "Image signature is invalid or missing"
            exit 1
        fi
        ;;
    *)
        echo "Usage: $0 {sign|verify|check}"
        echo "  sign   - Sign the container image"
        echo "  verify - Verify the container image signature"
        echo "  check  - Check if the container image is signed"
        exit 1
        ;;
esac

exit 0