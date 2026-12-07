#!/usr/bin/env bash
# Option A: build a target VM. Option B: create an Azure Files share and copy with AzCopy (keeps SMB ACLs).
#   RG=rg-prod-files LOC=eastus VNET_RG=rg-net VNET=vnet-spoke SUBNET=snet-app ./build-and-copy.sh vm
#   RG=rg-prod-files LOC=eastus SA=stfilesprod01 SHARE=finance SRC='D:\Shares\Finance' ./build-and-copy.sh files
set -eo pipefail

case "$1" in
  vm)
    for v in RG LOC VNET_RG VNET SUBNET; do
      if [ -z "$(printenv $v)" ]; then echo "Set $v first"; exit 1; fi
    done
    read -rsp "Local admin password: " PW; echo
    SUBNET_ID=$(az network vnet subnet show -g "$VNET_RG" --vnet-name "$VNET" -n "$SUBNET" --query id -o tsv)
    az group create -n "$RG" -l "$LOC" -o none
    az vm create -g "$RG" -n vm-fs01 --image MicrosoftWindowsServer:WindowsServer:2022-datacenter-azure-edition:latest \
      --size Standard_D4s_v5 --subnet "$SUBNET_ID" --public-ip-address "" --nsg "" \
      --security-type TrustedLaunch --enable-secure-boot true --enable-vtpm true \
      --accelerated-networking true --zone 1 \
      --data-disk-sizes-gb 512 --storage-sku Premium_LRS \
      --admin-username azadmin --admin-password "$PW" -o table
    ;;
  files)
    for v in RG LOC SA SHARE SRC; do
      if [ -z "$(printenv $v)" ]; then echo "Set $v first"; exit 1; fi
    done
    az group create -n "$RG" -l "$LOC" -o none
    az storage account create -g "$RG" -n "$SA" -l "$LOC" --sku Premium_ZRS --kind FileStorage \
      --https-only true --min-tls-version TLS1_2 --allow-blob-public-access false -o none
    az storage share-rm create -g "$RG" --storage-account "$SA" -n "$SHARE" --quota 1024 -o none
    echo "Next (portal or AzFilesHybrid): join $SA to AD DS and assign share-level RBAC before copying."
    EXP=$(date -u -d "+1 day" '+%Y-%m-%dT%H:%MZ')
    SAS=$(az storage share generate-sas --account-name "$SA" -n "$SHARE" --permissions rwdlc --expiry "$EXP" -o tsv \
          --account-key "$(az storage account keys list -g "$RG" -n "$SA" --query [0].value -o tsv)")
    echo "Run on the source file server (AzCopy v10), keeps NTFS ACLs and timestamps:"
    echo "  azcopy sync \"$SRC\" \"https://$SA.file.core.windows.net/$SHARE?<SAS>\" --recursive --preserve-smb-permissions=true --preserve-smb-info=true"
    echo "SAS (valid 24h, do not store): $SAS"
    ;;
  *)
    echo "Usage: $0 vm | files"; exit 1 ;;
esac
