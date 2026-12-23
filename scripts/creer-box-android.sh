#!/usr/bin/env bash
#
# Construit l'image Vagrant (« box ») d'Android-x86 pour VirtualBox.
#
# Aucune image prête à l'emploi n'est maintenue. Ce script télécharge donc l'ISO
# officiel, l'installe sans intervention dans une machine temporaire, puis
# l'exporte. Vagrant le lance lui-même au premier « vagrant up android ».
#
# Usage:
#   creer-box-android.sh FICHIER_BOX
#
# Variables d'environnement:
#   LABO_ANDROID_NOYAU: Paramètres ajoutés au noyau, par exemple « nomodeset ».

set -o errexit -o nounset -o pipefail

# Dernière version stable. L'empreinte SHA-1 est celle publiée par le projet :
# https://www.android-x86.org/releases/releasenote-9-0-r2.html
readonly NOM_ISO=android-x86_64-9.0-r2.iso
readonly URL_ISO="https://sourceforge.net/projects/android-x86/files/Release%209.0/${NOM_ISO}/download"
readonly SHA1_ISO=1cc85b5ed7c830ff71aecf8405c7281a9c995aa0

readonly CACHE="${XDG_CACHE_HOME:-${HOME}/.cache}/labo-pihole"
readonly MACHINE="labo-android-construction-$$"
readonly TAILLE_DISQUE_MO=16384
readonly DUREE_MAX_S=2400

RACINE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly RACINE

# Dossier temporaire, défini par main.
travail=""

#######################################
# Affiche une erreur et arrête le script.
# Arguments:
#   Message à afficher.
#######################################
echec() {
	echo "❌ $*" >&2
	exit 1
}

#######################################
# Supprime la machine et les fichiers temporaires.
# Globals:
#   travail
#######################################
nettoyer() {
	if VBoxManage showvminfo "${MACHINE}" > /dev/null 2>&1; then
		VBoxManage controlvm "${MACHINE}" poweroff > /dev/null 2>&1 || true
		sleep 2
		VBoxManage unregistervm "${MACHINE}" --delete > /dev/null 2>&1 || true
	fi
	[[ -z "${travail}" ]] || rm --recursive --force "${travail}"
}

#######################################
# Vérifie la présence des outils nécessaires.
#######################################
verifier_outils() {
	local outil
	for outil in VBoxManage xorriso curl sha1sum tar; do
		command -v "${outil}" > /dev/null \
			|| echec "« ${outil} » est introuvable. Lance : bash scripts/preparer-fedora.sh"
	done
}

#######################################
# Télécharge l'ISO officiel dans le cache, puis vérifie son empreinte.
#######################################
telecharger_iso() {
	local iso="${CACHE}/${NOM_ISO}"
	mkdir --parents "${CACHE}"

	if [[ ! -s "${iso}" ]]; then
		echo "⬇️ Téléchargement d'Android-x86 (environ 1 Go)..."
		curl --fail --location --continue-at - --progress-bar \
			--output "${iso}.partiel" "${URL_ISO}"
		mv "${iso}.partiel" "${iso}"
	fi

	echo "🔎 Vérification de l'empreinte..."
	if ! echo "${SHA1_ISO}  ${iso}" | sha1sum --check --status; then
		rm --force "${iso}"
		echec "Empreinte inattendue : l'ISO a été supprimé. Relance la commande."
	fi
}

#######################################
# Prépare un ISO qui installe Android sans poser de question.
# Arguments:
#   ISO d'origine.
#   ISO à créer.
#######################################
preparer_iso() {
	local source="$1"
	local destination="$2"

	xorriso -osirrox on -indev "${source}" \
		-extract /isolinux/isolinux.cfg "${travail}/origine.cfg" 2> /dev/null

	# Les paramètres du noyau sont repris de l'ISO, pas devinés.
	local parametres
	parametres="$(sed --quiet --regexp-extended \
		's/^\s*append (initrd=.*) AUTO_INSTALL=0.*/\1/p' "${travail}/origine.cfg" | head --lines=1)"
	[[ -n "${parametres}" ]] || echec "Menu de démarrage inattendu dans l'ISO."

	# VIRT_WIFI=0 garde une carte Ethernet ordinaire au lieu d'un faux Wi-Fi.
	# L'installateur reporte ces paramètres dans le système installé.
	cat > "${travail}/isolinux.cfg" <<-CONFIGURATION
		default labo
		prompt 0
		timeout 10
		label labo
			kernel /kernel
			append ${parametres} VIRT_WIFI=0 ${LABO_ANDROID_NOYAU:-} AUTO_INSTALL=force DEBUG=
	CONFIGURATION

	xorriso -indev "${source}" -outdev "${destination}" \
		-boot_image any replay \
		-map "${travail}/isolinux.cfg" /isolinux/isolinux.cfg \
		-map "${RACINE}/android/5-labo" /scripts/5-labo \
		> "${travail}/xorriso.log" 2>&1 \
		|| { cat "${travail}/xorriso.log" >&2; echec "Préparation de l'ISO impossible."; }
}

