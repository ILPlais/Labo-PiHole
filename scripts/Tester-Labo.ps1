<#
.SYNOPSIS
	Vérifie, depuis le client Windows, que Pi-hole filtre bien le réseau.

.DESCRIPTION
	Contrôle le bail DHCP, la route vers Internet, la résolution DNS, le blocage
	d'un domaine publicitaire et l'impossibilité de contourner Pi-hole.
	Le code de sortie vaut 1 si au moins un test échoue.

.PARAMETER Passerelle
	Adresse IPv4 de la machine Pi-hole.

.PARAMETER DomaineBloque
	Domaine censé figurer dans la liste de blocage.

.PARAMETER DomaineAutorise
	Domaine censé être accessible.
#>
[CmdletBinding()]
param(
	[string]$Passerelle = '192.168.50.254',
	[string]$DomaineBloque = 'ad.doubleclick.net',
	[string]$DomaineAutorise = 'www.debian.org'
)

# Codes remplacés par des emojis à l'arrivée : voir vagrant/emojis_winrm.rb.
[string]$EmojiOk = '[[U+2705]]'
[string]$EmojiEchec = '[[U+274C]]'
[string]$EmojiFin = '[[U+1F389]]'

# Les barres de progression brouillent la sortie de Vagrant.
$ProgressPreference = 'SilentlyContinue'

[int]$script:Echecs = 0

# Valeur constatée par le test en cours, affichée s'il échoue.
[string]$script:Constat = ''

<#
.SYNOPSIS
	Exécute un test et affiche son résultat.

.PARAMETER Nom
	Description du test.

.PARAMETER Test
	Bloc renvoyant une valeur vraie si le test réussit.
#>
function Invoke-TestLabo {
	param(
		[string]$Nom,
		[scriptblock]$Test
	)

	[bool]$Reussi = $false
	$script:Constat = ''
	try {
		$Reussi = [bool](& $Test)
	} catch {
		$Reussi = $false
		$script:Constat = $_.Exception.Message
	}

	if ($Reussi) {
		Write-Output "$EmojiOk [OK]    $Nom"
	} else {
		Write-Output "$EmojiEchec [ECHEC] $Nom"
		if ($script:Constat) {
			Write-Output "          Constat : $($script:Constat)"
		}
		$script:Echecs++
	}
}

<#
.SYNOPSIS
	Renvoie les adresses IPv4 d'un domaine, sans utiliser le cache.

.PARAMETER Domaine
	Nom de domaine à résoudre.

.PARAMETER Serveur
	Serveur DNS à interroger.
#>
function Get-AdresseDns {
	param(
		[string]$Domaine,
		[string]$Serveur
	)

	Resolve-DnsName -Name $Domaine -Type A -Server $Serveur -DnsOnly -NoHostsFile -ErrorAction Stop |
		Where-Object { $_.Type -eq 'A' } |
		Select-Object -ExpandProperty IPAddress
}

Invoke-TestLabo -Nom "DHCP : le bail vient de Pi-hole ($Passerelle)" -Test {
	$ServeursDhcp = @(Get-CimInstance -ClassName Win32_NetworkAdapterConfiguration |
		Where-Object { $_.DHCPEnabled -and $_.DHCPServer } |
		Select-Object -ExpandProperty DHCPServer)
	$script:Constat = "serveurs DHCP : $($ServeursDhcp -join ', ')"
	$ServeursDhcp -contains $Passerelle
}

Invoke-TestLabo -Nom 'Passerelle : la route vers Internet mène à Pi-hole' -Test {
	$Sauts = @(Find-NetRoute -RemoteIPAddress '9.9.9.9' |
		Where-Object { $_.NextHop } |
		Select-Object -ExpandProperty NextHop)
	$script:Constat = "passerelle utilisée : $($Sauts -join ', ')"
	$Sauts -contains $Passerelle
}

# Test sans nom de domaine : il distingue une panne de routage d'une panne DNS.
Invoke-TestLabo -Nom 'Routage : 9.9.9.9 répond sur le port 443 (sans DNS)' -Test {
	$script:Constat = 'aucune réponse'
	Test-NetConnection -ComputerName '9.9.9.9' -Port 443 -InformationLevel Quiet -WarningAction SilentlyContinue
}

Invoke-TestLabo -Nom 'DNS : Pi-hole est le seul serveur configuré' -Test {
	$Serveurs = @(Get-DnsClientServerAddress -AddressFamily IPv4 |
		Select-Object -ExpandProperty ServerAddresses | Sort-Object -Unique)
	$script:Constat = "serveurs DNS : $($Serveurs -join ', ')"
	$Serveurs.Count -eq 1 -and $Serveurs[0] -eq $Passerelle
}

Invoke-TestLabo -Nom "DNS : $DomaineAutorise est résolu" -Test {
	$Adresses = @(Get-AdresseDns -Domaine $DomaineAutorise -Serveur $Passerelle)
	$script:Constat = "réponse : $($Adresses -join ', ')"
	$Adresses.Count -gt 0 -and $Adresses -notcontains '0.0.0.0'
}

Invoke-TestLabo -Nom "Internet : $DomaineAutorise répond en HTTPS" -Test {
	$script:Constat = 'aucune réponse'
	Test-NetConnection -ComputerName $DomaineAutorise -Port 443 -InformationLevel Quiet -WarningAction SilentlyContinue
}

Invoke-TestLabo -Nom "Filtrage : $DomaineBloque est bloqué" -Test {
	$Adresses = @(Get-AdresseDns -Domaine $DomaineBloque -Serveur $Passerelle)
	$script:Constat = "réponse : $($Adresses -join ', ')"
	$Adresses -contains '0.0.0.0'
}

Invoke-TestLabo -Nom "Contournement : $DomaineBloque reste bloqué via 8.8.8.8" -Test {
	$Adresses = @(Get-AdresseDns -Domaine $DomaineBloque -Serveur '8.8.8.8')
	$script:Constat = "réponse : $($Adresses -join ', ')"
	$Adresses -contains '0.0.0.0'
}

if ($script:Echecs -gt 0) {
	Write-Output "$EmojiEchec $($script:Echecs) test(s) en échec."
	exit 1
}

Write-Output "$EmojiFin Tous les tests sont réussis."
