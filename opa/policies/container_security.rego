package container.security

# Container Security Policies using Open Policy Agent (OPA)
# These policies enforce security standards for container images and configurations

# Deny containers running as root
deny[{"msg": msg}] {
    container := input.container
    container.user == "0"
    msg := sprintf("Container %v runs as root (user ID: %v)", [container.name, container.user])
}

# Deny containers with privileged mode enabled
deny[{"msg": msg}] {
    container := input.container
    container.security_context.privileged == true
    msg := sprintf("Container %v runs in privileged mode", [container.name])
}

# Deny containers with excessive capabilities
deny[{"msg": msg}] {
    container := input.container
    cap := container.security_context.capabilities.add[_]
    not cap == "NET_BIND_SERVICE"
    msg := sprintf("Container %v has excessive capability: %v", [container.name, cap])
}

# Require read-only root filesystem
deny[{"msg": msg}] {
    container := input.container
    not container.security_context.read_only_root_filesystem == true
    msg := sprintf("Container %v must have read-only root filesystem", [container.name])
}

# Require dropping all unnecessary capabilities
deny[{"msg": msg}] {
    container := input.container
    not container.security_context.capabilities.drop[_] == "ALL"
    msg := sprintf("Container %v must drop all capabilities", [container.name])
}

# Require resource limits
deny[{"msg": msg}] {
    container := input.container
    not container.resources.limits
    msg := sprintf("Container %v must define resource limits", [container.name])
}

# Require resource requests
deny[{"msg": msg}] {
    container := input.container
    not container.resources.requests
    msg := sprintf("Container %v must define resource requests", [container.name])
}

# Disallow specific dangerous images
deny[{"msg": msg}] {
    container := input.container
    image := container.image
    contains(image, ":latest")
    msg := sprintf("Container %v uses 'latest' tag which is not allowed", [container.name])
}

# Require specific labels
deny[{"msg": msg}] {
    container := input.container
    not contains(container.image, "internal-registry.example.com")
    msg := sprintf("Container %v must use internal registry", [container.name])
}

# Ensure non-root user is defined
deny[{"msg": msg}] {
    container := input.container
    not container.user
    container.user != "0"
    msg := sprintf("Container %v must run as non-root user", [container.name])
}

# Ensure no sensitive paths are mounted
deny[{"msg": msg}] {
    container := input.container
    volume := container.volume_mounts[_]
    volume.mount_path == "/host"
    msg := sprintf("Container %v mounts host directory which is not allowed", [container.name])
}

# Ensure seccomp profile is set
deny[{"msg": msg}] {
    container := input.container
    not container.security_context.seccomp_profile
    msg := sprintf("Container %v must have seccomp profile defined", [container.name])
}

# Ensure AppArmor profile is set
deny[{"msg": msg}] {
    container := input.container
    not container.security_context.apparmor_profile
    msg := sprintf("Container %v must have AppArmor profile defined", [container.name])
}

# Allow specific safe configurations
allow[{"msg": msg}] {
    container := input.container
    container.user != "0"
    container.security_context.read_only_root_filesystem == true
    container.security_context.capabilities.drop[_] == "ALL"
    msg := sprintf("Container %v meets all security requirements", [container.name])
}