# Runs on the Hyper-V host after the Hyper-V role is installed and the host has restarted.
# Converts the Ubuntu 24.04 cloud image to a dynamic VHDX and creates a generation 2 VM named ubuntu-src.
# C:\seed.iso is the cloud-init seed built by make-seed.sh and copied to the host.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$disks = 'C:\Hyper-V\Virtual Hard Disks'
$work = 'C:\work'
New-Item -ItemType Directory -Force -Path $work | Out-Null
# Windows has no built-in qcow2 converter, so download qemu-img for Windows.
Invoke-WebRequest -Uri 'https://cloudbase.it/downloads/qemu-img-win-x64-2_3_0.zip' -OutFile "$work\qemu-img.zip"
Expand-Archive -Path "$work\qemu-img.zip" -DestinationPath "$work\qemu-img" -Force
Invoke-WebRequest -Uri 'https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img' -OutFile "$work\ubuntu.img"
& "$work\qemu-img\qemu-img.exe" convert -O vhdx -o subformat=dynamic "$work\ubuntu.img" "$disks\ubuntu-src.vhdx"
if ($LASTEXITCODE -ne 0) { throw 'qemu-img convert failed' }
Resize-VHD -Path "$disks\ubuntu-src.vhdx" -SizeBytes 30GB

New-VMSwitch -Name NatSwitch -SwitchType Internal | Out-Null
$nic = Get-NetAdapter | Where-Object { $_.Name -like '*NatSwitch*' }
New-NetIPAddress -InterfaceIndex $nic.ifIndex -IPAddress 192.168.100.1 -PrefixLength 24 | Out-Null
New-NetNat -Name HyperVNat -InternalIPInterfaceAddressPrefix 192.168.100.0/24 | Out-Null

New-VM -Name ubuntu-src -Generation 2 -MemoryStartupBytes 2GB -VHDPath "$disks\ubuntu-src.vhdx" -SwitchName NatSwitch | Out-Null
Set-VMProcessor -VMName ubuntu-src -Count 2
Set-VMFirmware -VMName ubuntu-src -SecureBootTemplate MicrosoftUEFICertificateAuthority
Add-VMDvdDrive -VMName ubuntu-src -Path C:\seed.iso
Enable-VMIntegrationService -VMName ubuntu-src -Name 'Key-Value Pair Exchange'
Start-VM -Name ubuntu-src
