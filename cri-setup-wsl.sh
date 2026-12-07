#!/bin/bash
set -euo pipefail

# Harmonized for WSL2 Ubuntu Worker Node joining an external kubeadm cluster with Calico

# 1. Verify we are running inside WSL2
if ! grep -qiE "(microsoft|wsl)" /proc/version; then
    echo "This script is specifically for WSL2. Use setup-cri-linux.sh on native Linux."
    exit 1
fi

ARCH=$(uname -m)
case "$ARCH" in
    x86_64)        PLATFORM="amd64" ;;
    aarch64|arm64) PLATFORM="arm64" ;;
    *) echo "Unsupported architecture: $ARCH"; exit 1 ;;
esac

# 2. Ensure systemd is configured in /etc/wsl.conf
if ! grep -q "systemd=true" /etc/wsl.conf 2>/dev/null; then
    echo "Configuring systemd=true in /etc/wsl.conf..."
    sudo tee /etc/wsl.conf > /dev/null << 'EOF'
[boot]
systemd=true
EOF
fi

if [ "$(ps -p 1 -o comm=)" != "systemd" ]; then
    echo "=================================================================="
    echo "ACTION REQUIRED: systemd was just enabled in /etc/wsl.conf."
    echo "Run 'wsl --shutdown' in Windows PowerShell, reopen Ubuntu,"
    echo "and re-run ./setup-cri-wsl.sh to finish installing containerd & kubelet."
    echo "=================================================================="
    exit 0
fi

# 3. Verify swap is disabled
if [ "$(swapon --show | wc -l)" -gt 0 ]; then
    echo "WARNING: Swap is active. Ensure 'swap=0' is set in Windows %UserProfile%\.wslconfig and run 'wsl --shutdown'."
    sudo swapoff -a || true
fi

# 4. Install dependencies (including ipset/conntrack/iptables needed by Calico)
sudo apt-get update
sudo apt-get install -y jq curl wget vim git apt-transport-https ca-certificates gpg conntrack socat ipset iptables

# 5. Kernel modules & sysctl (WSL2 compiles overlay & br_netfilter into the kernel)
cat << 'EOF' | sudo tee /etc/modules-load.d/k8s.conf > /dev/null
overlay
br_netfilter
EOF
sudo modprobe overlay 2>/dev/null || echo "Note: 'overlay' is built into the WSL2 kernel."
sudo modprobe br_netfilter 2>/dev/null || echo "Note: 'br_netfilter' is built into the WSL2 kernel."

cat << 'EOF' | sudo tee /etc/sysctl.d/k8s.conf > /dev/null
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
EOF
sudo sysctl --system

# 6. Install latest containerd (2.x)
CONTAINERD_VERSION=$(curl -s https://api.github.com/repos/containerd/containerd/releases/latest | jq -r '.tag_name')
CONTAINERD_VERSION=${CONTAINERD_VERSION#v}
wget -q "https://github.com/containerd/containerd/releases/download/v${CONTAINERD_VERSION}/containerd-${CONTAINERD_VERSION}-linux-${PLATFORM}.tar.gz"
sudo tar xzf "containerd-${CONTAINERD_VERSION}-linux-${PLATFORM}.tar.gz" -C /usr/local
rm -f "containerd-${CONTAINERD_VERSION}-linux-${PLATFORM}.tar.gz"

# Generate default config (matches containerd 2.x schema) & enable SystemdCgroup
sudo mkdir -p /etc/containerd
containerd config default | sudo tee /etc/containerd/config.toml > /dev/null
sudo sed -i 's/SystemdCgroup = false/SystemdCgroup = true/g' /etc/containerd/config.toml

# 7. Install runc
RUNC_VERSION=$(curl -s https://api.github.com/repos/opencontainers/runc/releases/latest | jq -r '.tag_name')
wget -q "https://github.com/opencontainers/runc/releases/download/${RUNC_VERSION}/runc.${PLATFORM}"
sudo install -m 755 "runc.${PLATFORM}" /usr/local/sbin/runc
rm -f "runc.${PLATFORM}"

# 8. Configure and start containerd systemd service
sudo mkdir -p /usr/local/lib/systemd/system
wget -q https://raw.githubusercontent.com/containerd/containerd/main/containerd.service -O /tmp/containerd.service
sudo mv /tmp/containerd.service /usr/local/lib/systemd/system/containerd.service
sudo systemctl daemon-reload
sudo systemctl enable --now containerd

# 9. Resolve latest Kubernetes minor version (e.g., v1.37) unless overridden
if [ -z "${K8S_MINOR_VERSION:-}" ]; then
    LATEST_STABLE=$(curl -fsSL https://dl.k8s.io/release/stable.txt)
    K8S_MINOR_VERSION=$(echo "$LATEST_STABLE" | cut -d. -f1,2)
fi
echo "Installing Kubernetes ${K8S_MINOR_VERSION} packages..."

sudo mkdir -p -m 755 /etc/apt/keyrings
curl -fsSL "https://pkgs.k8s.io/core:/stable:/${K8S_MINOR_VERSION}/deb/Release.key" | sudo gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/${K8S_MINOR_VERSION}/deb/ /" | sudo tee /etc/apt/sources.list.d/kubernetes.list > /dev/null

sudo apt-get update
sudo apt-get install -y kubelet kubeadm kubectl
sudo apt-mark hold kubelet kubeadm kubectl

# 10. Pin kubelet node-ip to the primary LAN/mirrored IP
PRIMARY_IP=$(ip -4 route get 1.1.1.1 | awk '{for(i=1;i<=NF;i++) if ($i=="src") print $(i+1)}')
echo "KUBELET_EXTRA_ARGS=--node-ip=${PRIMARY_IP}" | sudo tee /etc/default/kubelet > /dev/null
sudo systemctl daemon-reload
sudo systemctl enable --now kubelet

echo "=================================================================="
echo "WSL2 worker node ready (K8s ${K8S_MINOR_VERSION}, containerd v${CONTAINERD_VERSION}, IP: ${PRIMARY_IP})."
echo "Run your kubeadm join command with --node-name wsl-worker-01"
echo "=================================================================="