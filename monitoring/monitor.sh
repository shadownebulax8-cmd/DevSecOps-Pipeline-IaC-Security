#!/bin/bash
# Runtime Monitoring Script for Dynamic Analysis
# This script handles runtime security monitoring and anomaly detection

set -euo pipefail

# Configuration
NAMESPACE="${NAMESPACE:-monitoring}"
PROMETHEUS_ENDPOINT="${PROMETHEUS_ENDPOINT:-http://prometheus:9090}"
ALERTMANAGER_ENDPOINT="${ALERTMANAGER_ENDPOINT:-http://alertmanager:9093}"
LOKI_ENDPOINT="${LOKI_ENDPOINT:-http://loki:3100}"
CHECK_INTERVAL="${CHECK_INTERVAL:-30}"  # seconds
THRESHOLD_CPU="${THRESHOLD_CPU:-80}"    # percentage
THRESHOLD_MEMORY="${THRESHOLD_MEMORY:-85}"  # percentage
THRESHOLD_RESTARTS="${THRESHOLD_RESTARTS:-5}"  # count within interval

# Logging function
log() {
    echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] $1"
}

# Error handling
trap 'echo "Error occurred in monitor script at line $LINENO. Exit code: $?" >&2' ERR

# Function to check if required tools are available
check_dependencies() {
    log "Checking dependencies..."
    
    local deps=("curl" "jq")
    for dep in "${deps[@]}"; do
        if ! command -v "$dep" &> /dev/null; then
            echo "Error: $dep is not installed"
            exit 1
        fi
    done
    
    log "Dependencies check passed"
}

# Function to get pod metrics from Prometheus
get_pod_metrics() {
    local namespace="$1"
    local pod_name="$2"
    
    # Query CPU usage (cores)
    local cpu_query="sum(rate(container_cpu_user_seconds_total{namespace=\"${namespace}\",pod=\"${pod_name}\"}[5m])) by (pod)"
    local cpu_usage=$(curl -s "${PROMETHEUS_ENDPOINT}/api/v1/query?query=${cpu_query}" | jq -r '.data.result[0].value[1]' 2>/dev/null || echo "0")
    
    # Query memory usage (bytes)
    local memory_query="sum(container_memory_working_set_bytes{namespace=\"${namespace}\",pod=\"${pod_name}\"}) by (pod)"
    local memory_usage=$(curl -s "${PROMETHEUS_ENDPOINT}/api/v1/query?query=${memory_query}" | jq -r '.data.result[0].value[1]' 2>/dev/null || echo "0")
    
    # Query restart count
    local restart_query="sum(kube_pod_container_status_restarts_total{namespace=\"${namespace}\",pod=\"${pod_name}\"}) by (pod)"
    local restart_count=$(curl -s "${PROMETHEUS_ENDPOINT}/api/v1/query?query=${restart_query}" | jq -r '.data.result[0].value[1]' 2>/dev/null || echo "0")
    
    echo "{\"cpu\":\"${cpu_usage}\",\"memory\":\"${memory_usage}\",\"restarts\":\"${restart_count}\"}"
}

# Function to get node metrics from Prometheus
get_node_metrics() {
    local node_name="$1"
    
    # Query node CPU usage
    local cpu_query="sum(rate(node_cpu_seconds_total{mode!=\"idle\",instance=~\"${node_name}.*\"}[5m])) by (instance)"
    local cpu_usage=$(curl -s "${PROMETHEUS_ENDPOINT}/api/v1/query?query=${cpu_query}" | jq -r '.data.result[0].value[1]' 2>/dev/null || echo "0")
    
    # Query node memory usage
    local memory_query="(node_memory_MemTotal_bytes - node_memory_MemAvailable_bytes{instance=~\"${node_name}.*\"})"
    local memory_usage=$(curl -s "${PROMETHEUS_ENDPOINT}/api/v1/query?query=${memory_query}" | jq -r '.data.result[0].value[1]' 2>/dev/null || echo "0")
    
    # Query node disk usage
    local disk_query="(node_filesystem_size_bytes{instance=~\"${node_name}.*\"} - node_filesystem_free_bytes{instance=~\"${node_name}.*\"})"
    local disk_usage=$(curl -s "${PROMETHEUS_ENDPOINT}/api/v1/query?query=${disk_query}" | jq -r '.data.result[0].value[1]' 2>/dev/null || echo "0")
    
    echo "{\"cpu\":\"${cpu_usage}\",\"memory\":\"${memory_usage}\",\"disk\":\"${disk_usage}\"}"
}

