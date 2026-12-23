# Permet à Vagrant de piloter une machine Android.
#
# Vagrant pilote ses machines par SSH ou WinRM, absents d'Android. Ce fichier
# lui apprend à utiliser ADB, l'outil de débogage d'Android, pour savoir quand
# le démarrage est terminé et pour éteindre la machine proprement.
#
# Android n'est relié qu'au réseau du labo. ADB passe donc par la machine
# Pi-hole, qui transmet le port (voir ansible/templates/nftables.conf.j2).

require "vagrant/util/env"
require "vagrant/util/subprocess"

module LaboAndroid
	# Adresse d'Android vue depuis Fedora. Le port 5555 habituel est évité : ADB
	# y chercherait aussi un émulateur, et la machine apparaîtrait deux fois.
	PORT_ADB_HOTE = 15555
	ADRESSE_ADB = "127.0.0.1:#{PORT_ADB_HOTE}"

	# Image Vagrant, construite par scripts/creer-box-android.sh.
	NOM_BOX = "labo/android-x86-9.0-r2"
	FICHIER_BOX = File.join(
		ENV.fetch("XDG_CACHE_HOME", File.join(Dir.home, ".cache")),
		"labo-pihole",
		"android-x86-9.0-r2.box"
	)
	SCRIPT_BOX = File.expand_path("../scripts/creer-box-android.sh", __dir__)

	# Erreur affichée telle quelle par Vagrant.
	class Erreur < Vagrant::Errors::VagrantError
		# Args:
		#   texte: Message destiné à l'utilisateur.
		def initialize(texte)
			@texte = texte
			super()
		end

		# Returns:
		#   Le message destiné à l'utilisateur.
		def error_message
			@texte
		end
	end

	# Vérifie que tout est prêt avant de démarrer Android.
	#
	# Construit l'image Vagrant si elle n'existe pas encore.
	#
	# Args:
	#   machine: Machine Vagrant d'Android.
	#
	# Raises:
	#   Erreur: S'il manque un outil, l'image ou la machine Pi-hole.
	def self.preparer(machine)
		unless Vagrant::Util::Which.which("adb")
			raise Erreur, "❌ ADB est introuvable. Lance : bash scripts/preparer-fedora.sh"
		end

		pihole = machine.env.machine(:pihole, :virtualbox)
		unless pihole.state.id == :running
			raise Erreur, "❌ Android a besoin de Pi-hole. Lance d'abord : vagrant up pihole"
		end

		return if machine.box || File.file?(FICHIER_BOX)

		machine.ui.info("📱 Première utilisation : construction de l'image Android.")
		reussi = Vagrant::Util::Env.with_clean_env do
			system("bash", SCRIPT_BOX, FICHIER_BOX)
		end
		raise Erreur, "❌ L'image Android n'a pas pu être construite." unless reussi
	end

	# Communique avec Android par ADB.
	class Communicateur < Vagrant.plugin("2", :communicator)
		# Durée maximale d'une commande ADB, en secondes.
		DELAI = 20

		# Args:
		#   machine: Machine Vagrant d'Android.
		def initialize(machine)
			@machine = machine
			@serveur_lance = false
		end

		# Returns:
		#   true si Android a fini de démarrer.
		def ready?
			lancer_serveur
			adb("connect", ADRESSE_ADB)
			resultat = adb("-s", ADRESSE_ADB, "shell", "getprop sys.boot_completed")
			return true if resultat&.stdout.to_s.strip == "1"

			# Une connexion ouverte trop tôt peut rester inutilisable.
			adb("disconnect", ADRESSE_ADB)
			sleep 2
			false
		end

		# Exécute une commande dans Android.
		#
		# Args:
		#   commande: Commande à exécuter.
		#   options: Options de Vagrant ; seule :error_check est prise en compte.
		#
		# Returns:
		#   Le code de sortie de la commande.
		def execute(commande, options = nil)
			resultat = adb("-s", ADRESSE_ADB, "shell", commande)
			code = resultat ? resultat.exit_code : 1
			if resultat && block_given?
				yield(:stdout, resultat.stdout)
				yield(:stderr, resultat.stderr)
			end
			if code != 0 && (options || {}).fetch(:error_check, true)
				raise Erreur, "❌ Échec de la commande Android : #{commande}"
			end
			code
		end
		alias sudo execute

		# Returns:
		#   true si la commande réussit dans Android.
		def test(commande, _options = nil)
			execute(commande, error_check: false).zero?
		end

		private

		# Lance le serveur ADB à part : il reste actif après la commande.
		def lancer_serveur
			return if @serveur_lance

			Vagrant::Util::Env.with_clean_env do
				system("adb", "start-server", out: File::NULL, err: File::NULL)
			end
			@serveur_lance = true
		end

		# Returns:
		#   Le résultat de la commande ADB, ou nil si elle a trop duré.
		def adb(*arguments)
			Vagrant::Util::Subprocess.execute("adb", *arguments, timeout: DELAI)
		rescue Vagrant::Util::Subprocess::TimeoutExceeded
			nil
		end
	end

	# Décrit Android à Vagrant.
	class Invite < Vagrant.plugin("2", :guest)
		# Returns:
		#   false : le type est toujours indiqué dans le Vagrantfile.
		def detect?(_machine)
			false
		end
	end

	# Extinction propre, utilisée par « vagrant halt ».
	module Extinction
		# Args:
		#   machine: Machine Vagrant d'Android.
		def self.halt(machine)
			machine.communicate.execute("reboot -p", error_check: false)
		end
	end

	# Déclare le tout auprès de Vagrant.
	class Extension < Vagrant.plugin("2")
		name "Android par ADB"

		communicator("android") { Communicateur }
		guest("android") { Invite }
		guest_capability("android", "halt") { Extinction }
	end
end
