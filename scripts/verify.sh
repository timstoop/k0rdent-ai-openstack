#!/usr/bin/env bash
# Show the state of the mothership: nodes, k0rdent Enterprise, the OpenStack
# templates the child clusters need, and the cloud add-ons.
set -uo pipefail

echo "== Nodes"
kubectl get nodes -o wide

echo "== k0rdent Enterprise"
kubectl get management -o wide

echo "== OpenStack templates (needed for the child clusters)"
kubectl get providertemplates,clustertemplates -A | grep -i -e NAME -e openstack

echo "== Cloud add-ons"
kubectl -n kube-system get pods | grep -e NAME -e openstack -e csi-cinder
kubectl get storageclass
