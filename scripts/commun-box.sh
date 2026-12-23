# shellcheck shell=bash
#
# Fonctions communes à la construction des images Vagrant d'Android.
# Ce fichier est inclus par les scripts creer-box-*.sh, pas exécuté.
#
# Le script appelant définit MACHINE, le nom de sa machine temporaire.

CACHE="${XDG_CACHE_HOME:-${HOME}/.cache}/labo-pihole"
readonly CACHE

# Dossier temporaire, défini par preparer_travail.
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
# Vérifie la présence des outils nécessaires.
# Arguments:
#   Noms des commandes.
#######################################
verifier_outils() {
	local outil
	for outil in "$@"; do
		command -v "${outil}" > /dev/null \
			|| echec "« ${outil} » est introuvable. Lance : bash scripts/preparer-fedora.sh"
	done
}

#######################################
# Supprime la machine et les fichiers temporaires.
# Globals:
#   MACHINE, travail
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
# Crée le dossier temporaire et prévoit son nettoyage.
# Globals:
#   CACHE, travail
#######################################
preparer_travail() {
	mkdir --parents "${CACHE}"
	trap nettoyer EXIT
	travail="$(mktemp --directory "${CACHE}/construction.XXXXXX")"
}

#######################################
# Exporte la machine éteinte sous forme de box Vagrant.
# Globals:
#   MACHINE, travail
# Arguments:
#   Fichier .box à créer.
#######################################
exporter() {
	local box="$1"
	local contenu="${travail}/box"
	mkdir --parents "${contenu}" "$(dirname "${box}")"

	echo "📦 Création de l'image Vagrant..."
	VBoxManage export "${MACHINE}" --output "${contenu}/box.ovf" > /dev/null
	echo '{"provider": "virtualbox"}' > "${contenu}/metadata.json"

	# Le disque exporté est déjà compressé.
	tar --create --file "${box}.partiel" --directory "${contenu}" .
	mv "${box}.partiel" "${box}"
}
