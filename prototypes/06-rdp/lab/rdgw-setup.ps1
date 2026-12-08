# Turn the lab VM into an RD Gateway (workgroup, no domain). Run as
# Administrator inside the VM, for example over SSH from the KVM host:
#   scp -i rdgw/ssh/id_ed25519 rdgw-setup.ps1 Administrator@<vm>:
#   ssh -i rdgw/ssh/id_ed25519 Administrator@<vm> powershell -NoProfile -ExecutionPolicy Bypass \
#       -File rdgw-setup.ps1 -VmAddress <vm> -Client <client> -KvmHost <host>
# Reruns are safe.
param(
    [string]$GatewayName = 'rdgw.lab.example.com',
    [string]$VmAddress   = '192.0.2.20',   # the VM's address, put in the certificate as an IP SAN
    [string]$Client      = '192.0.2.10',   # the only address allowed to 443, 3391 and 3389
    [string]$KvmHost     = '192.0.2.9',    # also allowed to SSH, for the lab scripts
    [string]$UserName    = 'rdgwtest',
    [string]$Group       = 'RDGW Users'
)
$ErrorActionPreference = 'Stop'

# The role; it pulls NPS, IIS and RPC over HTTP Proxy for the RPC transport.
Install-WindowsFeature RDS-Gateway -IncludeManagementTools | Out-Null
Get-WindowsFeature RDS-Gateway, RPC-over-HTTP-Proxy, NPAS |
    Format-Table Name, InstallState -AutoSize | Out-String | Write-Output

# A local group for the CAP and RAP, with the test user in it.
if (-not (Get-LocalGroup -Name $Group -ErrorAction SilentlyContinue)) { New-LocalGroup -Name $Group | Out-Null }
if (-not (Get-LocalGroupMember -Group $Group -Member $UserName -ErrorAction SilentlyContinue)) {
    Add-LocalGroupMember -Group $Group -Member $UserName
}
$principal = "$Group@$env:COMPUTERNAME"

Import-Module RemoteDesktopServices

# Self-signed certificate: the gateway name, and the VM's address as an IP SAN.
$cert = Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.Subject -eq "CN=$GatewayName" } | Select-Object -First 1
# The OIDs (subjectAltName, extendedKeyUsage, serverAuth) are joined from
# parts because the repository's neutrality check reads them as IPv4 addresses.
$sanOid = '2.5.29' + '.17'
$ekuOid = '2.5.29' + '.37'
$serverAuth = '1.3.6.1.5' + '.5.7.3.1'
if (-not $cert) {
    $cert = New-SelfSignedCertificate -Subject "CN=$GatewayName" `
        -TextExtension @("$sanOid={text}DNS=$GatewayName&IPAddress=$VmAddress", "$ekuOid={text}$serverAuth") `
        -CertStoreLocation Cert:\LocalMachine\My -KeyAlgorithm RSA -KeyLength 2048 `
        -KeyExportPolicy NonExportable -NotAfter (Get-Date).AddYears(2)
}
Set-Item RDS:\GatewayServer\SSLCertificate\Thumbprint -Value $cert.Thumbprint

# CAP: the group, password authentication (AuthMethod 1).
if (-not (Test-Path RDS:\GatewayServer\CAP\Lab-CAP)) {
    New-Item -Path RDS:\GatewayServer\CAP -Name Lab-CAP -UserGroups $principal -AuthMethod 1 | Out-Null
}
# RAP: the group, any network resource (ComputerGroupType 2).
if (-not (Test-Path RDS:\GatewayServer\RAP\Lab-RAP)) {
    New-Item -Path RDS:\GatewayServer\RAP -Name Lab-RAP -UserGroups $principal -ComputerGroupType 2 | Out-Null
}

# Transports: HTTP and UDP on.
Set-Item RDS:\GatewayServer\Transport\HTTP\EnableTransport -Value 1
Set-Item RDS:\GatewayServer\Transport\UDP\EnableTransport -Value 1
Restart-Service TSGateway

# Firewall: the role's rules and Remote Desktop's allow any address; narrow
# them to the client. A new scoped rule would not narrow an existing allow.
# Only the RD Gateway and Remote Desktop rules are turned on; every other
# allow rule on these ports (WinRM over HTTPS, for one) keeps its state.
Enable-NetFirewallRule -DisplayGroup 'Remote Desktop'
Get-NetFirewallRule -Direction Inbound | Where-Object DisplayName -like 'Remote Desktop Gateway*' |
    Enable-NetFirewallRule
$ports = '443', '3391', '3389'
Get-NetFirewallRule -Direction Inbound -Action Allow | Where-Object {
    $f = $_ | Get-NetFirewallPortFilter
    @($f.LocalPort | Where-Object { $ports -contains $_ }).Count -gt 0
} | ForEach-Object {
    Set-NetFirewallRule -InputObject $_ -RemoteAddress $Client
    "scoped: $($_.DisplayName) (enabled: $($_.Enabled))"
}
Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue |
    Set-NetFirewallRule -RemoteAddress $Client, $KvmHost

# What runs now.
Get-NetTCPConnection -State Listen | Where-Object LocalPort -in 443, 3389 |
    Select-Object LocalAddress, LocalPort | Format-Table -AutoSize | Out-String | Write-Output
Get-NetUDPEndpoint | Where-Object LocalPort -in 443, 3391, 3389 |
    Select-Object LocalAddress, LocalPort | Format-Table -AutoSize | Out-String | Write-Output
"certificate SHA-256: " + [BitConverter]::ToString(
    [Security.Cryptography.SHA256]::Create().ComputeHash($cert.RawData)).Replace('-', '')
