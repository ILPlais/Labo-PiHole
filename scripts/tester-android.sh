#!/usr/bin/env bash
#
# Vérifie, depuis Fedora, que Pi-hole filtre bien une machine Android.
# Le code de sortie vaut 1 si au moins un test échoue.
#
# Usage:
#   tester-android.sh [android|capiva] [DOMAINE_BLOQUE] [DOMAINE_AUTORISE]

set -o nounset -o pipefail

readonly MACHINE="${1:-android}"
case "${MACHINE}" in
	android) readonly ADRESSE_ADB=127.0.0.1:15555 ;;
	capiva) readonly ADRESSE_ADB=127.0.0.1:15556 ;;
	*)
		echo "❌ Machine inconnue : ${MACHINE} (android ou capiva)." >&2
		exit 1
		;;
esac
readonly PASSERELLE=192.168.50.254
readonly DOMAINE_BLOQUE="${2:-ad.doubleclick.net}"
readonly DOMAINE_AUTORISE="${3:-www.debian.org}"

echecs=0

#######################################
# Exécute une commande dans Android.
# Arguments:
#   Commande à exécuter.
#######################################
android() {
	timeout 30 adb -s "${ADRESSE_ADB}" shell "$1" < /dev/null 2>&1 | tr --delete '\r'
}

#######################################
# Donne l'adresse d'un domaine, vue par Android.
# Arguments:
#   Nom de domaine.
# Outputs:
#   L'adresse IPv4, ou rien si le domaine n'est pas résolu.
#######################################
resoudre() {
	# Seule la première ligne de ping compte : elle contient l'adresse.
	android "ping -c 1 -W 2 $1" | sed --quiet --regexp-extended \
		's/^PING [^(]*\(([0-9.]+)\).*/\1/p' | head --lines=1
}

#######################################
# Affiche le résultat d'un test.
# Globals:
#   echecs
# Arguments:
#   Description du test.
#   Constat affiché en cas d'échec.
#   Commande de vérification et ses arguments.
#######################################
verifier() {
	local nom="$1"
	local constat="$2"
	shift 2
	if "$@"; then
		echo "✅ [OK]    ${nom}"
	else
		echo "❌ [ECHEC] ${nom}"
		echo "          Constat : ${constat:-aucune réponse}"
		echecs=$(( echecs + 1 ))
	fi
}

adb connect "${ADRESSE_ADB}" > /dev/null
if [[ "$(android 'getprop sys.boot_completed')" != "1" ]]; then
	echo "❌ Android ne répond pas. Lance d'abord : vagrant up ${MACHINE}" >&2
	exit 1
fi

route="$(android 'ip route get 9.9.9.9' | head --lines=1)"
adresse_autorisee="$(resoudre "${DOMAINE_AUTORISE}")"
adresse_bloquee="$(resoudre "${DOMAINE_BLOQUE}")"

verifier "Passerelle : la route vers Internet mène à Pi-hole" "${route}" \
	test "${route#*via "${PASSERELLE}"}" != "${route}"
verifier "DNS : ${DOMAINE_AUTORISE} est résolu" "${adresse_autorisee}" \
	test -n "${adresse_autorisee}" -a "${adresse_autorisee}" != "0.0.0.0"
verifier "Filtrage : ${DOMAINE_BLOQUE} est bloqué" "${adresse_bloquee}" \
	test "${adresse_bloquee}" = "0.0.0.0"

if (( echecs > 0 )); then
	echo "❌ ${echecs} test(s) en échec."
	exit 1
fi
echo "🎉 Tous les tests sont réussis."
