<#
.SYNOPSIS
	Passe le client Windows en français, avec un clavier BÉPO.

.DESCRIPTION
	1. Installe le module de langue français, avec Windows Update si possible,
	   sinon avec l'image ISO des langues publiée par Microsoft.
	2. Installe la disposition BÉPO, absente de Windows 10.
	3. Applique le tout à l'utilisateur et à l'écran de connexion.

	Un redémarrage est nécessaire ensuite : Vagrant s'en charge.
	Le script peut être relancé : ce qui est déjà installé est conservé.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# Codes remplacés par des emojis à l'arrivée : voir vagrant/emojis_winrm.rb.
[string]$EmojiOk = '[[U+2705]]'
[string]$EmojiAttention = '[[U+26A0]][[U+FE0F]]'
[string]$EmojiAttente = '[[U+23F3]]'
[string]$EmojiClavier = '[[U+2328]][[U+FE0F]]'
[string]$EmojiFin = '[[U+1F389]]'

[string]$Langue = 'fr-FR'
[string]$RacineClaviers = 'HKLM:\SYSTEM\CurrentControlSet\Control\Keyboard Layouts'

# Modules de langue de Windows 10 2004 et suivants (adresse fournie par Microsoft).
[string]$UrlIsoLangues = 'https://software-download.microsoft.com/download/pr/19041.1.191206-1406.vb_release_CLIENTLANGPACKDVD_OEM_MULTI.iso'

# Disposition BÉPO de Linux (xkeyboard-config), compilée par le projet tuxkeys.
[string]$UrlBepo = 'https://github.com/purr/tuxkeys/releases/download/v0.1.0/tuxkeys-0.1.0.zip'
[string]$FichierBepo = 'tuxk00a9.dll'

# Empreintes SHA-256 : un fichier différent de celui examiné est refusé.
[hashtable]$EmpreintesBepo = @{
	'x64' = '40E6E309640E281585DD12260078E8F22701F39A7C1127C40E51410A5F835954'
	'wow64' = '8727F867A6D691DC098969244931290E1FFDC7C36C419625781E0BF1DF5D5118'
}

[string]$Dossier = Join-Path -Path $env:SystemDrive -ChildPath 'LaboFrancais'

<#
.SYNOPSIS
	Indique si le module de langue français est installé.
#>
function Test-ModuleFrancais {
	if (Test-Path -Path "HKLM:\SYSTEM\CurrentControlSet\Control\MUI\UILanguages\$Langue") {
		return $true
	}

	# Le module peut aussi attendre le prochain redémarrage.
	$Paquets = @(Get-WindowsPackage -Online | Where-Object {
		$_.PackageName -like "Microsoft-Windows-Client-LanguagePack-Package*~$Langue~*" -and
		"$($_.PackageState)" -in 'Installed', 'InstallPending'
	})
	return $Paquets.Count -gt 0
}

<#
.SYNOPSIS
	Exécute une opération longue, en montrant chaque minute qu'elle avance.

.PARAMETER Nom
	Description de l'opération.

.PARAMETER Operation
	Bloc à exécuter dans un processus séparé.

.PARAMETER Arguments
	Arguments transmis au bloc.

.PARAMETER Minutes
	Durée maximale.
#>
function Invoke-OperationLongue {
	param(
		[string]$Nom,
		[scriptblock]$Operation,
		[object[]]$Arguments = @(),
		[int]$Minutes = 45
	)

	Write-Host "$EmojiAttente $Nom..."
	$Tache = Start-Job -ScriptBlock $Operation -ArgumentList $Arguments
	try {
		for ([int]$Minute = 1; $Minute -le $Minutes; $Minute++) {
			if (Wait-Job -Job $Tache -Timeout 60) {
				break
			}
			Write-Host "   $Minute min"
		}

		if ($Tache.State -eq 'Running') {
			throw "$Nom : durée maximale de $Minutes minutes dépassée."
		}
		Receive-Job -Job $Tache -ErrorAction Stop | Out-Null
	} finally {
		Remove-Job -Job $Tache -Force
	}
}

<#
.SYNOPSIS
	Installe le module de langue avec Windows Update.
#>
function Install-FrancaisParWindowsUpdate {
	if (-not (Get-Command -Name 'Install-Language' -ErrorAction SilentlyContinue)) {
		throw "La commande Install-Language n'existe pas sur cette version de Windows."
	}

	# L'image Vagrant désactive Windows Update : il est rétabli le temps utile.
	[string]$ModeInitial = (Get-CimInstance -ClassName Win32_Service -Filter "Name='wuauserv'").StartMode
	Set-Service -Name 'wuauserv' -StartupType Manual
	try {
		Invoke-OperationLongue -Nom 'Installation du français avec Windows Update' -Arguments $Langue -Operation {
			param([string]$Langue)
			$ErrorActionPreference = 'Stop'
			Install-Language -Language $Langue -ExcludeFeatures
		}
	} finally {
		if ($ModeInitial -eq 'Disabled') {
			Stop-Service -Name 'wuauserv' -Force -ErrorAction SilentlyContinue
			Set-Service -Name 'wuauserv' -StartupType Disabled
		}
	}
}

