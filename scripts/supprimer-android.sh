#!/usr/bin/env bash
#
# Supprime une machine Android et son image, pour la reconstruire de zéro.
#
# Vagrant ne supprime pas tout : il laisse dans VirtualBox le master, dont la
# machine est un clone. Les ISO téléchargés sont conservés.
#
# Usage:
#   supprimer-android.sh android|capiva

set -o errexit -o nounset -o pipefail

readonly NOM="${1:-}"
case "${NOM}" in
	android)
		readonly BOX="labo/android-x86-9.0-r2"
		readonly FICHIER="android-x86-9.0-r2.box"
		;;
	capiva)
		readonly BOX="labo/capivaos-android-17"
		readonly FICHIER="capivaos-android-17.box"
		;;
	*)
		echo "❌ Usage : supprimer-android.sh android|capiva" >&2
		exit 1
		;;
esac

cd "$(dirname "${BASH_SOURCE[0]}")/.."

echo "⚠️ La machine « ${NOM} », ses applications et ses réglages vont être supprimés."
read -r -p "Continuer ? [o/N] " reponse
[[ "${reponse}" == [oO]* ]] || { echo "Annulé."; exit 0; }

vagrant destroy --force "${NOM}"

# Le master doit être supprimé avant l'image, qui contient son identifiant.
dossier="${VAGRANT_HOME:-${HOME}/.vagrant.d}/boxes/${BOX/\//-VAGRANTSLASH-}"
if [[ -d "${dossier}" ]]; then
	while IFS= read -r fichier; do
		master="$(< "${fichier}")"
		if VBoxManage showvminfo "${master}" > /dev/null 2>&1; then
			VBoxManage unregistervm "${master}" --delete > /dev/null 2>&1
			echo "🗑️ Master supprimé."
		fi
	done < <(find "${dossier}" -name master_id)
	vagrant box remove --force "${BOX}"
fi

rm --force "${XDG_CACHE_HOME:-${HOME}/.cache}/labo-pihole/${FICHIER}"
echo "✅ Terminé. Pour la recréer : vagrant up ${NOM}"
