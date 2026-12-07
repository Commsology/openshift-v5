# Runs on the Hyper-V host as Administrator. Sets up what the MTV Hyper-V provider needs:
# WinRM over HTTPS on 5986 with Basic authentication, an SMB share of the VM disk folder, the Hyper-V role.
$ErrorActionPreference = 'Stop'
$ip = (Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -like '10.243.*' } | Select-Object -First 1).IPAddress

Enable-PSRemoting -Force -SkipNetworkProfileCheck | Out-Null
winrm set winrm/config/service/auth '@{Basic="true"}' | Out-Null
$cert = New-SelfSignedCertificate -Subject "CN=$ip" -CertStoreLocation Cert:\LocalMachine\My `
  -TextExtension @("2.5.29.17={text}IPAddress=$ip") -KeyUsage DigitalSignature,KeyEncipherment -KeySpec KeyExchange
# The image already has an HTTPS listener bound to the Cloudbase-Init certificate. Replace it with one bound to the new certificate.
winrm delete winrm/config/Listener?Address=*+Transport=HTTPS | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Could not delete the existing WinRM HTTPS listener' }
winrm create winrm/config/Listener?Address=*+Transport=HTTPS "@{Hostname=`"$ip`"; CertificateThumbprint=`"$($cert.Thumbprint)`"}" | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Could not create the WinRM HTTPS listener' }
New-NetFirewallRule -Name 'WinRM-HTTPS' -DisplayName 'WinRM HTTPS' -Protocol TCP -LocalPort 5986 -Action Allow | Out-Null
New-NetFirewallRule -Name 'SMB-In' -DisplayName 'SMB' -Protocol TCP -LocalPort 445 -Action Allow | Out-Null

$disks = 'C:\Hyper-V\Virtual Hard Disks'
New-Item -ItemType Directory -Force -Path $disks | Out-Null
New-SmbShare -Name VMShare -Path $disks -FullAccess 'Administrators' | Out-Null

Install-WindowsFeature -Name Hyper-V -IncludeManagementTools -Restart