# Function to check for security anomalies in logs
check_log_anomalies() {
    local namespace="$1"
    local pod_name="$2"
    local time_window="$3"  # e.g., "5m"
    
    # Look for common attack patterns in logs
    local patterns=(
        "failed password"
        "authentication failure"
        "invalid user"
        "root.*login"
        "privilege escalation"
        "sudo:.*incorrect password"
        "connection refused"
        "segmentation fault"
        "buffer overflow"
        "null byte injection"
        "eval.*base64_decode"
        "system\(.*\)"
        "exec.*bash"
        "wget.*http"
        "curl.*http"
        "nc.*-lvp"
        "bash -i"
    )
    
    local anomalies_found=0
    
    for pattern in "${patterns[@]}"; do
        # Query Loki for logs matching the pattern
        local query='{namespace="'"${namespace}"'",pod="'"${pod_name}"'"} |~ "'"${pattern}"'"'
        local encoded_query=$(echo -n "${query}" | jq -sRr @uri)
        local count=$(curl -s "${LOKI_ENDPOINT}/loki/api/v1/query_range?query=${encoded_query}&limit=1000" | jq -r '.data.result[0].values | length' 2>/dev/null || echo "0")
        
        if [ "${count}" -gt 0 ]; then
            log "WARNING: Found ${count} instances of pattern '${pattern}' in logs for pod ${pod_name}"
            ((anomalies_found+=count))
        fi
    done
    
    echo "${anomalies_found}"
}

# Function to check network anomalies
check_network_anomalies() {
    local namespace="$1"
    local pod_name="$2"
    
    # Check for unusual network connections
    local unusual_ports_query="sum(rate(container_network_receive_bytes_total{namespace=\"${namespace}\",pod=\"${pod_name}\",interface!=\"lo\"}[5m])) by (pod)"
    local rx_bytes=$(curl -s "${PROMETHEUS_ENDPOINT}/api/v1/query?query=${unusual_ports_query}" | jq -r '.data.result[0].value[1]' 2>/dev/null || echo "0")
    
    local unusual_ports_query_tx="sum(rate(container_network_transmit_bytes_total{namespace=\"${namespace}\",pod=\"${pod_name}\",interface!=\"lo\"}[5m])) by (pod)"
    local tx_bytes=$(curl -s "${PROMETHEUS_ENDPOINT}/api/v1/query?query=${unusual_ports_query_tx}" | jq -r '.data.result[0].value[1]' 2>/dev/null || echo "0")
    
    # Convert to human readable and check thresholds
    local rx_mb=$(echo "scale=2; ${rx_bytes}/1024/1024" | bc)
    local tx_mb=$(echo "scale=2; ${tx_bytes}/1024/1024" | bc)
    
    # Alert if network usage is unusually high (example threshold: 100 MB/min)
    if (( $(echo "${rx_mb} > 100" | bc -l) )) || (( $(echo "${tx_mb} > 100" | bc -l) )); then
        log "WARNING: High network usage detected for pod ${pod_name}: RX=${rx_mb}MB, TX=${tx_mb}MB"
        return 1
    fi
    
    return 0
}

# Function to send alert to Alertmanager
send_alert() {
    local alert_name="$1"
    local description="$2"
    local severity="$3"
    local instance="$4"
    
    # Create alert in the format Alertmanager expects
    local alert_data=$(cat <<EOF
[
  {
    "labels": {
      "alertname": "${alert_name}",
      "severity": "${severity}",
      "instance": "${instance}",
      "job": "kubernetes-monitoring"
    },
    "annotations": {
      "summary": "${alert_name}",
      "description": "${description}"
    }
  }
]
EOF
)
    
    # Send to Alertmanager
    curl -s -X POST "${ALERTMANAGER_ENDPOINT}/api/v1/alerts" \
        -H "Content-Type: application/json" \
        -d "${alert_data}" > /dev/null
    
    log "Alert sent: ${alert_name} - ${description}"
}

