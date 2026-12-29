# Build a Hyper-V host on IBM Cloud VPC as a migration source

<!-- evidence: executed where=sno-v5 date=2026-11-13 -->

Create one Windows Server Hyper-V host on an IBM Cloud VPC virtual server, with a running Ubuntu VM, ready for the Migration Toolkit for Virtualization.

Time: 70 minutes

This is part 1 of 2. Part 2, [Migrate a Hyper-V VM to OpenShift Virtualization with MTV](README.md), migrates the VM that this page creates.

By the end of this tutorial you will have:

- a Windows Server Hyper-V host on a VPC virtual server, reachable from the cluster and not from the internet
- a note of the nested virtualization limit: IBM documents it as not supported on virtual servers
- WinRM over HTTPS, an SMB share and the Hyper-V role configured on the host
- an Ubuntu VM created from a cloud image, with the checksum of a file on its disk recorded
- a clean-up that deletes the host and everything around it

![Your workstation on the IBM Cloud VPN is outside the VPC; the OpenShift cluster sits in the VPC outside the new subnet. In the subnet hyperv-mtv-subnet in zone eu-de-1, the Hyper-V host hyperv-mtv-host runs the VM ubuntu-src, whose VHDX disk sits on an SMB share. The cluster reaches the host on WinRM port 5986 and SMB port 445; the workstation uses SSH and RDP. The security group hyperv-mtv-sg admits ports 22, 445, 3389 and 5986.](images/host.drawio.svg)

[Download the diagram](images/host.drawio.svg) to open and edit it in draw.io.

Bold labels are created on this page; grey labels were already there.

1. The Hyper-V host `hyperv-mtv-host`, a Windows Server 2025 virtual server with the Hyper-V role and no floating IP (steps 1 to 3).
2. The Ubuntu VM `ubuntu-src` with a known file (steps 4 and 5).
3. The SMB share that holds the VHDX disk of the VM (step 3).
4. The security group `hyperv-mtv-sg` (step 1).

## Terms used in this page

- **Hyper-V**: the Windows Server virtualization role. It runs VMs on the host.
- **WinRM**: Windows Remote Management. The MTV provider runs PowerShell on the host over WinRM, on port 5986 with TLS.
- **SMB**: Server Message Block, the Windows file sharing protocol, port 445. The provider reads the VM disks from an SMB share.
- **VHDX**: the Hyper-V virtual disk file format.
- **Nested virtualization**: a virtual server that itself runs a hypervisor and VMs. Here the virtual server is the Hyper-V host.
- **Cloud-init seed**: a small ISO labelled `cidata` that tells a cloud image who the user is on first boot.

## Before you begin

You need:

