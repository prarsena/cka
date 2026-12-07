# cka

## Linux setup

Run `cri-setup-linux.sh`


---

## WSL2 setup

To join a WSL2 instance to an external `kubeadm` cluster as a worker node, you need a two-stage setup:

1. **Windows Host (PowerShell):** Configure `%UserProfile%\.wslconfig` to disable swap (required by `kubelet`) and enable **mirrored networking** (`networkingMode=mirrored`) so the WSL2 node receives the Windows host's LAN IP address and is reachable by your control plane and other nodes.
2. **WSL2 Ubuntu Instance (`setup-cri-wsl.sh`):** Enable `systemd` in `/etc/wsl.conf`, tolerate missing `/lib/modules` during `modprobe` (since Microsoft compiles `overlay` and `br_netfilter` directly into the WSL2 kernel), install `containerd` 2.x + `runc`, and install `kubelet` + `kubeadm`.

---

### Step 1: Windows Host Configuration (PowerShell)

Calico requires **UDP 4789** (VXLAN overlay), **TCP 179** (BGP, if enabled), and **TCP 5473** (Calico Typha) in addition to `kubelet` (`TCP 10250`) and NodePorts (`TCP 30000-32767`).

Run this in PowerShell on your Windows host first:

```powershell
# Run in PowerShell on the Windows host
$wslConfigPath = "$env:USERPROFILE\.wslconfig"

$wslConfigContent = @"
[wsl2]
swap=0
networkingMode=mirrored
autoProxy=false
"@

Set-Content -Path $wslConfigPath -Value $wslConfigContent -Encoding UTF8
Write-Host "Wrote $wslConfigPath with swap=0 and networkingMode=mirrored." -ForegroundColor Green

# Open Kubernetes + Calico CNI ports on Windows Firewall
New-NetFirewallRule -DisplayName "WSL2 Kubelet" -Direction Inbound -LocalPort 10250 -Protocol TCP -Action Allow -ErrorAction SilentlyContinue | Out-Null
New-NetFirewallRule -DisplayName "WSL2 K8s NodePorts" -Direction Inbound -LocalPort 30000-32767 -Protocol TCP -Action Allow -ErrorAction SilentlyContinue | Out-Null
New-NetFirewallRule -DisplayName "WSL2 Calico VXLAN" -Direction Inbound -LocalPort 4789 -Protocol UDP -Action Allow -ErrorAction SilentlyContinue | Out-Null
New-NetFirewallRule -DisplayName "WSL2 Calico BGP" -Direction Inbound -LocalPort 179 -Protocol TCP -Action Allow -ErrorAction SilentlyContinue | Out-Null
New-NetFirewallRule -DisplayName "WSL2 Calico Typha" -Direction Inbound -LocalPort 5473 -Protocol TCP -Action Allow -ErrorAction SilentlyContinue | Out-Null

Write-Host "Configured Windows Firewall rules for kubelet, NodePorts, and Calico (VXLAN/BGP/Typha)." -ForegroundColor Green
Write-Host "Shutting down WSL to apply .wslconfig..." -ForegroundColor Yellow
wsl --shutdown

```

*Verification:* Open a new Ubuntu WSL2 terminal and run `ip -4 addr show`—your primary network interface should show your Windows host's LAN IP address rather than a `172.x.x.x` NAT IP, and `free -h` should show `0B` of Swap.

---

### Step 2: `setup-cri-wsl.sh` (Auto-Detects Latest K8s Version)

Instead of hardcoding a minor version, this script queries `[https://dl.k8s.io/release/stable.txt](https://dl.k8s.io/release/stable.txt)` to extract the current stable minor branch (currently **v1.37**), while still allowing you to override it (e.g., `K8S_MINOR_VERSION=v1.36 ./cri-setup-wsl.sh`) if your control plane is one minor version behind.

*Verification:* Run `systemctl is-active containerd` (returns `active`) and `kubeadm version` (confirms the `v1.37.x` client/node binaries match your control plane).

---

### Step 3: Calico Configuration & `kubeadm join` Notes

* **Use VXLAN Mode in Calico:** Calico defaults to **IP-in-IP** encapsulation (IP protocol 4), which Windows Firewall and consumer routers often drop or mishandle over mirrored WSL2 interfaces. Configure Calico to use **VXLAN** (`UDP 4789`) instead—either in your Tigera `Installation` custom resource (`encapsulation: VXLAN`) or by patching the IPPool:

```bash
kubectl patch ippool default-ipv4-ippool --type=merge -p '{"spec":{"ipipMode":"Never","vxlanMode":"Always"}}'
```

* **Set a Unique `--node-name` on Join:** Because WSL2 shares your Windows hostname, join the cluster with an explicit unique node name so it doesn't collide with any Windows node or other host:

```bash
sudo kubeadm join <CONTROL_PLANE_IP>:6443 \
  --token <TOKEN> \
  --discovery-token-ca-cert-hash sha256:<HASH> \
  --node-name wsl-worker-01
```

*Verification:* From your control plane, run `kubectl get nodes -o wide` and `kubectl get pods -n calico-system -o wide`—`wsl-worker-01` should reach `Ready` status with its `calico-node` pod running cleanly.