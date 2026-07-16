#!/bin/bash
# Secure Deployment Script
# This script handles secure deployment with validation and rollback capabilities

set -euo pipefail

# Configuration
ENVIRONMENT="${ENVIRONMENT:-staging}"
CLUSTER_NAME="${CLUSTER_NAME:-my-cluster}"
NAMESPACE="${NAMESPACE:-${ENVIRONMENT}}"
IMAGE_NAME="${IMAGE_NAME:-localhost:5000/myapp:latest}"
RELEASE_NAME="${RELEASE_NAME:-myapp}"
HELM_CHART="./helm-chart"
MANIFESTS_DIR="./k8s-manifests"
DEPLOYMENT_TIMEOUT="300"  # 5 minutes
ROLLBACK_ON_FAILURE="${ROLLBACK_ON_FAILURE:-true}"

# Logging function
log() {
    echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] $1"
}

# Error handling
trap 'echo "Error occurred in deploy script at line $LINENO. Exit code: $?" >&2' ERR

# Function to check prerequisites
check_prerequisites() {
    log "Checking prerequisites..."
    
    # Check if kubectl is available
    if ! command -v kubectl &> /dev/null; then
        echo "Error: kubectl is not installed"
        exit 1
    fi
    
    # Check if helm is available (if using helm)
    if [ -d "${HELM_CHART}" ] && ! command -v helm &> /dev/null; then
        echo "Error: helm is not installed but required for Helm chart deployment"
        exit 1
    fi
    
    # Check if cosign is available for verification
    if ! command -v cosign &> /dev/null; then
        echo "Warning: cosign is not installed - image verification will be skipped"
    fi
    
    # Check if we're logged into the container registry
    if ! docker info &> /dev/null; then
        echo "Error: Not logged into container registry or Docker daemon not available"
        exit 1
    fi
    
    log "Prerequisites check passed"
}

# Function to verify image signature
verify_image_signature() {
    local image="$1"
    
    log "Verifying image signature: ${image}"
    
    if command -v cosign &> /dev/null; then
        # For simplicity, we're checking if there's ANY valid signature
        # In production, you'd want to check against specific keys or keyless providers
        if cosign verify "${image}" > /dev/null 2>&1; then
            log "Image signature verified successfully"
            return 0
        else
            log "ERROR: Image signature verification failed"
            return 1
        fi
    else
        log "Warning: cosign not available, skipping signature verification"
        return 0  # Skip verification if cosign not available
    fi
}

# Function to deploy using kubectl
deploy_kubectl() {
    local manifest_dir="$1"
    
    log "Deploying Kubernetes manifests from ${manifest_dir}"
    
    # Apply manifests
    kubectl apply -f "${manifest_dir}" --namespace="${NAMESPACE}"
    
    # Wait for rollout to complete
    log "Waiting for deployment to complete..."
    kubectl rollout status deployment/${RELEASE_NAME} --namespace="${NAMESPACE}" --timeout=${DEPLOYMENT_TIMEOUT}s
    
    log "Deployment completed successfully"
}

# Function to deploy using helm
deploy_helm() {
    local chart_dir="$1"
    local release_name="$2"
    local namespace="$3"
    
    log "Deploying Helm chart ${chart_dir} as release ${release_name} in namespace ${namespace}"
    
    # Deploy or upgrade
    if helm list -n "${namespace}" | grep -q "${release_name}"; then
        helm upgrade "${release_name}" "${chart_dir}" --namespace "${namespace}" --wait --timeout ${DEPLOYMENT_TIMEOUT}s
    else
        helm install "${release_name}" "${chart_dir}" --namespace "${namespace}" --create-namespace --wait --timeout ${DEPLOYMENT_TIMEOUT}s
    fi
    
    log "Helm deployment completed successfully"
}

