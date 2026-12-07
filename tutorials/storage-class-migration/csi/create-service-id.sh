#!/usr/bin/env bash
# Creates the IBM Cloud service ID the File Storage CSI driver uses on sno-v5,
# with the narrowest access found so far, and saves its API key to a file
# only you can read. The key is never printed.
#
# Access:
#   - Editor on VPC Infrastructure in openshift-v5-rg (the shares and their
#     mount target interfaces are created there).
#   - Editor on the one subnet the mount targets use, and on the one
#     security group the node is in (both are in the shared Default group).
#   - Operator on the VPC (attach a mount target to it; cannot change or
#     delete the VPC) and Viewer on the bare metal server.
#   - Viewer on the two resource groups.
set -euo pipefail

SID=file-csi-sno-v5
: "${SUBNET_ID:?Set SUBNET_ID to the ID of the worker subnet, as the tutorial shows}"
: "${SG_ID:?Set SG_ID to the ID of the node security group, as the tutorial shows}"
: "${VPC_ID:?Set VPC_ID to the ID of the VPC, as the tutorial shows}"
SERVER_ID=$(ibmcloud is bare-metal-servers --output json | jq -r '.[] | select(.name|test("sno-v5")) | .id' | head -1)

ibmcloud iam service-id-create "$SID" -d "File CSI driver on sno-v5"

ibmcloud iam service-policy-create "$SID" --roles Editor --service-name is --resource-group-name openshift-v5-rg -f
ibmcloud iam service-policy-create "$SID" --roles Editor --service-name is --attributes "subnetId=$SUBNET_ID" -f
ibmcloud iam service-policy-create "$SID" --roles Editor --service-name is --attributes "securityGroupId=$SG_ID" -f
ibmcloud iam service-policy-create "$SID" --roles Operator --service-name is --attributes "vpcId=$VPC_ID" -f
ibmcloud iam service-policy-create "$SID" --roles Viewer --service-name is --attributes "bareMetalServerId=$SERVER_ID" -f
for RG in openshift-v5-rg Default; do
  ibmcloud iam service-policy-create "$SID" --roles Viewer --resource-type resource-group \
    --resource "$(ibmcloud resource group "$RG" --output json | jq -r '.[0].id')" -f
done

umask 077
ibmcloud iam service-api-key-create "$SID-key" "$SID" --file ~/file-csi-sno-v5-key.json -f -q > /dev/null
test -s ~/file-csi-sno-v5-key.json && echo "key saved to ~/file-csi-sno-v5-key.json"
ibmcloud iam service-policies "$SID" --output json | jq -r '.[] | "\(.roles[0].display_name) \(.resources[0].attributes | map("\(.name)=\(.value)") | join(","))"'
