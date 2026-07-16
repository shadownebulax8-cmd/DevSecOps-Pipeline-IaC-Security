#!/bin/bash
# Secure Secret Injection Scripts
# This script handles secure injection of secrets into containers, Kubernetes, and other environments

set -euo pipefail

# Configuration
SECRET_SOURCE="${SECRET_SOURCE:-vault}"  # vault, aws, azure, gcp, file
NAMESPACE="${NAMESPACE:-default}"
SECRET_NAME="${SECRET_NAME:-application-secrets}"
TARGET_TYPE="${TARGET_TYPE:-k8s}"  # k8s, docker, env-file, helm
VAULT_ADDR="${VAULT_ADDR:-http://vault:8200}"
VAULT_TOKEN="${VAULT_TOKEN:-}"
AWS_REGION="${AWS_REGION:-us-east-1}"

# Logging function
log() {
    echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] $1"
}

# Error handling
trap 'echo "Error occurred in inject_secrets script at line $LINENO. Exit code: $?" >&2' ERR

# Function to check dependencies
check_dependencies() {
    log "Checking dependencies..."
    
    local deps=("kubectl" "jq")
    for dep in "${deps[@]}"; do
        if ! command -v "$dep" &> /dev/null; then
            echo "Error: $dep is not installed"
            exit 1
        fi
    done
    
    # Check for secret manager CLI tools based on source
    case "${SECRET_SOURCE}" in
        vault)
            if ! command -v vault &> /dev/null; then
                echo "Warning: Vault CLI not installed - some features may be limited"
            fi
            ;;
        aws)
            if ! command -v aws &> /dev/null; then
                echo "Error: AWS CLI is required for AWS Secrets Manager"
                exit 1
            fi
            ;;
        azure)
            if ! command -v az &> /dev/null; then
                echo "Error: Azure CLI is required for Azure Key Vault"
                exit 1
            fi
            ;;
        gcp)
            if ! command -v gcloud &> /dev/null; then
                echo "Error: Google Cloud SDK is required for GCP Secret Manager"
                exit 1
            fi
            ;;
        file)
            # No special dependencies needed
            ;;
        *)
            echo "Error: Unsupported secret source: ${SECRET_SOURCE}"
            exit 1
            ;;
    esac
    
    log "Dependencies check passed"
}

# Function to get secrets from HashiCorp Vault
get_vault_secrets() {
    local secret_path="$1"
    
    log "Retrieving secrets from Vault path: ${secret_path}"
    
    if [ -z "${VAULT_TOKEN}" ]; then
        echo "Error: VAULT_TOKEN environment variable is required"
        exit 1
    fi
    
    # Read secret from Vault
    local secret_data=$(VAULT_TOKEN="${VAULT_TOKEN}" vault kv get -format=json "${secret_path}" 2>/dev/null || echo "")
    
    if [ -z "${secret_data}" ] || [ "${secret_data}" = "" ]; then
        echo "Error: Failed to retrieve secret from Vault path: ${secret_path}"
        exit 1
    fi
    
    # Extract the data field
    echo "${secret_data}" | jq -r '.data.data | to_entries | map("\(.key)=\(.value|tostring)") | .[]' || echo ""
}

# Function to get secrets from AWS Secrets Manager
get_aws_secrets() {
    local secret_name="$1"
    
    log "Retrieving secrets from AWS Secrets Manager: ${secret_name}"
    
    # Get secret value
    local secret_value=$(aws secretsmanager get-secret-value \
        --secret-id "${secret_name}" \
        --region "${AWS_REGION}" \
        --query SecretString \
        --output text 2>/dev/null || echo "")
    
    if [ -z "${secret_value}" ] || [ "${secret_value}" = "" ]; then
        echo "Error: Failed to retrieve secret from AWS Secrets Manager: ${secret_name}"
        exit 1
    fi
    
    # Assuming JSON format
    echo "${secret_value}" | jq -r 'to_entries | map("\(.key)=\(.value|tostring)") | .[]' || echo ""
}

