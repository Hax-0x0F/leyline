# First logon in the RD Gateway lab VM. Runs once, as Administrator, from the
# unattend CD. It installs the virtio guest tools (drivers and the QEMU guest
# agent, so the KVM host can read the VM's address on a bridge), turns on
# OpenSSH Server with the lab key, and removes the passwords Setup left behind.
$ErrorActionPreference = 'Continue'
$log = 'C:\lab-firstlogon.log'
function Say($m) { "$(Get-Date -Format s) $m" | Out-File -Append -Encoding utf8 $log }

$drives = Get-PSDrive -PSProvider FileSystem | ForEach-Object { $_.Root }

# virtio guest tools: every driver plus the guest agent.
$virtio = $drives | Where-Object { Test-Path (Join-Path $_ 'virtio-win-gt-x64.msi') } | Select-Object -First 1
if ($virtio) {
    Say "virtio media at $virtio"
    Start-Process msiexec.exe -Wait -ArgumentList '/i', (Join-Path $virtio 'virtio-win-gt-x64.msi'), '/qn', '/norestart'
    Start-Process msiexec.exe -Wait -ArgumentList '/i', (Join-Path $virtio 'guest-agent\qemu-ga-x86_64.msi'), '/qn', '/norestart'
} else { Say 'virtio media not found' }

# OpenSSH Server: in-box on Windows Server 2025 but stopped; add it if missing.
$cap = Get-WindowsCapability -Online -Name 'OpenSSH.Server*' | Select-Object -First 1
if ($cap.State -ne 'Installed') { Add-WindowsCapability -Online -Name $cap.Name | Out-Null }
Set-Service sshd -StartupType Automatic
Start-Service sshd
# A fresh workgroup NIC may land in the Public profile; make sure SSH is
# reachable there. rdgw-setup.ps1 narrows the rule later.
if (-not (Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -DisplayName 'OpenSSH Server (sshd)' `
        -Direction Inbound -Protocol TCP -LocalPort 22 -Action Allow | Out-Null
}
Set-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -Enabled True -Profile Any -RemoteAddress LocalSubnet
Say "sshd: $((Get-Service sshd).Status)"

# The lab's public key for administrators. sshd ignores the file unless only
# Administrators and SYSTEM can access it.
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$keys = 'C:\ProgramData\ssh\administrators_authorized_keys'
Copy-Item (Join-Path $here 'admin_key.pub') $keys -Force
icacls.exe $keys /inheritance:r /grant 'Administrators:F' /grant 'SYSTEM:F' | Out-Null
# PowerShell as the SSH shell, so scripts can be piped in.
New-ItemProperty -Path 'HKLM:\SOFTWARE\OpenSSH' -Name DefaultShell -Force `
    -Value 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe' | Out-Null

# Remove what holds a password: the automatic logon and Setup's copies of
# the answer file.
$wl = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
Set-ItemProperty $wl -Name AutoAdminLogon -Value '0'
Remove-ItemProperty $wl -Name DefaultPassword -ErrorAction SilentlyContinue
Remove-Item -Force -ErrorAction SilentlyContinue `
    'C:\Windows\Panther\unattend.xml', 'C:\Windows\Panther\unattend-original.xml', `
    'C:\Windows\Panther\Unattend\unattend.xml', `
    'C:\Windows\Panther\Unattend\autounattend.xml', 'C:\Windows\System32\Sysprep\unattend.xml'
Say 'done'
New-Item -ItemType File -Force 'C:\lab-firstlogon.done' | Out-Null