- The scripts for this page, in the folder `tutorials/mtv-hyperv/host`. Download them from this page as [openshift-v5-mtv-hyperv.tar.gz](../../../openshift-v5-mtv-hyperv.tar.gz), unpack it, and run the commands from the `host` folder inside the folder it makes.
- `ibmcloud` logged in to your IBM Cloud account (`ibmcloud login`).
- The values at the top of `provision.sh` edited to your account: `RG` (resource group), `VPC` (the VPC that holds the OpenShift cluster), `SUBNET_CIDR` (an unused range inside that VPC), `CLUSTER_CIDR` (the address range of the cluster's subnets), `PGW_SUBNET`, and `REGION` and `ZONE`. `PGW_SUBNET` is a subnet of that VPC that has a public gateway. The values in the script are the ones used for this page, apart from `VPC`. If you change `REGION` or `RG`, make the same change in line 6 of `teardown.sh`. If you change `SUBNET_CIDR`, change `10.243.*` in `configure-host.ps1` to match.
- `ibmcloud` with the `vpc-infrastructure` plugin, `jq`, `openssl`, `ssh`, `scp` and `envsubst`, and `hdiutil` (macOS) or `genisoimage` (Linux).
- A route from your workstation to the VPC, for example the IBM Cloud VPN used to reach the cluster, so that you can reach `10.243.20.0/24`.
- `VPN_CIDR` set to the subnet that your VPN server translates client traffic to. The security group admits the VPN only from that subnet. Read it with `ibmcloud is vpn-server <name>`, then list the server routes with `ibmcloud is vpn-server-routes <name>`. A route with the action `translate` rewrites client addresses to the address range of the VPN server's own subnet, so `VPN_CIDR` is that subnet's range (`ibmcloud is subnet <subnet name>`). The script has no default and stops until you set it. Export your value before step 1 with `export VPN_CIDR=<admin_vpn_subnet>`, where `<admin_vpn_subnet>` is the address range of your admin VPN's subnet.
- A private folder for the password and keys, named in `STATE_DIR`, for example `export STATE_DIR=$HOME/hyperv-mtv-state`.
- Quota for one virtual server in eu-de-1.

The host is a `bx3d-4x20` virtual server (4 vCPU, 20 GB) with a Windows Server 2025 image. It costs about USD 0.47 an hour at list price in eu-de: USD 0.26 for the server and USD 0.21 for the Windows licence, which bills per vCPU. That is about USD 11 a day, plus the boot volume, which is not included. The server bills until you delete it. Part 2 and the clean-up take under six hours, so plan for about USD 3.

Nested virtualization means Hyper-V runs inside a VPC virtual server, which already runs on a hypervisor. IBM documents nested virtualization on virtual servers as not supported ([IBM Cloud docs](https://cloud.ibm.com/docs/vpc?topic=vpc-troubleshoot-enable-nested-virtualization)), so use this host for a lab, not for production. It worked in testing: the Hyper-V role installed on a `bx3d-2x10` server and started a generation 2 VM, a `bx2-2x8` server exposed `/dev/kvm`, and an Ubuntu 24.04 guest booted and ran on a `bx3d-4x20` host.

<!-- ev: vsi-nested -->
<!-- ev: ibm-nested-doc -->
<!-- ev: price -->

Run the commands from `tutorials/mtv-hyperv/host`.

## Step 1: Create the host

Run the provisioning script. It generates the Administrator password into `$STATE_DIR/admin.pass` and an RSA SSH key beside it, because VPC rejects ed25519 keys, and prints neither. It then creates the security group `hyperv-mtv-sg`, the subnet `hyperv-mtv-subnet` (10.243.20.0/24 in eu-de-1) in the VPC and the virtual server `hyperv-mtv-host` in the resource group that `provision.sh` names in its `VPC` and `RG` variables. Set both to the VPC that holds your cluster and its resource group before you run the script. The security group allows ports 22, 445, 3389 and 5986 from the cluster network 10.243.0.0/16 and from the VPN range. The server has no floating IP.

```sh
./provision.sh
```

```text
{
  "id": "02b7_477158a8-79a8-42f8-98f2-e4913978b88b",
  "name": "hyperv-mtv-host",
  "status": "pending"
}
```

Look at the output. The server `hyperv-mtv-host` has the status `pending` and an ID.

## Step 2: Wait for the host and connect

A virtual server starts in a few minutes. Wait for the status `running`, read the private address, and open an SSH session with the key.

```sh
for i in $(seq 1 30); do [ "$(ibmcloud is instance hyperv-mtv-host --output json | jq -r .status)" = "running" ] && break; sleep 20; done
export HYPERV_IP=$(ibmcloud is instance hyperv-mtv-host --output json | jq -r '.primary_network_interface.primary_ip.address')
echo "$HYPERV_IP"
hostssh() { ssh -i "$STATE_DIR/key" -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ServerAliveInterval=5 -o ServerAliveCountMax=3 "Administrator@$HYPERV_IP" "$@"; }
for i in $(seq 1 60); do hostssh 'hostname' && break; sleep 20; done
```

```text
10.243.20.4
hyperv-mtv-host
```

Look at the output. The address is in 10.243.20.0/24 and the host name is printed. Check the route from your workstation with `nc -z -G 5 "$HYPERV_IP" 22`, which exits with `0` when port 22 answers. On macOS `-G` sets the connect timeout, because `nc` ignores `-w` for the connect. On Linux, use `-w 5`. If the check times out, your VPN does not reach the subnet.

Every `hostssh` call prints a `Permanently added` line and a three-line post-quantum key exchange warning from the SSH client on standard error. These warnings are expected, and the output blocks in this page do not show them.

## Step 3: Configure WinRM, SMB and Hyper-V

Copy `configure-host.ps1` to the host and run it. The script turns on WinRM over HTTPS on port 5986 with Basic authentication. The image already has an HTTPS listener bound to a Cloudbase-Init certificate, so the script deletes that listener and creates one bound to a new certificate that names the host address. The script stops if either step fails. It also opens ports 5986 and 445, shares `C:\Hyper-V\Virtual Hard Disks` as `VMShare`, and installs the Hyper-V role. The host restarts at the end, so the SSH session ends. The script takes about 12.5 minutes, because installing the Hyper-V role is slow. The two `ServerAlive` options in `hostssh` make the session end promptly when the host restarts, and the command returns with exit code 0.

```sh
scp -i "$STATE_DIR/key" -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null configure-host.ps1 Administrator@$HYPERV_IP:C:/configure-host.ps1
hostssh 'powershell -ExecutionPolicy Bypass -File C:\configure-host.ps1'
sleep 120
for i in $(seq 1 60); do hostssh '(Get-WindowsFeature Hyper-V).InstallState' && break; sleep 20; done
```

```text
Success Restart Needed Exit Code      Feature Result
------- -------------- ---------      --------------
True    Yes            SuccessRest... {Hyper-V, Hyper-V Module for Windows Power...
WARNING: You must restart this server to finish the installation process.
Installed
```

Look at the output. `InstallState` is `Installed`.

## Step 4: Build the guest seed and disk

Build the cloud-init seed on your workstation and copy it to the host, with a separate SSH key for the guest. The seed gives the guest the address 192.168.100.10 and DHCP, creates the user `demo` with the guest key, installs the Hyper-V Key-Value Pair daemon (`linux-cloud-tools-virtual`, which provides `hv_kvp_daemon`) so that the host and MTV can read the guest's OS name and addresses, and, on first boot, writes a 64 MiB random file `payload.bin` and its checksum to the guest disk. Then run `create-guest.ps1` on the host in step 5. It downloads the generic Ubuntu 24.04 cloud image `noble-server-cloudimg-amd64.img` (a qcow2 file, about 621 MB) and `qemu-img` for Windows from cloudbase.it. Windows has no built-in qcow2 converter, so `qemu-img` converts the image to a dynamic VHDX in the shared folder. The script then resizes the VHDX to 30 GiB. The Azure build of the image is not used, because it reads only the Azure data source and ignores the seed.

```sh
./make-seed.sh
scp -i "$STATE_DIR/key" -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "$STATE_DIR/seed.iso" "$STATE_DIR/guest" create-guest.ps1 Administrator@$HYPERV_IP:C:/
hostssh 'icacls C:\guest /inheritance:r /grant Administrators:R | Out-Null; Get-ChildItem C:\seed.iso, C:\create-guest.ps1 | Select-Object Name, Length | Format-Table -AutoSize'
```

```text
-rw-r--r--  1 user  wheel  921600 Nov 13 01:56 hyperv-mtv-state/seed.iso

Name             Length
----             ------
seed.iso         921600
create-guest.ps1   1845
```

Look at the output. Both files are listed on the host.

## Step 5: Create and start the VM

Run `create-guest.ps1`. It downloads and converts the image, then creates an internal virtual switch with NAT, because the VPC network drops frames from other MAC addresses, so an external switch does not work. It then creates the generation 2 VM `ubuntu-src` with 2 vCPU and 2 GiB, attaches the seed, turns on Key-Value Pair exchange and starts the VM.

```sh
hostssh 'powershell -ExecutionPolicy Bypass -File C:\create-guest.ps1'
hostssh 'Get-VM ubuntu-src | Select-Object Name, State, Generation, Uptime'
```

```text
Name         State Generation Uptime
----         ----- ---------- ------
ubuntu-src Running          2 00:00:06.2780000
```

Look at the output. The VM `ubuntu-src` is `Running` and is generation 2.

## Step 6: Check what MTV will read

Wait for the guest's first boot, then check the three things the provider reads: the VM list, the guest's data exchange and the share.

```sh
sleep 420
hostssh 'Get-VM | Select-Object Name, State, Generation | Format-Table -AutoSize'
hostssh '(Get-VMIntegrationService -VMName ubuntu-src -Name "Key-Value Pair Exchange").PrimaryStatusDescription'
hostssh 'Get-SmbShare -Name VMShare | Select-Object Name, Path | Format-Table -AutoSize'
hostssh 'Get-ChildItem "C:\Hyper-V\Virtual Hard Disks" | Select-Object Name, Length | Format-Table -AutoSize'
```

```text
Name       State Generation
----       ----- ----------
ubuntu-src Running          2

OK

Name    Path
----    ----
VMShare C:\Hyper-V\Virtual Hard Disks

Name                Length
----                ------
ubuntu-src.vhdx 3498049536
```

Look at the output. The VM list shows `ubuntu-src`, data exchange reports `OK`, the share `VMShare` points to the disk folder and the folder holds `ubuntu-src.vhdx`.

Read the checksum that the guest recorded. The guest address is reachable only from the host, so the command runs through the host with the guest key.

```sh
hostssh 'ssh -i C:\guest -o StrictHostKeyChecking=no -o UserKnownHostsFile=NUL demo@192.168.100.10 cat data/payload.sha256'
```

```text
68a2bdc49244a953305e77dba1ac48714dd1c484b98cf74fbc29e23231d0671e  /home/demo/data/payload.bin
```

The command prints the SHA-256 checksum and `payload.bin`. Note the checksum. The guest writes a random file at first boot, so the checksum differs on every build and your value will not match the example value in this step.

<!-- ev: host-scripts -->

## Clean-up

Part 2 uses this host. Run this block after part 2 has been cleaned up. It deletes the virtual server, waits until it is gone, then deletes the subnet, the security group and the key, and removes the local password and key.

```sh
./teardown.sh
ibmcloud is instances --output json | jq -r '.[].name' | grep -c hyperv-mtv
ibmcloud is subnets --output json | jq -r '.[].name' | grep -c hyperv-mtv
ibmcloud is security-groups --output json | jq -r '.[].name' | grep -c hyperv-mtv
ibmcloud is keys --output json | jq -r '.[].name' | grep -c hyperv-mtv
```

```text
0
0
0
0
```

Look at the output. All four counts are `0`.

## Next steps

- Go to part 2, [Migrate a Hyper-V VM to OpenShift Virtualization with MTV](README.md).
- Read the [Hyper-V provider setup guide](https://github.com/kubev2v/forklift/blob/main/docs/hyperv-setup-guide.md) in the upstream Forklift repository for the host settings the provider needs.

## Where these come from

- [Hyper-V provider setup guide (upstream Forklift)](https://github.com/kubev2v/forklift/blob/main/docs/hyperv-setup-guide.md)
- [Can I configure nested virtualization on a virtual server instance? (IBM Cloud docs)](https://cloud.ibm.com/docs/vpc?topic=vpc-troubleshoot-enable-nested-virtualization)
- [IBM Cloud Global Catalog API, source of the list prices](https://globalcatalog.cloud.ibm.com/api/v1)