# Function to get secrets from Azure Key Vault
get_azure_secrets() {
    local vault_name="$1"
    local secret_name="$2"
    
    log "Retrieving secrets from Azure Key Vault: ${vault_name}/${secret_name}"
    
    # Get secret value
    local secret_value=$(az keyvault secret show \
        --vault-name "${vault_name}" \
        --name "${secret_name}" \
        --query value \
        --output tsv 2>/dev/null || echo "")
    
    if [ -z "${secret_value}" ] || [ "${secret_value}" = "" ]; then
        echo "Error: Failed to retrieve secret from Azure Key Vault: ${vault_name}/${secret_name}"
        exit 1
    fi
    
    # Assuming it's a single secret or JSON
    if echo "${secret_value}" | jq -e . >/dev/null 2>&1; then
        # It's JSON
        echo "${secret_value}" | jq -r 'to_entries | map("\(.key)=\(.value|tostring)") | .[]' || echo ""
    else
        # It's a single value - return as KEY=VALUE format
        echo "${secret_name}=${secret_value}"
    fi
}

# Function to get secrets from GCP Secret Manager
get_gcp_secrets() {
    local secret_name="$1"
    local version="${2:-latest}"
    
    log "Retrieving secrets from GCP Secret Manager: ${secret_name}/${version}"
    
    # Get secret value
    local secret_value=$(gcloud secrets versions access "${version}" \
        --secret="${secret_name}" \
        2>/dev/null || echo "")
    
    if [ -z "${secret_value}" ] || [ "${secret_value}" = "" ]; then
        echo "Error: Failed to retrieve secret from GCP Secret Manager: ${secret_name}"
        exit 1
    fi
    
    # Assuming it's a single secret or JSON
    if echo "${secret_value}" | jq -e . >/dev/null 2>&1; then
        # It's JSON
        echo "${secret_value}" | jq -r 'to_entries | map("\(.key)=\(.value|tostring)") | .[]' || echo ""
    else
        # It's a single value - return as KEY=VALUE format
        echo "${secret_name}=${secret_value}"
    fi
}

# Function to get secrets from file
get_file_secrets() {
    local file_path="$1"
    
    log "Retrieving secrets from file: ${file_path}"
    
    if [ ! -f "${file_path}" ]; then
        echo "Error: Secret file not found: ${file_path}"
        exit 1
    fi
    
    # Support different formats: .env, JSON, YAML
    if [[ "${file_path}" == *.env ]]; then
        # .env format
        grep -v '^#' "${file_path}" | grep -v '^$' | while IFS= read -r line; do
            echo "${line}"
        done
    elif [[ "${file_path}" == *.json ]]; then
        # JSON format
        cat "${file_path}" | jq -r 'to_entries | map("\(.key)=\(.value|tostring)") | .[]' || echo ""
    elif [[ "${file_path}" == *.yaml ]] || [[ "${file_path}" == *.yml ]]; then
        # YAML format
        cat "${file_path}" | yql eval - -o json | jq -r 'to_entries | map("\(.key)=\(.value|tostring)") | .[]' || echo ""
    else
        # Default to .env format
        grep -v '^#' "${file_path}" | grep -v '^$' | while IFS= read -r line; do
            echo "${line}"
        done
    fi
}

# Function to inject secrets into Kubernetes
inject_k8s_secrets() {
    local secret_data="$1"
    local secret_name="$2"
    local namespace="$3"
    
    log "Creating/updating Kubernetes secret: ${secret_name} in namespace ${namespace}"
    
    # Create temporary file for secret data
    local temp_file=$(mktemp)
    echo "${secret_data}" > "${temp_file}"
    
    # Create secret from file
    kubectl create secret generic "${secret_name}" \
        --from-file=secret="${temp_file}" \
        --namespace="${namespace}" \
        --dry-run=client -o yaml | kubectl apply -f -
    
    # Clean up
    rm -f "${temp_file}"
    
    log "Kubernetes secret ${secret_name} created/updated successfully"
}

# Function to inject secrets into Docker
inject_docker_secrets() {
    local secret_data="$1"
    local secret_name="$2"
    
    log "Creating Docker secret: ${secret_name}"
    
    # Create temporary file for secret data
    local temp_file=$(mktemp)
    echo "${secret_data}" > "${temp_file}"
    
    # Create Docker secret
    docker secret create "${secret_name}" "${temp_file}"
    
    # Clean up
    rm -f "${temp_file}"
    
    log "Docker secret ${secret_name} created successfully"
}

