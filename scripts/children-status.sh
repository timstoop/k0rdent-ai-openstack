#!/usr/bin/env bash
# Phase 4: how far k0rdent got with the child clusters. Names and conditions
# only; no object is printed whole.
set -uo pipefail

ns=${K0RDENT_NAMESPACE:-k0rdent}

echo "== ClusterDeployments"
kubectl -n "$ns" get clusterdeployments.k0rdent.mirantis.com

echo "== Conditions that are not True"
kubectl -n "$ns" get clusterdeployments.k0rdent.mirantis.com -o json |
    jq -r '.items[] | .metadata.name as $n | .status.conditions[]? | select(.status != "True") | "\($n)  \(.type)=\(.status)  \(.reason // "")  \(.message // "" | .[0:160])"'

echo "== Cluster API machines"
kubectl -n "$ns" get machines.cluster.x-k8s.io -o wide

echo "== OpenStack servers (per machine)"
kubectl -n "$ns" get openstackmachines.infrastructure.cluster.x-k8s.io \
    -o custom-columns='NAME:.metadata.name,READY:.status.ready,STATE:.status.instanceState,FLAVOR:.spec.flavor'
