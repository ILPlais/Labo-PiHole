# Permet à Vagrant de piloter les machines Android.
#
# Vagrant pilote ses machines par SSH ou WinRM, absents d'Android. Ce fichier
# lui apprend à utiliser ADB, l'outil de débogage d'Android, pour savoir quand
# le démarrage est terminé et pour éteindre la machine proprement.
#
# Android n'est relié qu'au réseau du labo. ADB passe donc par la machine
# Pi-hole, qui transmet le port (voir ansible/templates/nftables.conf.j2).

require "socket"

require "vagrant/util/env"
require "vagrant/util/subprocess"

module LaboAndroid
	# Une machine Android du labo.
	#
	# Attributes:
	#   titre: Nom affiché.
	#   box: Nom de l'image Vagrant.
	#   fichier: Fichier de l'image, avant son ajout à Vagrant.
	#   script: Script qui construit l'image.
	#   port: Port d'ADB sur Fedora.
	Modele = Struct.new(:titre, :box, :fichier, :script, :port, keyword_init: true) do
		# Returns:
		#   L'adresse d'ADB vue depuis Fedora.
		def adresse
			"127.0.0.1:#{port}"
		end
	end

	CACHE = File.join(ENV.fetch("XDG_CACHE_HOME", File.join(Dir.home, ".cache")), "labo-pihole")
	SCRIPTS = File.expand_path("../scripts", __dir__)

	# Le port 5555 habituel est évité : ADB y chercherait aussi un émulateur, et
	# la machine apparaîtrait deux fois.
	MODELES = {
		android: Modele.new(
			titre: "Android-x86 9",
			box: "labo/android-x86-9.0-r2",
			fichier: File.join(CACHE, "android-x86-9.0-r2.box"),
			script: File.join(SCRIPTS, "creer-box-android.sh"),
			port: 15555
		),
		capiva: Modele.new(
			titre: "CapivaOS (Android 17)",
			box: "labo/capivaos-android-17",
			fichier: File.join(CACHE, "capivaos-android-17.box"),
			script: File.join(SCRIPTS, "creer-box-capiva.sh"),
			port: 15556
		)
	}.freeze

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

	# Vérifie que tout est prêt avant de démarrer une machine Android.
	#
	# Construit l'image Vagrant si elle n'existe pas encore.
	#
	# Args:
	#   machine: Machine Vagrant d'Android.
	#   relais: Port de la machine Pi-hole transmis à cette machine Android.
	#
	# Raises:
	#   Erreur: S'il manque un outil, l'image, ou si Pi-hole n'est pas prêt.
	def self.preparer(machine, relais)
		unless Vagrant::Util::Which.which("adb")
			raise Erreur, "❌ ADB est introuvable. Lance : bash scripts/preparer-fedora.sh"
		end

		pihole = machine.env.machine(:pihole, :virtualbox)
		unless pihole.state.id == :running
			raise Erreur, "❌ Android a besoin de Pi-hole. Lance d'abord : vagrant up pihole"
		end

		modele = MODELES.fetch(machine.name)
		unless port_ouvert?(modele.port) && relais_configure?(pihole, relais)
			raise Erreur, "❌ Pi-hole ne connaît pas encore cette machine Android. " \
				"Lance d'abord : vagrant reload pihole --provision-with ansible"
		end

		return if machine.box || File.file?(modele.fichier)

		machine.ui.info("📱 Première utilisation : construction de l'image de #{modele.titre}.")
		reussi = Vagrant::Util::Env.with_clean_env do
			system("bash", modele.script, modele.fichier)
		end
		raise Erreur, "❌ L'image Android n'a pas pu être construite." unless reussi
	end

	# Args:
	#   port: Port de Fedora.
	#
	# Returns:
	#   true si VirtualBox écoute sur ce port.
	def self.port_ouvert?(port)
		TCPSocket.new("127.0.0.1", port).close
		true
	rescue SystemCallError
		false
	end

	# Args:
	#   pihole: Machine Vagrant de Pi-hole.
	#   relais: Port à transmettre à Android.
	#
	# Returns:
	#   true si le pare-feu de Pi-hole transmet ce port.
	def self.relais_configure?(pihole, relais)
		pihole.communicate.test("sudo nft list ruleset | grep --quiet 'tcp dport #{relais} dnat'")
	end

	# Communique avec Android par ADB.
	class Communicateur < Vagrant.plugin("2", :communicator)
		# Durée maximale d'une commande ADB, en secondes.
		DELAI = 20

		# Attente avant d'afficher de l'aide, en secondes.
		PATIENCE = 120

		# Args:
		#   machine: Machine Vagrant d'Android.
		def initialize(machine)
			@machine = machine
			@adresse = MODELES.fetch(machine.name).adresse
			@serveur_lance = false
			@autorisation_demandee = false
			@aide_affichee = false
			@debut = nil
			@echecs = 0
		end

		# Returns:
		#   true si Android a fini de démarrer.
		def ready?
			@debut ||= Time.now
			lancer_serveur
			etat = etat_connexion

			case etat
			when "device"
				resultat = adb("-s", @adresse, "shell", "getprop sys.boot_completed")
				return true if resultat&.stdout.to_s.strip == "1"
			when "unauthorized"
				# Surtout ne pas se reconnecter : la demande affichée par Android ne
				# vaut que pour la connexion en cours.
				demander_autorisation
			when "offline"
				# Android peut mettre un moment à répondre, par exemple au démarrage.
				@echecs += 1
				if @echecs >= 5
					adb("disconnect", @adresse)
					@echecs = 0
				end
			when nil
				adb("connect", @adresse)
			end

			aider(etat) unless etat == "unauthorized"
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
			resultat = adb("-s", @adresse, "shell", commande)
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

		# Explique, une seule fois, comment autoriser ADB.
		def demander_autorisation
			return if @autorisation_demandee

			@machine.ui.warn(
				"👆 Dans la fenêtre d'Android : coche « Toujours autoriser », puis accepte le débogage."
			)
			@autorisation_demandee = true
		end

		# Returns:
		#   L'état de la connexion selon ADB (« device », « offline »,
		#   « unauthorized »...), ou nil si elle n'existe pas.
		def etat_connexion
			ligne = adb("devices")&.stdout.to_s.lines.find { |texte| texte.start_with?("#{@adresse}\t") }
			ligne&.split("\t", 2)&.last&.strip
		end

		# Explique, une seule fois, pourquoi l'attente se prolonge.
		#
		# Args:
		#   etat: État de la connexion selon ADB, ou nil.
		def aider(etat)
			return if @aide_affichee || Time.now - @debut < PATIENCE

			@machine.ui.warn(
				"⏳ Android n'a pas encore fini de démarrer (état d'ADB : #{etat || "non connecté"}). " \
				"Vérifie dans sa fenêtre qu'il a accès à Internet. " \
				"N'utilise pas Ctrl+C au premier démarrage : Vagrant supprimerait la machine."
			)
			@aide_affichee = true
		end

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
