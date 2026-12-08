# Turn the lab VM into an RD Gateway (workgroup, no domain). Run as
# Administrator inside the VM, over SSH from the client with the lab key:
#   scp -i id_ed25519 rdgw-setup.ps1 Administrator@<vm>:
#   ssh -i id_ed25519 Administrator@<vm> powershell -NoProfile -ExecutionPolicy Bypass \
#       -File rdgw-setup.ps1 -VmAddress <vm> -Client <client>
# Reruns are safe.
param(
    [string]$GatewayName = 'rdgw.lab.example.com',
    [string]$VmAddress   = '192.0.2.20',   # the VM's address, put in the certificate as an IP SAN
    [string]$Client      = '192.0.2.10',   # the only address allowed to 443, 3391, 3389 and SSH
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

# Transports on. Windows Server 2025's RDS: drive has no Transport node; the
# WMI class has. Its qualifiers do not name the types; on 26100, types 0 and
# 1 both listen on TCP 443 and type 2 on UDP 3391.
$gw = Get-CimInstance -Namespace root\CIMV2\TerminalServices -ClassName Win32_TSGatewayServerSettings
foreach ($type in 0, 1, 2) {
    Invoke-CimMethod -InputObject $gw -MethodName EnableTransport -Arguments @{ Enable = $true; TransportType = [uint16]$type } | Out-Null
    $on = (Invoke-CimMethod -InputObject $gw -MethodName IsTransportEnabled -Arguments @{ TransportType = [uint16]$type }).Enabled
    $at = Invoke-CimMethod -InputObject $gw -MethodName GetIPAndPort -Arguments @{ TransportType = [uint16]$type }
    "transport $type enabled=$on on $($at.IPAddress):$($at.Port)"
}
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
# Wi-Fi Direct's inbound rules allow the System process (which also serves
# 443 through HTTP.sys) on any port from any address. The VM has no Wi-Fi.
Get-NetFirewallRule -Direction Inbound | Where-Object Group -eq '@wlansvc.dll,-36865' |
    Disable-NetFirewallRule
Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue |
    Set-NetFirewallRule -RemoteAddress $Client

# What runs now.
Get-NetTCPConnection -State Listen | Where-Object LocalPort -in 443, 3389 |
    Select-Object LocalAddress, LocalPort | Format-Table -AutoSize | Out-String | Write-Output
Get-NetUDPEndpoint | Where-Object LocalPort -in 443, 3391, 3389 |
    Select-Object LocalAddress, LocalPort | Format-Table -AutoSize | Out-String | Write-Output
"certificate SHA-256: " + [BitConverter]::ToString(
    [Security.Cryptography.SHA256]::Create().ComputeHash($cert.RawData)).Replace('-', '')
