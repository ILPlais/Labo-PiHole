#!/usr/bin/env bash
#
# Prépare Fedora pour le labo Pi-hole : VirtualBox, Vagrant, Ansible
# et les outils pour Android.
# Peut être relancé sans risque.

set -o errexit -o nounset -o pipefail

# Dernière version de Fedora connue du dépôt HashiCorp (décembre 2026).
readonly FEDORA_HASHICORP=44

# Clé de signature des modules noyau, utilisée avec Secure Boot.
readonly CLE_MOK=/etc/pki/akmods/certs/public_key.der

# Passe à 1 si un redémarrage est nécessaire.
redemarrage=0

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
# Vérifie que la machine convient.
#######################################
verifier_systeme() {
	[[ "${EUID}" -ne 0 ]] || echec "Lance ce script sans sudo : il le demandera lui-même."
	[[ -f /etc/fedora-release ]] || echec "Ce script est prévu pour Fedora."
	[[ ! -e /run/ostree-booted ]] || echec "Les Fedora atomiques (Silverblue, Kinoite) ne sont pas gérées."
	[[ "$(uname --machine)" == "x86_64" ]] || echec "Un processeur x86_64 est nécessaire."
	grep --quiet --extended-regexp '\b(vmx|svm)\b' /proc/cpuinfo \
		|| echec "La virtualisation est désactivée : active VT-x ou AMD-V dans l'UEFI."
	echo "✅ Système compatible."
}

#######################################
# Indique si Secure Boot est actif.
# Returns:
#   0 si Secure Boot est actif, une autre valeur sinon.
#######################################
secure_boot_actif() {
	local etat
	etat="$(mokutil --sb-state 2>/dev/null || true)"
	[[ "${etat}" == *"SecureBoot enabled"* ]]
}

#######################################
# Installe VirtualBox depuis RPM Fusion, sauf s'il est déjà présent.
#######################################
installer_virtualbox() {
	if command -v VBoxManage > /dev/null; then
		echo "✅ VirtualBox est déjà installé."
		return
	fi

	local noyau
	noyau="$(uname --kernel-release)"

	if ! rpm --query --quiet rpmfusion-free-release; then
		echo "📦 Ajout du dépôt RPM Fusion..."
		sudo dnf install --assumeyes \
			"https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-$(rpm --eval '%fedora').noarch.rpm"
	fi

	echo "📦 Installation des outils de compilation..."
	sudo dnf install --assumeyes akmods mokutil "kernel-devel-${noyau}" \
		|| echec "En-têtes du noyau ${noyau} introuvables. Lance « sudo dnf upgrade », redémarre, puis relance ce script."

	# La clé doit exister avant la compilation, pour que le module soit signé.
	sudo test -e "${CLE_MOK}" || sudo kmodgenca --auto

	echo "📦 Installation de VirtualBox..."
	sudo dnf install --assumeyes VirtualBox akmod-VirtualBox

	echo "🔨 Compilation du module noyau (quelques minutes)..."
	sudo akmods --force --kernels "${noyau}" \
		|| echec "Échec de la compilation : consulte /var/cache/akmods/VirtualBox/."
}

#######################################
# Déclare la clé de signature auprès de Secure Boot.
# Globals:
#   redemarrage
#######################################
configurer_secure_boot() {
	if ! secure_boot_actif; then
		echo "✅ Secure Boot est inactif : aucune signature nécessaire."
		return
	fi

	if ! sudo test -e "${CLE_MOK}"; then
		echo "⚠️ VirtualBox ne vient pas de RPM Fusion : signe son module toi-même si nécessaire."
		return
	fi

	local etat
	etat="$(sudo LC_ALL=C mokutil --test-key "${CLE_MOK}" 2>&1 || true)"
	if [[ "${etat}" == *"already enrolled"* ]]; then
		echo "✅ La clé est déjà reconnue par Secure Boot."
		return
	fi

	echo "🔐 Secure Boot est actif : choisis un mot de passe temporaire."
	echo "⌨️ Il sera à saisir au redémarrage en clavier QWERTY américain."
	echo "   Le plus simple : uniquement des chiffres, saisis au pavé numérique."
	sudo mokutil --import "${CLE_MOK}"
	redemarrage=1
}