# Function to monitor a specific pod
monitor_pod() {
    local namespace="$1"
    local pod_name="$2"
    
    log "Monitoring pod: ${pod_name} in namespace ${namespace}"
    
    # Get metrics
    local metrics=$(get_pod_metrics "${namespace}" "${pod_name}")
    local cpu=$(echo "${metrics}" | jq -r '.cpu')
    local memory=$(echo "${metrics}" | jq -r '.memory')
    local restarts=$(echo "${metrics}" | jq -r '.restarts')
    
    # Get pod info for node assignment
    local pod_info=$(kubectl get pod "${pod_name}" -n "${namespace}" -o json)
    local node_name=$(echo "${pod_info}" | jq -r '.spec.nodeName')
    
    # Check thresholds
    local alerts=()
    
    # CPU check
    if (( $(echo "${cpu} > ${THRESHOLD_CPU}" | bc -l) )); then
        alerts+=("High CPU usage: ${cpu}% (threshold: ${THRESHOLD_CPU}%)")
    fi
    
    # Memory check
    if (( $(echo "${memory} > ${THRESHOLD_MEMORY}" | bc -l) )); then
        alerts+=("High memory usage: ${memory}% (threshold: ${THRESHOLD_MEMORY}%)")
    fi
    
    # Restart check
    if [ "${restarts}" -gt "${THRESHOLD_RESTARTS}" ]; then
        alerts+=("High restart count: ${restarts} (threshold: ${THRESHOLD_RESTARTS})")
    fi
    
    # Node-level checks (if we have a node)
    if [ "${node_name}" != "null" ] && [ "${node_name}" != "" ]; then
        local node_metrics=$(get_node_metrics "${node_name}")
        local node_cpu=$(echo "${node_metrics}" | jq -r '.cpu')
        local node_memory=$(echo "${node_metrics}" | jq -r '.memory')
        local node_disk=$(echo "${node_metrics}" | jq -r '.disk')
        
        # Node CPU check (80% threshold)
        if (( $(echo "${node_cpu} > 0.8" | bc -l) )); then
            alerts+=("Node ${node_name} high CPU usage: ${node_cpu}")
        fi
        
        # Node memory check (85% threshold)
        if (( $(echo "${node_memory} > 0.85" | bc -l) )); then
            alerts+=("Node ${node_name} high memory usage: ${node_memory}")
        fi
        
        # Node disk check (90% threshold)
        if (( $(echo "${node_disk} > 0.9" | bc -l) )); then
            alerts+=("Node ${node_name} high disk usage: ${node_disk}")
        fi
    fi
    
    # Log anomaly check
    local anomaly_count=$(check_log_anomalies "${namespace}" "${pod_name}" "5m")
    if [ "${anomaly_count}" -gt 0 ]; then
        alerts+=("Log anomalies detected: ${anomaly_count} suspicious patterns found")
    fi
    
    # Network anomaly check
    if check_network_anomalies "${namespace}" "${pod_name}"; then
        alerts+=("Network anomaly detected")
    fi
    
    # Send alerts if any thresholds were exceeded
    if [ ${#alerts[@]} -gt 0 ]; then
        for alert in "${alerts[@]}"; do
            send_alert "PodSecurityAlert" "${alert}" "warning" "${pod_name}.${namespace}"
        done
        return 1
    fi
    
    return 0
}

# Function to get all pods in a namespace
get_pods_in_namespace() {
    local namespace="$1"
    kubectl get pods -n "${namespace}" -o json | jq -r '.items[].metadata.name' 2>/dev/null || echo ""
}

# Main monitoring loop
main() {
    log "Starting runtime monitoring..."
    
    # Check dependencies
    check_dependencies
    
    # Monitor namespaces (add or remove as needed)
    local namespaces=("default" "staging" "production")
    
    while true; do
        for namespace in "${namespaces[@]}"; do
            log "Checking namespace: ${namespace}"
            
            # Get pods in namespace
            local pods=$(get_pods_in_namespace "${namespace}")
            
            if [ -z "${pods}" ]; then
                log "No pods found in namespace ${namespace}"
                continue
            fi
            
            # Monitor each pod
            for pod in ${pods}; do
                # Skip if pod is not ready
                local ready=$(kubectl get pod "${pod}" -n "${namespace}" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}')
                if [ "${ready}" != "True" ]; then
                    continue
                fi
                
                # Monitor the pod
                if ! monitor_pod "${namespace}" "${pod}"; then
                    log "Issues detected with pod ${pod} in namespace ${namespace}"
                fi
            done
        done
        
        log "Monitoring cycle complete. Sleeping for ${CHECK_INTERVAL} seconds..."
        sleep "${CHECK_INTERVAL}"
    done
}

# Execute main function
main "$@"