# Function to inject secrets into environment file
inject_env_file_secrets() {
    local secret_data="$1"
    local file_path="$2"
    
    log "Writing secrets to environment file: ${file_path}"
    
    # Create directory if it doesn't exist
    mkdir -p "$(dirname "${file_path}")"
    
    # Write secrets to file
    echo "${secret_data}" > "${file_path}"
    
    # Set restrictive permissions
    chmod 600 "${file_path}"
    
    log "Secrets written to environment file: ${file_path}"
}

# Function to inject secrets into Helm values
inject_helm_secrets() {
    local secret_data="$1"
    local values_file="$2"
    
    log "Injecting secrets into Helm values file: ${values_file}"
    
    # Create temporary file
    local temp_file=$(mktemp)
    
    # If values file exists, use it as base, otherwise start empty
    if [ -f "${values_file}" ]; then
        cp "${values_file}" "${temp_file}"
    else
        echo "{}" > "${temp_file}"
    fi
    
    # Convert secret data to JSON format for yq
    local secret_json=$(echo "${secret_data}" | while IFS= read -r line; do
        if [ -n "${line}" ]; then
            key=$(echo "${line}" | cut -d'=' -f1)
            value=$(echo "${line}" | cut -d'=' -f2-)
            printf '"%s": "%s"\n' "${key}" "${value}"
        fi
    done | jq -s 'add')
    
    # Merge with existing values
    yq eval-all "select(fileIndex == 0) * select(fileIndex == 1)" "${temp_file}" <(echo "${secret_json}") > "${values_file}"
    
    # Clean up
    rm -f "${temp_file}"
    
    log "Secrets injected into Helm values file: ${values_file}"
}

# Main execution
main() {
    log "Starting secret injection process"
    log "Secret source: ${SECRET_SOURCE}"
    log "Target type: ${TARGET_TYPE}"
    log "Namespace: ${NAMESPACE}"
    log "Secret name: ${SECRET_NAME}"
    
    # Check dependencies
    check_dependencies
    
    # Get secrets based on source
    local secret_data=""
    
    case "${SECRET_SOURCE}" in
        vault)
            secret_data=$(get_vault_secrets "${SECRET_NAME}")
            ;;
        aws)
            secret_data=$(get_aws_secrets "${SECRET_NAME}")
            ;;
        azure)
            # For Azure, we need vault name and secret name
            # Assuming SECRET_NAME format: vault-name:secret-name
            IFS=':' read -r vault_name secret_name <<< "${SECRET_NAME}"
            secret_data=$(get_azure_secrets "${vault_name}" "${secret_name}")
            ;;
        gcp)
            # For GCP, we need secret name and optionally version
            # Assuming SECRET_NAME format: secret-name:version
            IFS=':' read -r secret_name version <<< "${SECRET_NAME}"
            if [ -z "${version}" ]; then
                version="latest"
            fi
            secret_data=$(get_gcp_secrets "${secret_name}" "${version}")
            ;;
        file)
            secret_data=$(get_file_secrets "${SECRET_NAME}")
            ;;
        *)
            echo "Error: Unsupported secret source: ${SECRET_SOURCE}"
            exit 1
            ;;
    esac
    
    if [ -z "${secret_data}" ]; then
        echo "Error: No secret data retrieved from source"
        exit 1
    fi
    
    # Inject secrets based on target type
    case "${TARGET_TYPE}" in
        k8s)
            inject_k8s_secrets "${secret_data}" "${SECRET_NAME}" "${NAMESPACE}"
            ;;
        docker)
            inject_docker_secrets "${secret_data}" "${SECRET_NAME}"
            ;;
        env-file)
            inject_env_file_secrets "${secret_data}" "${SECRET_NAME}.env"
            ;;
        helm)
            inject_helm_secrets "${secret_data}" "values.yaml"
            ;;
        *)
            echo "Error: Unsupported target type: ${TARGET_TYPE}"
            exit 1
            ;;
    esac
    
    log "Secret injection completed successfully"
}

# Execute main function
main "$@"