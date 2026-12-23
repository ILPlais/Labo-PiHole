#!/usr/bin/env bash
#
# Construit l'image Vagrant (« box ») de CapivaOS, un portage non officiel de
# LineageOS 24 (Android 17) pour PC.
#
# L'installateur de CapivaOS est graphique. Mais un système installé n'est qu'un
# dossier sur une partition, accompagné du chargeur GRUB. Ce script prépare donc
# le disque directement, à partir de l'ISO.
# Vagrant le lance lui-même au premier « vagrant up capiva ».
#
# Usage:
#   creer-box-capiva.sh FICHIER_BOX
#
# Variables d'environnement:
#   LABO_CAPIVA_ISO: ISO à utiliser. Par défaut, le plus récent du dossier
#     Téléchargements, sinon le dernier publié sur SourceForge.
#   LABO_ANDROID_NOYAU: Paramètres ajoutés au noyau, par exemple « nomodeset ».

set -o errexit -o nounset -o pipefail

readonly URL_DOSSIER="https://sourceforge.net/projects/capivaos/files/android-17"
readonly MOTIF_ISO='lineage-pc-combined-[0-9]+-[0-9]+\.iso'

# shellcheck disable=SC2034  # Utilisée par commun-box.sh.
readonly MACHINE="labo-capiva-construction-$$"

# Disque : table GPT, partition EFI, puis partition ext4 pour le système.
readonly TAILLE_DISQUE_MO=32768
readonly DEBUT_EFI_MO=1
readonly TAILLE_EFI_MO=256
readonly DEBUT_SYSTEME_MO=$(( DEBUT_EFI_MO + TAILLE_EFI_MO ))
readonly TAILLE_SYSTEME_MO=$(( TAILLE_DISQUE_MO - DEBUT_SYSTEME_MO - 1 ))

# Identifiant du système installé : GRUB et CapivaOS le retrouvent grâce à lui.
readonly IDENTIFIANT=labo

RACINE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly RACINE
# shellcheck source=commun-box.sh
source "${RACINE}/scripts/commun-box.sh"

# ISO retenu, défini par choisir_iso.
iso=""

#######################################
# Télécharge un fichier publié par CapivaOS.
# Arguments:
#   Nom du fichier.
#   Destination.
#######################################
telecharger() {
	curl --fail --location --progress-bar --output "$2.partiel" "${URL_DOSSIER}/$1/download"
	mv "$2.partiel" "$2"
}

#######################################
# Trouve un ISO sur l'ordinateur, sinon télécharge le dernier publié.
# Globals:
#   iso
#######################################
choisir_iso() {
	if [[ -n "${LABO_CAPIVA_ISO:-}" ]]; then
		[[ -s "${LABO_CAPIVA_ISO}" ]] || echec "ISO introuvable : ${LABO_CAPIVA_ISO}"
		iso="${LABO_CAPIVA_ISO}"
		return
	fi

	# Les noms contiennent la date : le dernier par ordre alphabétique est le
	# plus récent.
	local telechargements
	telechargements="$(xdg-user-dir DOWNLOAD 2> /dev/null || echo "${HOME}/Téléchargements")"
	iso="$(find "${telechargements}" "${CACHE}" -maxdepth 1 -type f -size +1G \
		-regextype posix-extended -regex ".*/${MOTIF_ISO}" -printf '%f\t%p\n' 2> /dev/null \
		| sort | tail --lines=1 | cut --fields=2 || true)"
	if [[ -n "${iso}" ]]; then
		echo "💿 ISO trouvé : ${iso}"
		return
	fi

	local nom
	nom="$(curl --fail --silent --location "${URL_DOSSIER}/" \
		| grep --only-matching --extended-regexp "${MOTIF_ISO}" | sort | tail --lines=1 || true)"
	[[ -n "${nom}" ]] || echec "Impossible de trouver la dernière version. Télécharge l'ISO et son fichier" \
		"« .sha256 » dans ${telechargements}, puis relance la commande : ${URL_DOSSIER}/"

	echo "⬇️ Téléchargement de ${nom} (environ 3 Go)..."
	iso="${CACHE}/${nom}"
	telecharger "${nom}" "${iso}"
}