#######################################
# Empêche KVM de monopoliser la virtualisation du processeur.
#
# Depuis Linux 6.12, KVM la réserve dès son chargement, ce qui bloque
# VirtualBox. Avec ce réglage, KVM ne la réserve qu'au démarrage d'une de
# ses machines : QEMU reste utilisable, mais pas en même temps que VirtualBox.
# Globals:
#   redemarrage
#######################################
configurer_kvm() {
	local fichier=/etc/modprobe.d/labo-virtualbox.conf
	local parametre=/sys/module/kvm/parameters/enable_virt_at_load

	if [[ ! -e "${fichier}" ]]; then
		echo "options kvm enable_virt_at_load=0" | sudo tee "${fichier}" > /dev/null
		echo "🧠 Cohabitation de KVM et VirtualBox configurée."
	fi

	# Le réglage n'est lu qu'au chargement du module.
	if [[ -r "${parametre}" && "$(< "${parametre}")" == "Y" ]]; then
		redemarrage=1
	fi
}

#######################################
# Installe Vagrant depuis le dépôt HashiCorp.
#
# La version 2.3 fournie par Fedora refuse VirtualBox 7.2.
#######################################
installer_vagrant() {
	local depot=/etc/yum.repos.d/hashicorp.repo
	local version_fedora
	version_fedora="$(rpm --eval '%fedora')"

	if [[ ! -e "${depot}" ]]; then
		echo "📦 Ajout du dépôt HashiCorp..."
		sudo curl --fail --silent --show-error --location \
			--output "${depot}" \
			https://rpm.releases.hashicorp.com/fedora/hashicorp.repo

		# Vagrant est autonome : le paquet d'une Fedora plus ancienne convient.
		if (( version_fedora > FEDORA_HASHICORP )); then
			sudo sed --in-place "s/\$releasever/${FEDORA_HASHICORP}/g" "${depot}"
		fi
	fi

	# Sans --assumeyes : remplacer le Vagrant de Fedora peut retirer le module
	# libvirt, à toi d'en décider.
	if rpm --query --quiet vagrant; then
		sudo dnf upgrade vagrant
	else
		sudo dnf install --assumeyes vagrant
	fi

	local version
	version="$(rpm --query --queryformat '%{VERSION}' vagrant)"
	[[ "$(printf '%s\n' 2.4.9 "${version}" | sort --version-sort | head --lines=1)" == "2.4.9" ]] \
		|| echec "Vagrant ${version} est trop ancien : la version 2.4.9 est nécessaire."
	echo "✅ Vagrant ${version} est installé."
}

#######################################
# Installe Ansible depuis les dépôts de Fedora.
#######################################
installer_ansible() {
	if ! command -v ansible-playbook > /dev/null; then
		echo "📦 Installation d'Ansible..."
		sudo dnf install --assumeyes ansible-core
	fi
	echo "✅ Ansible est installé."
}

#######################################
# Installe les outils des machines Android : ADB, xorriso, et ceux qui servent
# à préparer le disque de CapivaOS.
#######################################
installer_outils_android() {
	local outil
	for outil in adb xorriso sgdisk mkfs.fat mcopy mke2fs; do
		if ! command -v "${outil}" > /dev/null; then
			echo "📦 Installation des outils pour Android..."
			sudo dnf install --assumeyes \
				android-tools xorriso gdisk dosfstools mtools e2fsprogs
			break
		fi
	done
	echo "✅ Les outils pour Android sont installés."
}

#######################################
# Charge VirtualBox, ou annonce le redémarrage nécessaire.
# Globals:
#   redemarrage
#######################################
terminer() {
	if (( redemarrage == 0 )) && ! sudo modprobe vboxdrv; then
		redemarrage=1
	fi

	if (( redemarrage == 1 )); then
		echo "🔄 Redémarre Fedora, puis lance : vagrant up"
		if secure_boot_actif; then
			echo "🔐 Si l'écran bleu MokManager apparaît : Enroll MOK > Continue > Yes > mot de passe > Reboot."
			echo "   Il ne reste affiché qu'une dizaine de secondes."
		fi
	else
		echo "🎉 Tout est prêt. Lance : vagrant up"
	fi
}

main() {
	verifier_systeme
	installer_virtualbox
	configurer_secure_boot
	configurer_kvm
	installer_ansible
	installer_outils_android
	installer_vagrant
	terminer
}

main "$@"
