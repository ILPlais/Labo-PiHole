# Rétablit les emojis dans les messages des scripts PowerShell.
#
# Vagrant lit la sortie de Windows dans l'ancien codage de la console (CP437 ou
# CP850), qui ne contient aucun emoji : ils deviennent des « ? ». Les scripts
# écrivent donc un code en ASCII, par exemple [[U+2705]], et ce fichier le
# remplace par l'emoji une fois le texte arrivé sur Fedora.

require "vagrant/util/silence_warnings"

begin
	Vagrant::Util::SilenceWarnings.silence! do
		require "winrm"
	end
rescue LoadError
	# Sans cette bibliothèque, seuls les emojis manquent : le labo fonctionne.
	warn "⚠️ Bibliothèque WinRM introuvable : les emojis de Windows ne seront pas affichés."
end

# Complète le décodeur de la bibliothèque WinRM utilisée par Vagrant.
module EmojisWinrm
	# Code d'un caractère Unicode : [[U+2705]], [[U+1F389]]...
	CODE = /\[\[U\+(\h{4,6})\]\]/

	# Décode un message reçu de Windows.
	#
	# Args:
	#   message: Message WinRM à décoder.
	#
	# Returns:
	#   Le texte, emojis compris, ou nil si le message n'en contient pas.
	def decode(message)
		texte = super
		return texte unless texte.is_a?(String) && texte.include?("[[U+")

		texte.gsub(CODE) { [Regexp.last_match(1).hex].pack("U") }
	end
end

WinRM::PSRP::PowershellOutputDecoder.prepend(EmojisWinrm) if defined?(WinRM::PSRP::PowershellOutputDecoder)