<#
.SYNOPSIS
	Installe le module de langue avec l'image ISO de Microsoft.
#>
function Install-FrancaisParIso {
	[string]$Iso = Join-Path -Path $Dossier -ChildPath 'langues.iso'

	Invoke-OperationLongue -Nom "Téléchargement de l'image des langues (plusieurs Go)" -Arguments $UrlIsoLangues, $Iso -Minutes 120 -Operation {
		param([string]$Url, [string]$Destination)
		curl.exe --location --fail --silent --output $Destination $Url
		if ($LASTEXITCODE -ne 0) {
			throw "Téléchargement impossible (code curl $LASTEXITCODE)."
		}
	}

	Invoke-OperationLongue -Nom 'Installation du module de langue' -Arguments $Iso -Operation {
		param([string]$Iso)
		$ErrorActionPreference = 'Stop'
		$ProgressPreference = 'SilentlyContinue'
		try {
			$Image = Mount-DiskImage -ImagePath $Iso -PassThru
			[string]$Racine = "$(($Image | Get-Volume).DriveLetter):\"

			$Cab = Get-ChildItem -Path $Racine -Recurse -Filter 'Microsoft-Windows-Client-Language-Pack_x64_fr-fr.cab' |
				Select-Object -First 1
			if (-not $Cab) {
				throw "Module français introuvable dans l'image."
			}
			Add-WindowsPackage -Online -NoRestart -PackagePath $Cab.FullName | Out-Null

			# Complément de traduction : utile, mais pas indispensable.
			$Appx = Get-ChildItem -Path $Racine -Recurse -Filter 'LanguageExperiencePack.fr-fr*.appx' |
				Select-Object -First 1
			if ($Appx) {
				try {
					Add-AppxProvisionedPackage -Online -PackagePath $Appx.FullName -LicensePath (Join-Path -Path $Appx.DirectoryName -ChildPath 'License.xml') | Out-Null
				} catch {
					Write-Verbose $_.Exception.Message
				}
			}
		} finally {
			Dismount-DiskImage -ImagePath $Iso | Out-Null
			Remove-Item -Path $Iso -Force
		}
	}
}

<#
.SYNOPSIS
	Installe la disposition BÉPO et renvoie son identifiant Windows.
#>
function Install-Bepo {
	# Windows 11 fournit déjà le BÉPO.
	if (Test-Path -Path "$RacineClaviers\0002040C") {
		return '0002040C'
	}

	# Déjà installée par une exécution précédente ?
	foreach ($Cle in Get-ChildItem -Path $RacineClaviers) {
		if ($Cle.GetValue('Layout File') -eq $FichierBepo) {
			return $Cle.PSChildName.ToUpper()
		}
	}

	[string]$Archive = Join-Path -Path $Dossier -ChildPath 'bepo.zip'
	[string]$Extraction = Join-Path -Path $Dossier -ChildPath 'bepo'
	Invoke-WebRequest -Uri $UrlBepo -OutFile $Archive -UseBasicParsing
	Expand-Archive -Path $Archive -DestinationPath $Extraction -Force

	# Version 64 bits, puis version pour les logiciels 32 bits.
	[hashtable]$Destinations = @{
		'x64' = [Environment]::GetFolderPath('System')
		'wow64' = [Environment]::GetFolderPath('SystemX86')
	}

	# Tout est vérifié avant de copier quoi que ce soit.
	foreach ($Version in $Destinations.Keys) {
		[string]$Source = "$Extraction\tuxkeys-0.1.0\$Version\$FichierBepo"
		if ((Get-FileHash -Path $Source -Algorithm SHA256).Hash -ne $EmpreintesBepo[$Version]) {
			throw "Empreinte inattendue pour $Source : installation du BÉPO annulée."
		}
	}
	foreach ($Version in $Destinations.Keys) {
		Copy-Item -Path "$Extraction\tuxkeys-0.1.0\$Version\$FichierBepo" -Destination $Destinations[$Version] -Force
	}

	# Identifiant libre pour une disposition française : a000040c, a001040c...
	[string]$Identifiant = ''
	for ([int]$Numero = 0; $Numero -le 0xFFF -and -not $Identifiant; $Numero++) {
		[string]$Candidat = 'a{0:x3}040c' -f $Numero
		if (-not (Test-Path -Path "$RacineClaviers\$Candidat")) {
			$Identifiant = $Candidat
		}
	}

	[string]$CleBepo = "$RacineClaviers\$Identifiant"
	New-Item -Path $CleBepo | Out-Null
	Set-ItemProperty -Path $CleBepo -Name 'Layout Text' -Value 'Français (BÉPO)'
	Set-ItemProperty -Path $CleBepo -Name 'Layout Id' -Value '0fff'
	# En dernier : c'est la valeur qui signale une installation complète.
	Set-ItemProperty -Path $CleBepo -Name 'Layout File' -Value $FichierBepo

	return $Identifiant.ToUpper()
}