#######################################
# Compare l'ISO à l'empreinte publiée avec lui.
# Globals:
#   iso
#######################################
verifier_iso() {
	local nom empreinte="${iso}.sha256"
	nom="$(basename "${iso}")"
	if [[ ! -s "${empreinte}" ]]; then
		empreinte="${travail}/iso.sha256"
		telecharger "${nom}.sha256" "${empreinte}" \
			|| echec "Fichier « ${nom}.sha256 » introuvable : place-le à côté de l'ISO."
	fi

	echo "🔎 Vérification de l'empreinte..."
	local attendue obtenue
	attendue="$(grep --only-matching --extended-regexp --max-count=1 '[0-9a-f]{64}' "${empreinte}" || true)"
	obtenue="$(sha256sum < "${iso}" | cut --delimiter=' ' --fields=1)"
	[[ -n "${attendue}" && "${attendue}" == "${obtenue}" ]] \
		|| echec "Empreinte inattendue : supprime ${iso}, puis recommence."
}

#######################################
# Extrait de l'ISO les fichiers utiles et écrit le menu de démarrage.
# Globals:
#   iso, travail
#######################################
extraire() {
	local dossier="${travail}/systeme/lineage"
	mkdir --parents "${dossier}"

	echo "📂 Extraction du système..."
	xorriso -osirrox on -indev "${iso}" \
		-extract /lineage/kernel "${dossier}/kernel" \
		-extract /lineage/initrd.img "${dossier}/initrd.img" \
		-extract /lineage/system.img "${dossier}/system.img" \
		-extract /lineage/grubx64.efi "${travail}/grubx64.efi" \
		-extract /boot/grub/grub.cfg "${travail}/origine.cfg" \
		> "${travail}/xorriso.log" 2>&1 \
		|| { tail --lines=20 "${travail}/xorriso.log" >&2; echec "Contenu inattendu dans l'ISO."; }
	chmod --recursive u+w "${travail}/systeme" "${travail}/grubx64.efi" "${travail}/origine.cfg"
	echo "${IDENTIFIANT}" > "${dossier}/install-${IDENTIFIANT}.id"

	# Les paramètres du noyau sont repris de l'ISO, sans ceux du mode « live ».
	local parametres
	parametres="$(sed --quiet --regexp-extended \
		's|^\s*linux /lineage/kernel (.*pc\.live=1.*)$|\1|p' "${travail}/origine.cfg" | head --lines=1 \
		| sed --regexp-extended 's/ (pc\.live=1|pc\.id=live|quiet)( |$)/ /g; s/ (pc\.live=1|pc\.id=live|quiet)( |$)/ /g')"
	[[ -n "${parametres}" ]] || echec "Menu de démarrage inattendu dans l'ISO."
	parametres="${parametres% } pc.id=${IDENTIFIANT} androidboot.pc.adb=1 ${LABO_ANDROID_NOYAU:-}"

	cat > "${travail}/grub.cfg" <<-CONFIGURATION
		set timeout=3
		set default=0
		search --no-floppy --set=root --file /lineage/install-${IDENTIFIANT}.id

		menuentry "CapivaOS" {
			linux /lineage/kernel ${parametres} quiet
			initrd /lineage/initrd.img
		}

		menuentry "CapivaOS (sans acceleration graphique)" {
			linux /lineage/kernel ${parametres} nomodeset
			initrd /lineage/initrd.img
		}
	CONFIGURATION
}

#######################################
# Autorise d'avance cet ordinateur à piloter CapivaOS avec ADB.
#
# Android accepte sans rien demander les clés du fichier /adb_keys. Il est
# ajouté par un module : CapivaOS superpose au système, sans le modifier, les
# images du dossier « addons ».
# Globals:
#   travail
#######################################
autoriser_adb() {
	local cle="${HOME}/.android/adbkey"
	local module="${travail}/module"
	local addons="${travail}/systeme/lineage/addons"
	mkdir --parents "${module}" "${addons}" "$(dirname "${cle}")"

	echo "🔑 Autorisation d'ADB pour cet ordinateur..."
	[[ -s "${cle}" ]] || adb keygen "${cle}" > /dev/null 2>&1
	adb pubkey "${cle}" > "${module}/adb_keys" 2> /dev/null \
		|| echec "Clé d'ADB illisible : ${cle}"
	chmod 644 "${module}/adb_keys"

	mke2fs -q -F -t ext4 -L labo-adb -O '^has_journal' -E root_owner=0:0 \
		-d "${module}" "${addons}/labo-adb.img" 4M
}

