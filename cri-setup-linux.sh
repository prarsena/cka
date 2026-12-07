#!/bin/bash
set -euo pipefail

# Harmonized with: https://kubernetes.io/docs/setup/production-environment/container-runtimes/
# Run on: Each node in a cluster 
# Purpose: Installs a container runtime so that Pods can run


OS_TYPE=$(uname -s)
ARCH=$(uname -m)

# 1. Handle macOS Apple Silicon (Darwin arm64) vs Linux
if [ "$OS_TYPE" = "Darwin" ]; then
    echo "macOS ($ARCH) detected."
    echo "Kubernetes nodes require a Linux kernel (cgroups, overlayfs, systemd)."
    echo "To run this setup on Apple Silicon, launch an Ubuntu ARM64 VM first (e.g., via Lima, Multipass, or OrbStack) and execute this script inside the VM."
    exit 1
fi

# 2. Map Architecture (supports x86_64 and ARM64/aarch64 Linux VMs)
case "$ARCH" in
    x86_64)  PLATFORM="amd64" ;;
    aarch64|arm64) PLATFORM="arm64" ;;
    *) echo "Unsupported architecture: $ARCH"; exit 1 ;;
esac

MYOS=$(awk -F= '/^NAME/{print $2}' /etc/os-release | tr -d '"')

if [ "$MYOS" = "Ubuntu" ]; then
    sudo apt-get update && sudo apt-get install -y jq curl wget vim git

    # 3. Kernel modules & sysctl prerequisites (K8s docs + CNI safety)
    cat <<- EOF | sudo tee /etc/modules-load.d/k8s.conf
overlay
br_netfilter
EOF
    sudo modprobe overlay
    sudo modprobe br_netfilter

    cat <<- EOF | sudo tee /etc/sysctl.d/k8s.conf
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
EOF
    sudo sysctl --system

    # 4. Install latest containerd
    CONTAINERD_VERSION=$(curl -s https://api.github.com/repos/containerd/containerd/releases/latest | jq -r '.tag_name')
    CONTAINERD_VERSION=${CONTAINERD_VERSION#v}
    wget -q "https://github.com/containerd/containerd/releases/download/v${CONTAINERD_VERSION}/containerd-${CONTAINERD_VERSION}-linux-${PLATFORM}.tar.gz"
    sudo tar xzf "containerd-${CONTAINERD_VERSION}-linux-${PLATFORM}.tar.gz" -C /usr/local
    rm -f "containerd-${CONTAINERD_VERSION}-linux-${PLATFORM}.tar.gz"

    # 5. Generate default config (auto-matches containerd 2.x schema) & enable SystemdCgroup
    sudo mkdir -p /etc/containerd
    containerd config default | sudo tee /etc/containerd/config.toml > /dev/null
    sudo sed -i 's/SystemdCgroup = false/SystemdCgroup = true/g' /etc/containerd/config.toml

    # 6. Install runc
    RUNC_VERSION=$(curl -s https://api.github.com/repos/opencontainers/runc/releases/latest | jq -r '.tag_name')
    wget -q "https://github.com/opencontainers/runc/releases/download/${RUNC_VERSION}/runc.${PLATFORM}"
    sudo install -m 755 "runc.${PLATFORM}" /usr/local/sbin/runc
    rm -f "runc.${PLATFORM}"

    # 7. Configure and start systemd service
    sudo mkdir -p /usr/local/lib/systemd/system
    wget -q https://raw.githubusercontent.com/containerd/containerd/main/containerd.service -O /tmp/containerd.service
    sudo mv /tmp/containerd.service /usr/local/lib/systemd/system/containerd.service
    sudo systemctl daemon-reload
    sudo systemctl enable --now containerd

    # 8. Disable AppArmor profile for runc if present
    if [ -f /etc/apparmor.d/runc ]; then
        sudo ln -sf /etc/apparmor.d/runc /etc/apparmor.d/disable/
        sudo apparmor_parser -R /etc/apparmor.d/runc || true
    fi

    touch /tmp/container.txt
    echo "containerd v${CONTAINERD_VERSION} (${PLATFORM}) configured successfully with SystemdCgroup = true."
else
    echo "Unsupported OS: $MYOS. This script targets Ubuntu."
    exit 1
fi