# Function to run post-deployment tests
run_post_deployment_tests() {
    log "Running post-deployment tests..."
    
    # Smoke test - check if service is responding
    # This is a simple example - in practice, you'd run actual integration tests
    local max_attempts=10
    local attempt=1
    
    while [ $attempt -le $max_attempts ]; do
        # Try to get the service - this assumes you have a service named ${RELEASE_NAME}
        if kubectl get service "${RELEASE_NAME}" --namespace="${NAMESPACE}" > /dev/null 2>&1; then
            log "Service ${RELEASE_NAME} is available"
            
            # Try to access the service (if it's exposed via ingress or load balancer)
            # This is just an example - adjust based on your actual setup
            # local service_url=$(kubectl get service "${RELEASE_NAME}" --namespace="${NAMESPACE}" -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
            # if [ -n "${service_url}" ]; then
            #     if curl -s -o /dev/null -w "%{http_code}" "http://${service_url}/health" | grep -q "2\|3"; then
            #         log "Health check passed"
            #         return 0
            #     fi
            # fi
            
            log "Post-deployment tests passed (service is available)"
            return 0
        fi
        
        log "Attempt ${attempt}/${max_attempts}: Service not yet available, waiting..."
        sleep 10
        ((attempt++))
    done
    
    log "ERROR: Post-deployment tests failed - service not available after ${max_attempts} attempts"
    return 1
}

# Function to rollback deployment
rollback_deployment() {
    log "Initiating rollback..."
    
    if [ -d "${HELM_CHART}" ]; then
        # Helm rollback
        if helm list -n "${NAMESPACE}" | grep -q "${RELEASE_NAME}"; then
            # Get the previous revision
            PREV_REVISION=$(helm history "${RELEASE_NAME}" --namespace "${NAMESPACE}" -o json | jq -r '.[-2].version')
            if [ "${PREV_REVISION}" != "null" ]; then
                helm rollback "${RELEASE_NAME}" "${PREV_REVISION}" --namespace "${NAMESPACE}" --wait --timeout ${DEPLOYMENT_TIMEOUT}s
                log "Helm rollback to revision ${PREV_REVISION} completed"
                return 0
            else
                log "ERROR: No previous revision found for rollback"
                return 1
            fi
        else
            log "ERROR: No existing release found for rollback"
            return 1
        fi
    else
        # Kubectl rollback - this is more complex as kubectl doesn't have built-in rollback
        # For simplicity, we'll just note that manual intervention might be needed
        log "WARNING: Automatic rollback not implemented for kubectl deployments"
        log "Please manually revert to a previous known good state"
        return 1
    fi
}

# Main execution
main() {
    log "Starting deployment process for environment: ${ENVIRONMENT}"
    log "Image: ${IMAGE_NAME}"
    log "Namespace: ${NAMESPACE}"
    
    # Check prerequisites
    check_prerequisites
    
    # Verify image signature (zero trust principle)
    if ! verify_image_signature "${IMAGE_NAME}"; then
        log "ERROR: Image signature verification failed. Aborting deployment."
        if [ "${ROLLBACK_ON_FAILURE}" = "true" ]; then
            log "Attempting to rollback to previous state..."
            rollback_deployment
        fi
        exit 1
    fi
    
    # Deploy based on available method
    if [ -d "${HELM_CHART}" ]; then
        deploy_helm "${HELM_CHART}" "${RELEASE_NAME}" "${NAMESPACE}"
    elif [ -d "${MANIFESTS_DIR}" ]; then
        deploy_kubectl "${MANIFESTS_DIR}"
    else
        log "ERROR: Neither Helm chart nor Kubernetes manifests found"
        exit 1
    fi
    
    # Run post-deployment tests
    if ! run_post_deployment_tests; then
        log "ERROR: Post-deployment tests failed"
        if [ "${ROLLBACK_ON_FAILURE}" = "true" ]; then
            log "Attempting to rollback to previous state..."
            rollback_deployment
        fi
        exit 1
    fi
    
    log "Deployment completed successfully!"
    log "Environment: ${ENVIRONMENT}"
    log "Release: ${RELEASE_NAME}"
    log "Namespace: ${NAMESPACE}"
    log "Image: ${IMAGE_NAME}"
}

# Execute main function
main "$@"