<#
.SYNOPSIS
	Applique la langue et le clavier à l'utilisateur et à l'écran de connexion.

.PARAMETER Clavier
	Identifiant Windows de la disposition de clavier.

.PARAMETER ModuleInstalle
	Vrai si l'interface peut être affichée en français.
#>
function Set-ReglagesFrancais {
	param(
		[string]$Clavier,
		[bool]$ModuleInstalle
	)

	Set-TimeZone -Id 'Romance Standard Time'

	# Utilisateur courant : le français avec le BÉPO pour seul clavier.
	$Langues = New-WinUserLanguageList -Language $Langue
	$Langues[0].InputMethodTips.Clear()
	$Langues[0].InputMethodTips.Add("040C:$Clavier")
	Set-WinUserLanguageList -LanguageList $Langues -Force -WarningAction SilentlyContinue
	Set-WinDefaultInputMethodOverride -InputTip "040C:$Clavier"

	# Formats (dates, nombres), pays (84 : France) et programmes non Unicode.
	Set-Culture -CultureInfo $Langue
	Set-WinHomeLocation -GeoId 84
	Set-WinSystemLocale -SystemLocale $Langue

	[string]$Affichage = ''
	if ($ModuleInstalle) {
		Set-WinUILanguageOverride -Language $Langue
		$Affichage = '<gs:MUILanguagePreferences><gs:MUILanguage Value="fr-FR"/><gs:MUIFallback Value="en-US"/></gs:MUILanguagePreferences>'
	}

	# Copie vers l'écran de connexion : Windows 10 n'a pas de commande dédiée,
	# il faut passer par le panneau de configuration.
	[string]$Xml = Join-Path -Path $Dossier -ChildPath 'region.xml'
	@"
<gs:GlobalizationServices xmlns:gs="urn:longhornGlobalizationUnattend">
	<gs:UserList><gs:User UserID="Current" CopySettingsToDefaultUserAcct="true" CopySettingsToSystemAcct="true"/></gs:UserList>
	$Affichage
	<gs:LocationPreferences><gs:GeoID Value="84"/></gs:LocationPreferences>
	<gs:InputPreferences><gs:InputLanguageID Action="add" ID="040c:$($Clavier.ToLower())" Default="true"/></gs:InputPreferences>
	<gs:UserLocale><gs:Locale Name="fr-FR" SetAsCurrent="true"/></gs:UserLocale>
</gs:GlobalizationServices>
"@ | Set-Content -Path $Xml -Encoding UTF8
	Start-Process -FilePath 'control.exe' -ArgumentList "intl.cpl,,/f:`"$Xml`"" -Wait
	Start-Sleep -Seconds 15

	# Clavier de l'écran de connexion : une seule entrée, redirigée vers le BÉPO.
	[string]$CleConnexion = 'Registry::HKEY_USERS\.DEFAULT\Keyboard Layout'
	foreach ($SousCle in 'Preload', 'Substitutes') {
		if (Test-Path -Path "$CleConnexion\$SousCle") {
			Remove-Item -Path "$CleConnexion\$SousCle" -Recurse -Force
		}
		New-Item -Path "$CleConnexion\$SousCle" -Force | Out-Null
	}
	Set-ItemProperty -Path "$CleConnexion\Preload" -Name '1' -Value '0000040c'
	Set-ItemProperty -Path "$CleConnexion\Substitutes" -Name '0000040c' -Value $Clavier.ToLower()
}

# --- Programme principal ------------------------------------------------------

New-Item -Path $Dossier -ItemType Directory -Force | Out-Null

# Le clavier d'abord : il reste acquis même si la langue échoue.
[string]$Clavier = Install-Bepo
Write-Host "$EmojiClavier Disposition BÉPO installée ($Clavier)."

[bool]$Francais = Test-ModuleFrancais
foreach ($Methode in 'Install-FrancaisParWindowsUpdate', 'Install-FrancaisParIso') {
	if ($Francais) {
		break
	}
	try {
		& $Methode
	} catch {
		Write-Host "$EmojiAttention $($_.Exception.Message)"
	}
	$Francais = Test-ModuleFrancais
}

Set-ReglagesFrancais -Clavier $Clavier -ModuleInstalle $Francais
Remove-Item -Path $Dossier -Recurse -Force -ErrorAction SilentlyContinue

if (-not $Francais) {
	throw "Le clavier BÉPO est en place, mais le module de langue français n'a pas pu être installé."
}

Write-Host "$EmojiOk Windows sera en français après le redémarrage."
Write-Host "$EmojiFin Client francisé."
