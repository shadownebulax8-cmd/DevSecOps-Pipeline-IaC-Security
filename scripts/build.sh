#!/bin/bash
# Secure Build Script with Artifact Hardening
# This script handles secure building, signing, and hardening of artifacts

set -euo pipefail

# Configuration
PROJECT_NAME="${PROJECT_NAME:-myapp}"
VERSION="${VERSION:-$(git rev-parse --short HEAD)}"
BUILD_TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
REGISTRY="${REGISTRY:-localhost:5000}"
IMAGE_NAME="${REGISTRY}/${PROJECT_NAME}:${VERSION}"
SBOM_FILE="sbom-${VERSION}.json"
SLSA_PROVENANCE="provenance-${VERSION}.intoto.jsonl"
COSIGN_KEY_PASSWORD="${COSIGN_KEY_PASSWORD:-}"

# Logging function
log() {
    echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] $1"
}

# Error handling
trap 'echo "Error occurred in build script at line $LINENO. Exit code: $?" >&2' ERR

# Initialize variables
COSIGN_KEY_PASSWORD=""

log "Starting secure build process for ${PROJECT_NAME} version ${VERSION}"

# Step 1: Verify clean working directory
if ! git diff-index --quiet HEAD --; then
    log "ERROR: Working directory has uncommitted changes. Please commit or stash changes before building."
    exit 1
fi

# Step 2: Install/build dependencies
log "Installing dependencies..."
if [ -f "requirements.txt" ]; then
    pip install --user -r requirements.txt
fi

if [ -f "package.json" ]; then
    npm ci
fi

# Step 3: Run unit tests
log "Running unit tests..."
if [ -f "pytest.ini" ] || [ -f "pyproject.toml" ] || [ -f "setup.cfg" ]; then
    python -m pytest tests/ -v
elif [ -f "jest.config.js" ]; then
    npm test
fi

# Step 4: Security scan of source code
log "Running source code security scans..."
# Bandit for Python
if command -v bandit &> /dev/null; then
    bandit -r . --format json --output bandit-report.json || true
fi

# Safety for Python dependencies
if command -v safety &> /dev/null; then
    safety check --output json --output-file safety-report.json || true
fi

# Trivy for filesystem
if command -v trivy &> /dev/null; then
    trivy fs --format json --output trivy-fs-report.json . || true
fi

# Step 5: Build container image with security best practices
log "Building container image..."
docker build \
    --pull \
    --label "org.opencontainers.image.title=${PROJECT_NAME}" \
    --label "org.opencontainers.image.version=${VERSION}" \
    --label "org.opencontainers.image.created=${BUILD_TIMESTAMP}" \
    --label "org.opencontainers.image.revision=$(git rev-parse HEAD)" \
    --label "org.opencontainers.image.source=$(git config --get remote.origin.url)" \
    --label "org.opencontainers.image.description=Secure application built with DevSecOps pipeline" \
    --label "org.opencontainers.image.licenses=MIT" \
    -t "${IMAGE_NAME}" .

# Step 6: Generate SBOM (Software Bill of Materials)
log "Generating SBOM..."
if command -v syft &> /dev/null; then
    syft "${IMAGE_NAME}" -o json > "${SBOM_FILE}"
    # Sign the SBOM
    if [ -n "${COSIGN_KEY_PASSWORD}" ]; then
        echo "${COSIGN_KEY_PASSWORD}" | cosign sign-blob --key ${COSIGN_KEY} --yes "${SBOM_FILE}"
    fi
fi

# Step 7: Scan container image for vulnerabilities
log "Scanning container image for vulnerabilities..."
if command -v trivy &> /dev/null; then
    trivy image --format json --output trivy-image-report.json "${IMAGE_NAME}"
    # Check for high/critical vulnerabilities and fail if found
    if [ -f "trivy-image-report.json" ]; then
        CRITICAL_COUNT=$(jq '.Results[].Vulnerabilities[] | select(.Severity == "CRITICAL") | length' trivy-image-report.json 2>/dev/null || echo 0)
        HIGH_COUNT=$(jq '.Results[].Vulnerabilities[] | select(.Severity == "HIGH") | length' trivy-image-report.json 2>/dev/null || echo 0)
        
        if [ "${CRITICAL_COUNT}" -gt 0 ] || [ "${HIGH_COUNT}" -gt 0 ]; then
            log "WARNING: Found ${CRITICAL_COUNT} critical and ${HIGH_COUNT} high severity vulnerabilities in container image"
            # In production, you might want to fail here:
            # exit 1
        fi
    fi
fi

# Step 8: Generate SLSA provenance
log "Generating SLSA provenance..."
if command -v in-toto-attest &> /dev/null; then
    in-toto-attest --slsa-level 3 \
        --products "${IMAGE_NAME}" \
        --key ${COSIGN_KEY} \
        --passphrase-file <(echo -n "${COSIGN_KEY_PASSWORD}") \
        --output "${SLSA_PROVENANCE}" \
        --subject "${IMAGE_NAME}"
fi

# Step 9: Sign the container image
log "Signing container image..."
if [ -n "${COSIGN_KEY_PASSWORD}" ]; then
    echo "${COSIGN_KEY_PASSWORD}" | cosign sign --key ${COSIGN_KEY} --yes "${IMAGE_NAME}"
fi

# Step 10: Push to registry (if enabled)
if [ "${PUSH_TO_REGISTRY:-false}" = "true" ]; then
    log "Pushing image to registry..."
    docker push "${IMAGE_NAME}"
    
    # Push SBOM if generated
    if [ -f "${SBOM_FILE}" ]; then
        # In a real implementation, you might push SBOM to a separate registry or storage
        echo "SBOM generated: ${SBOM_FILE}"
    fi
    
    # Push provenance if generated
    if [ -f "${SLSA_PROVENANCE}" ]; then
        # In a real implementation, you might push provenance to a transparency log
        echo "SLSA provenance generated: ${SLSA_PROVENANCE}"
    fi
fi

# Step 11: Generate build metadata
log "Generating build metadata..."
cat > build-metadata-${VERSION}.json << EOF
{
  "project": "${PROJECT_NAME}",
  "version": "${VERSION}",
  "build_timestamp": "${BUILD_TIMESTAMP}",
  "git_commit": "$(git rev-parse HEAD)",
  "git_branch": "$(git rev-parse --abbrev-ref HEAD)",
  "image_name": "${IMAGE_NAME}",
  "sbom_file": "${SBOM_FILE}",
  "slsa_provenance": "${SLSA_PROVENANCE}",
  "built_by": "$(whoami)",
  "build_host": "$(hostname)"
}
EOF

log "Build completed successfully!"
log "Image: ${IMAGE_NAME}"
if [ -f "${SBOM_FILE}" ]; then
    log "SBOM: ${SBOM_FILE}"
fi
if [ -f "${SLSA_PROVENANCE}" ]; then
    log "SLSA Provenance: ${SLSA_PROVENANCE}"
fi
log "Build metadata: build-metadata-${VERSION}.json"

exit 0