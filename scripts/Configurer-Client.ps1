<#
.SYNOPSIS
	Configure le client Windows pour que tout son trafic passe par Pi-hole.

.DESCRIPTION
	Vagrant impose une carte NAT pour piloter la machine. Sans réglage, Windows
	l'utiliserait aussi pour Internet et contournerait Pi-hole. Ce script limite
	cette carte au pilotage, puis vérifie le bail DHCP reçu de Pi-hole.

.PARAMETER Passerelle
	Adresse IPv4 de la machine Pi-hole.
#>
[CmdletBinding()]
param(
	[Parameter(Mandatory = $true)]
	[string]$Passerelle
)

$ErrorActionPreference = 'Stop'

# Codes remplacés par des emojis à l'arrivée : voir vagrant/emojis_winrm.rb.
[string]$EmojiOk = '[[U+2705]]'
[string]$EmojiAttente = '[[U+23F3]]'
[string]$EmojiReseau = '[[U+1F310]]'

# --- Identification des cartes réseau -----------------------------------------

# La carte NAT de VirtualBox est toujours en 10.0.2.x.
[int]$IndexNat = (Get-NetIPAddress -AddressFamily IPv4 |
	Where-Object { $_.IPAddress -like '10.0.2.*' } |
	Select-Object -First 1).InterfaceIndex

if (-not $IndexNat) {
	throw 'Carte NAT de Vagrant introuvable.'
}

$CarteLabo = Get-NetAdapter -Physical |
	Where-Object { $_.Status -eq 'Up' -and $_.ifIndex -ne $IndexNat } |
	Select-Object -First 1

if (-not $CarteLabo) {
	throw 'Carte du réseau de labo introuvable.'
}

[int]$IndexLabo = $CarteLabo.ifIndex

# --- Carte NAT : pilotage uniquement ------------------------------------------

# Les routes par défaut sont ignorées ; WinRM reste joignable, car l'hôte
# se trouve dans le même sous-réseau.
Set-NetIPInterface -InterfaceIndex $IndexNat -AddressFamily IPv4 -IgnoreDefaultRoutes Enabled -InterfaceMetric 500
Get-NetRoute -InterfaceIndex $IndexNat -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
	Remove-NetRoute -Confirm:$false

# Le DNS fourni par VirtualBox est remplacé par Pi-hole.
Set-DnsClientServerAddress -InterfaceIndex $IndexNat -ServerAddresses $Passerelle

# IPv6 permettrait de contourner Pi-hole.
Get-NetAdapter -InterfaceIndex $IndexNat | Disable-NetAdapterBinding -ComponentID 'ms_tcpip6'

# --- Carte du labo : DHCP de Pi-hole ------------------------------------------

Set-NetIPInterface -InterfaceIndex $IndexLabo -AddressFamily IPv4 -Dhcp Enabled
Set-DnsClientServerAddress -InterfaceIndex $IndexLabo -ResetServerAddresses

Write-Output "$EmojiAttente Attente d'un bail DHCP de Pi-hole..."
ipconfig.exe /renew $CarteLabo.Name | Out-Null

$Route = $null
[datetime]$Limite = (Get-Date).AddSeconds(90)
while (-not $Route -and (Get-Date) -lt $Limite) {
	Start-Sleep -Seconds 3
	$Route = Get-NetRoute -InterfaceIndex $IndexLabo -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
		Where-Object { $_.NextHop -eq $Passerelle }
}

if (-not $Route) {
	throw "Aucun bail DHCP reçu de Pi-hole ($Passerelle). La machine pihole est-elle démarrée ?"
}

Clear-DnsClientCache

[string]$Adresse = (Get-NetIPAddress -InterfaceIndex $IndexLabo -AddressFamily IPv4 |
	Select-Object -First 1).IPAddress
Write-Output "$EmojiReseau Adresse reçue : $Adresse (passerelle : $Passerelle)."
Write-Output "$EmojiOk Client configuré."
