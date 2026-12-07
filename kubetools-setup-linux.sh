#!/bin/bash
set -euo pipefail

# Harmonized with: https://kubernetes.io/docs/setup/production-environment/tools/kubeadm/install-kubeadm/
# Pairs with cri-setup-linux.sh (containerd 2.x)

# 1. Verify Linux OS and supported architecture
if [ "$(uname -s)" != "Linux" ]; then
    echo "This script targets Linux (Ubuntu/Debian). For WSL2, use setup-cri-wsl.sh."
    exit 1
fi

ARCH=$(uname -m)
case "$ARCH" in
    x86_64|aarch64|arm64) ;;
    *) echo "Unsupported architecture: $ARCH"; exit 1 ;;
esac

# 2. Verify containerd CRI runtime is active before installing kubetools
if ! systemctl is-active --quiet containerd; then
    echo "ERROR: containerd is not running. Run ./cri-setup-linux.sh first."
    exit 1
fi

# 3. Disable swap (kubeadm preflight requirement)
if [ "$(swapon --show | wc -l)" -gt 0 ]; then
    echo "Disabling active swap..."
    sudo swapoff -a
fi
# Comment out swap entries in /etc/fstab so swap stays off across reboots
sudo sed -i '/\sswap\s/s/^/#/' /etc/fstab

# 4. Install apt repository prerequisites & kubeadm runtime dependencies
sudo apt-get update
sudo apt-get install -y apt-transport-https ca-certificates curl gpg conntrack socat

# 5. Resolve latest stable Kubernetes minor version (or honor K8S_MINOR_VERSION override)
if [ -z "${K8S_MINOR_VERSION:-}" ]; then
    LATEST_STABLE=$(curl -fsSL https://dl.k8s.io/release/stable.txt)
    K8S_MINOR_VERSION=$(echo "$LATEST_STABLE" | cut -d. -f1,2)
fi
echo "Configuring Kubernetes repository for ${K8S_MINOR_VERSION}..."

# 6. Add community-owned pkgs.k8s.io repository with strict permissions
sudo mkdir -p -m 755 /etc/apt/keyrings
curl -fsSL "https://pkgs.k8s.io/core:/stable:/${K8S_MINOR_VERSION}/deb/Release.key" \
    | sudo gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
sudo chmod 644 /etc/apt/keyrings/kubernetes-apt-keyring.gpg

echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/${K8S_MINOR_VERSION}/deb/ /" \
    | sudo tee /etc/apt/sources.list.d/kubernetes.list > /dev/null
sudo chmod 644 /etc/apt/sources.list.d/kubernetes.list

# 7. Install and hold kubelet, kubeadm, and kubectl
sudo apt-get update
sudo apt-get install -y kubelet kubeadm kubectl
sudo apt-mark hold kubelet kubeadm kubectl

# 8. Configure crictl default runtime endpoint (prevents crictl deprecation warnings)
sudo tee /etc/crictl.yaml > /dev/null << 'EOF'
runtime-endpoint: unix:///run/containerd/containerd.sock
image-endpoint: unix:///run/containerd/containerd.sock
timeout: 10
debug: false
EOF

# 9. Enable kubelet service (it will crash-loop cleanly until kubeadm init or join runs)
sudo systemctl daemon-reload
sudo systemctl enable --now kubelet

echo "=================================================================="
echo "kubetools (${K8S_MINOR_VERSION}) installed and held successfully."
echo "Next steps:"
echo "  Control Plane: sudo kubeadm init --pod-network-cidr=192.168.0.0/16"
echo "  Worker Node:   sudo kubeadm join <control-plane-ip>:6443 --token ... --discovery-token-ca-cert-hash ..."
echo "=================================================================="