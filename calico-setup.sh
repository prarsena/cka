#!/bin/bash
set -euo pipefail

CALICO_VERSION="${CALICO_VERSION:-v3.33.0}"
POD_CIDR="${POD_CIDR:-192.168.0.0/16}"

echo "Installing Tigera Operator (${CALICO_VERSION})..."
kubectl create -f "https://raw.githubusercontent.com/projectcalico/calico/${CALICO_VERSION}/manifests/tigera-operator.yaml"

echo "Waiting for Tigera CRDs..."
kubectl wait --for=condition=Established crd/installations.operator.tigera.io --timeout=90s
kubectl wait --for=condition=Established crd/apiservers.operator.tigera.io --timeout=90s

echo "Applying Calico Installation (CIDR: ${POD_CIDR}, Encapsulation: VXLAN)..."
cat << EOF | kubectl apply -f -
apiVersion: operator.tigera.io/v1
kind: Installation
metadata:
  name: default
spec:
  calicoNetwork:
    ipPools:
    - name: default-ipv4-ippool
      blockSize: 26
      cidr: ${POD_CIDR}
      encapsulation: VXLAN
      natOutgoing: Enabled
      nodeSelector: all()
---
apiVersion: operator.tigera.io/v1
kind: APIServer
metadata:
  name: default
spec: {}
EOF

echo "Waiting for calico-system pods to become ready..."
kubectl rollout status daemonset/calico-node -n calico-system --timeout=180s
kubectl get nodes -o wide