#######################################
# Crée la partition du système et y copie les fichiers.
#
# mke2fs 1.47.3 (Fedora 44) échoue s'il copie lui-même un fichier de plus de
# 2 Go depuis un dossier. Depuis une archive tar, il y arrive, mais cette option
# n'est pas toujours activée : la copie se fait alors avec sudo.
# Globals:
#   travail
# Arguments:
#   Disque à remplir.
#   Position de la partition, en octets.
#######################################
remplir_systeme() {
	local disque="$1"
	local position="$2"
	local -a creation=(
		mke2fs -q -F -t ext4 -L LINEAGE
		# GRUB ne lit pas les options ext4 les plus récentes.
		-O '^metadata_csum_seed,^orphan_file'
		-E "offset=${position},root_owner=0:0"
	)

	# Les fichiers doivent appartenir à root, pas à l'utilisateur de Fedora.
	if tar --create --owner=0 --group=0 --numeric-owner --directory "${travail}/systeme" . 2> /dev/null \
		| "${creation[@]}" -d - "${disque}" "${TAILLE_SYSTEME_MO}M" > /dev/null 2>&1; then
		return
	fi

	echo "🔑 La copie du système demande les droits administrateur."
	"${creation[@]}" "${disque}" "${TAILLE_SYSTEME_MO}M"
	mkdir --parents "${travail}/montage"
	sudo bash -s -- "${disque}" "${position}" "${travail}/systeme/lineage" "${travail}/montage" <<-'COPIE'
		set -o errexit
		mount --options "loop,offset=$2" "$1" "$4"
		trap 'umount "$4"' EXIT
		cp --recursive --no-preserve=ownership "$3" "$4/"
	COPIE
}

#######################################
# Assemble le disque, puis le convertit au format de VirtualBox.
# Globals:
#   travail
#######################################
assembler_disque() {
	local disque="${travail}/disque.raw"
	local -r mo=$(( 1024 * 1024 ))

	echo "🧩 Assemblage du disque..."
	truncate --size="${TAILLE_DISQUE_MO}M" "${disque}"
	sgdisk --clear \
		--new="1:${DEBUT_EFI_MO}MiB:+${TAILLE_EFI_MO}MiB" --typecode=1:ef00 --change-name=1:EFI \
		--new="2:${DEBUT_SYSTEME_MO}MiB:+${TAILLE_SYSTEME_MO}MiB" --typecode=2:8300 --change-name=2:LINEAGE \
		"${disque}" > /dev/null

	# Partition EFI : GRUB, placé là où tout ordinateur le cherche.
	local -r efi="${disque}@@$(( DEBUT_EFI_MO * mo ))"
	mkfs.fat -F 32 -s 1 -n EFI --offset=$(( DEBUT_EFI_MO * 2048 )) \
		"${disque}" $(( TAILLE_EFI_MO * 1024 )) > /dev/null 2>&1
	mmd -i "${efi}" ::/EFI ::/EFI/BOOT ::/EFI/LineageOS
	mcopy -i "${efi}" "${travail}/grubx64.efi" ::/EFI/BOOT/BOOTX64.EFI
	mcopy -i "${efi}" "${travail}/grub.cfg" ::/EFI/LineageOS/grub.cfg

	remplir_systeme "${disque}" $(( DEBUT_SYSTEME_MO * mo ))
	rm --recursive --force "${travail}/systeme"

	VBoxManage convertfromraw "${disque}" "${travail}/capiva.vdi" --format VDI > /dev/null
	rm --force "${disque}"
}

#######################################
# Crée la machine qui servira de modèle.
#######################################
creer_machine() {
	VBoxManage createvm --name "${MACHINE}" --ostype Linux26_64 --register \
		--basefolder "${travail}" > /dev/null

	# VMSVGA avec accélération 3D : la seule carte de VirtualBox que CapivaOS
	# prévoit. Souris relative : il prendrait une tablette pour un écran tactile.
	VBoxManage modifyvm "${MACHINE}" \
		--memory 4096 --cpus 2 --ioapic on --firmware efi \
		--graphicscontroller vmsvga --accelerate-3d on --vram 128 \
		--usb-xhci on --mouse usb \
		--nic1 nat \
		--boot1 disk --boot2 none --boot3 none
	VBoxManage storagectl "${MACHINE}" --name SATA --add sata \
		--portcount 1 --bootable on
	VBoxManage storageattach "${MACHINE}" --storagectl SATA --port 0 \
		--type hdd --medium "${travail}/capiva.vdi"
}

main() {
	(( $# == 1 )) || echec "Usage : creer-box-capiva.sh FICHIER_BOX"
	verifier_outils VBoxManage xorriso curl sha256sum tar sgdisk mkfs.fat mcopy mke2fs adb
	preparer_travail

	choisir_iso
	verifier_iso
	extraire
	autoriser_adb
	assembler_disque
	creer_machine
	exporter "$1"
	echo "✅ Image CapivaOS créée."
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	main "$@"
fi