#######################################
# Crée la machine temporaire.
# Arguments:
#   ISO d'installation.
#######################################
creer_machine() {
	VBoxManage createvm --name "${MACHINE}" --ostype Linux26_64 --register \
		--basefolder "${travail}" > /dev/null

	# VBoxSVGA : les autres cartes graphiques donnent souvent un écran noir.
	VBoxManage modifyvm "${MACHINE}" \
		--memory 2048 --cpus 2 --ioapic on --firmware bios \
		--graphicscontroller vboxsvga --vram 128 \
		--mouse usbtablet --usb-ohci on \
		--nic1 none \
		--boot1 disk --boot2 dvd --boot3 none \
		--uart1 0x3F8 4 --uart-mode1 file "${travail}/serie.log"

	VBoxManage createmedium disk --filename "${travail}/android.vdi" \
		--size "${TAILLE_DISQUE_MO}" > /dev/null
	VBoxManage storagectl "${MACHINE}" --name SATA --add sata \
		--portcount 2 --bootable on
	VBoxManage storageattach "${MACHINE}" --storagectl SATA --port 0 \
		--type hdd --medium "${travail}/android.vdi"
	VBoxManage storageattach "${MACHINE}" --storagectl SATA --port 1 \
		--type dvddrive --medium "$1"
}

#######################################
# Lance l'installation et attend qu'Android signale sa fin.
#######################################
installer() {
	echo "📱 Installation d'Android (quelques minutes)..."
	VBoxManage startvm "${MACHINE}" --type headless > /dev/null

	local debut="${SECONDS}"
	local minute=0
	until grep --quiet --extended-regexp 'LABO_(OK|ECHEC)' "${travail}/serie.log" 2> /dev/null; do
		if (( SECONDS - debut > DUREE_MAX_S )); then
			# La capture montre où l'installation s'est arrêtée.
			VBoxManage controlvm "${MACHINE}" screenshotpng "${CACHE}/echec.png" || true
			echec "Durée maximale dépassée. Capture d'écran : ${CACHE}/echec.png"
		fi
		if (( (SECONDS - debut) / 60 > minute )); then
			minute=$(( (SECONDS - debut) / 60 ))
			echo "   ⏳ ${minute} min"
		fi
		sleep 3
	done

	if ! grep --quiet 'LABO_OK' "${travail}/serie.log"; then
		cp "${travail}/serie.log" "${CACHE}/echec.log"
		echec "L'installation a échoué. Journal : ${CACHE}/echec.log"
	fi

	# La machine s'éteint seule. Son verrou est libéré peu après.
	local essai
	for (( essai = 0; essai < 30; essai++ )); do
		if VBoxManage showvminfo "${MACHINE}" --machinereadable | grep --quiet '^VMState="poweroff"'; then
			sleep 3
			return
		fi
		sleep 2
	done
	VBoxManage controlvm "${MACHINE}" poweroff > /dev/null
	sleep 5
}

#######################################
# Exporte la machine sous forme de box Vagrant.
# Arguments:
#   Fichier .box à créer.
#######################################
exporter() {
	local box="$1"
	local contenu="${travail}/box"
	mkdir --parents "${contenu}" "$(dirname "${box}")"

	echo "📦 Création de l'image Vagrant..."
	VBoxManage storageattach "${MACHINE}" --storagectl SATA --port 1 --medium none
	VBoxManage modifyvm "${MACHINE}" --uart-mode1 disconnected --uart1 off --nic1 nat
	VBoxManage export "${MACHINE}" --output "${contenu}/box.ovf" > /dev/null
	echo '{"provider": "virtualbox"}' > "${contenu}/metadata.json"

	# Le disque exporté est déjà compressé.
	tar --create --file "${box}.partiel" --directory "${contenu}" .
	mv "${box}.partiel" "${box}"
}

main() {
	(( $# == 1 )) || echec "Usage : creer-box-android.sh FICHIER_BOX"
	verifier_outils
	trap nettoyer EXIT
	mkdir --parents "${CACHE}"
	travail="$(mktemp --directory "${CACHE}/construction.XXXXXX")"

	telecharger_iso
	preparer_iso "${CACHE}/${NOM_ISO}" "${travail}/installation.iso"
	creer_machine "${travail}/installation.iso"
	installer
	exporter "$1"
	echo "✅ Image Android créée."
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	main "$@"
fi
