# -*- mode: ruby -*-
# vi: set ft=ruby noexpandtab :
#
# Labo Pi-hole : machines VirtualBox sur un réseau isolé.
#
#	Internet --- [NAT] pihole [réseau interne] --- client (Windows LTSC)
#	                                            \-- android, capiva (facultatives)
#
# - pihole : Debian 13 configurée comme Raspberry Pi OS Lite, dimensionnée comme
#   un Pi Zero 2 W. Passerelle, DHCP, DNS.
# - client : Windows 10 LTSC, en français et en BÉPO. Tout son trafic passe par pihole.
# - android : Android-x86 9, à démarrer avec « vagrant up android ».
# - capiva : CapivaOS (Android 17), à démarrer avec « vagrant up capiva ».
#
# Hôte prévu : Fedora (voir scripts/preparer-fedora.sh).

require "yaml"
require_relative "vagrant/emojis_winrm"
require_relative "vagrant/android"

# Les adresses sont définies une seule fois : dans l'inventaire Ansible.
INVENTAIRE = YAML.load_file(File.join(__dir__, "ansible", "inventories", "labo.yml"))
VARIABLES_PIHOLE = INVENTAIRE["all"]["hosts"]["pihole"]
IP_PIHOLE = VARIABLES_PIHOLE["pihole_ip"]
MACHINES_ANDROID = VARIABLES_PIHOLE["machines_android"]

# VirtualBox est imposé : l'image Windows LTSC n'existe pas pour libvirt/KVM.
ENV["VAGRANT_DEFAULT_PROVIDER"] = "virtualbox"

# Réseau interne VirtualBox : invisible depuis l'hôte et depuis la box.
# Le DHCP de Pi-hole ne peut donc pas perturber le vrai réseau.
RESEAU_INTERNE = "labo-pihole"

# Images de base. Les variables d'environnement permettent d'en changer
# sans modifier ce fichier.
BOX_PIHOLE = ENV.fetch("LABO_BOX_PIHOLE", "bento/debian-13")
BOX_CLIENT_DEFAUT = "gusztavvargadr/windows-10-21h2-enterprise-ltsc"
BOX_CLIENT = ENV.fetch("LABO_BOX_CLIENT", BOX_CLIENT_DEFAUT)

# Port de l'hôte donnant accès à l'interface web de Pi-hole.
PORT_WEB_HOTE = 8081

# Groupe de VirtualBox où ranger les machines et leurs masters.
GROUPE_VIRTUALBOX = "/Tests/RaspberryPi/Pi-Hole"

# Range le master d'une machine dans le groupe de VirtualBox.
#
# Ne fait rien si la machine est allumée : elle utilise le disque du master, que
# VirtualBox déplace en même temps. Un échec n'est pas bloquant.
#
# Args:
#   machine: Machine Vagrant dont le master est à ranger.
def ranger_master(machine)
	return unless %i[not_created poweroff aborted].include?(machine.state.id)
	return unless machine.box

	# Vagrant note ici l'identifiant du master, une fois celui-ci créé.
	fichier = machine.box.directory.join("master_id")
	return unless fichier.file?

	master = fichier.read.chomp
	virtualbox = machine.provider.driver
	return unless virtualbox.vm_exists?(master)

	infos = virtualbox.execute_command(["showvminfo", master, "--machinereadable"])
	return if infos.include?(%(groups="#{GROUPE_VIRTUALBOX}"))

	virtualbox.execute_command(["modifyvm", master, "--groups", GROUPE_VIRTUALBOX])
	machine.ui.success("📁 Master rangé dans le groupe #{GROUPE_VIRTUALBOX}.")
rescue Vagrant::Errors::VagrantError => erreur
	machine.ui.warn("⚠️ Master non déplacé : #{erreur.message}")
end

Vagrant.configure("2") do |config|
	# Les images déjà téléchargées restent utilisables sans registre en ligne.
	config.vm.box_check_update = false

	# Range les machines dans un même groupe de VirtualBox.
	config.vm.provider "virtualbox" do |vb|
		vb.customize ["modifyvm", :id, "--groups", GROUPE_VIRTUALBOX]
	end

	# Fait de même pour leurs masters, que Vagrant ne configure pas lui-même.
	config.trigger.before :up do |declencheur|
		declencheur.name = "📁 Groupe VirtualBox"
		declencheur.ruby { |_env, machine| ranger_master(machine) }
	end
	config.trigger.after :halt do |declencheur|
		declencheur.name = "📁 Groupe VirtualBox"
		declencheur.ruby { |_env, machine| ranger_master(machine) }
	end

	# ------------------------------------------------------------------
	# 🥧 Machine Pi-hole (déclarée en premier : le DHCP doit précéder Windows)
	# ------------------------------------------------------------------
	config.vm.define "pihole", primary: true do |pihole|
		pihole.vm.box = BOX_PIHOLE
		pihole.vm.hostname = "pihole"

		# La carte n°1 (NAT, côté Internet) est ajoutée par Vagrant.
		# Carte n°2 : côté réseau local filtré. Son adresse est fixée par Ansible
		# avec NetworkManager, exactement comme sur le vrai Pi.
		pihole.vm.network "private_network",
			ip: IP_PIHOLE,
			virtualbox__intnet: RESEAU_INTERNE,
			auto_config: false

		# Interface web, accessible uniquement depuis l'hôte.
		pihole.vm.network "forwarded_port",
			guest: 80,
			host: PORT_WEB_HOTE,
			host_ip: "127.0.0.1",
			auto_correct: true

		# Pilotage des machines Android, que Pi-hole transmet à la bonne machine.
		MACHINES_ANDROID.each do |android|
			pihole.vm.network "forwarded_port",
				id: "adb-#{android["nom"]}",
				guest: android["port"],
				host: LaboAndroid::MODELES.fetch(android["nom"].to_sym).port,
				host_ip: "127.0.0.1"
		end

		# Ansible passe par SSH : le partage de dossiers est inutile.
		pihole.vm.synced_folder ".", "/vagrant", disabled: true

		pihole.vm.provider "virtualbox" do |vb|
			vb.name = "labo-pihole-serveur"
			vb.memory = 512  # Comme le Pi Zero 2 W.
			vb.cpus = 2
			vb.linked_clone = true

			# Sans ces options, une machine à deux processeurs peut démarrer
			# trop lentement pour Vagrant sur un hôte Fedora.
			vb.customize ["modifyvm", :id, "--ioapic", "on"]
			vb.customize ["modifyvm", :id, "--paravirtprovider", "kvm"]
		end

		# Seul Python est nécessaire dans la machine, comme sur le futur Pi.
		pihole.vm.provision "python", type: "shell", inline: <<~SHELL
			set -o errexit
			export DEBIAN_FRONTEND=noninteractive
			if ! command -v python3 > /dev/null; then
				echo "📦 Installation de Python..."
				apt-get update --quiet
				apt-get install --yes --quiet --no-install-recommends python3 python3-apt
			fi
			echo "🐍 Python est prêt."
		SHELL

		# Ansible s'exécute sur Fedora et pilote la machine par SSH.
		# Étape propre au labo : imiter Raspberry Pi OS Lite.
		pihole.vm.provision "raspberry-pi-os", type: "ansible" do |ansible|
			ansible.compatibility_mode = "2.0"
			ansible.playbook = "ansible/simuler-raspberry-pi-os.yml"
		end

		# Étape commune au labo et au vrai Pi : installer Pi-hole.
		pihole.vm.provision "ansible", type: "ansible" do |ansible|
			ansible.compatibility_mode = "2.0"
			ansible.playbook = "ansible/playbook.yml"
			ansible.extra_vars = VARIABLES_PIHOLE
		end
	end

	# ------------------------------------------------------------------
	# 🪟 Machine cliente Windows LTSC
	# ------------------------------------------------------------------
	config.vm.define "client" do |client|
		client.vm.box = BOX_CLIENT
		if BOX_CLIENT == BOX_CLIENT_DEFAUT
			client.vm.box_version = "2509.0.0"
			client.vm.box_server_url = "https://registry.vagrant.gusztavvargadr.me"
		end

		client.vm.guest = :windows
		client.vm.communicator = "winrm"
		client.vm.hostname = "client-ltsc"
		client.vm.boot_timeout = 1200

		# Le partage de dossiers est inutile ici.
		client.vm.synced_folder ".", "/vagrant", disabled: true

		# Carte n°2 : adresse attribuée par le DHCP de Pi-hole.
		client.vm.network "private_network",
			type: "dhcp",
			virtualbox__intnet: RESEAU_INTERNE,
			auto_config: false

		client.vm.provider "virtualbox" do |vb|
			vb.name = "labo-pihole-client"
			vb.gui = true
			vb.memory = 4096
			vb.cpus = 2
			vb.linked_clone = true
		end

		client.vm.provision "reseau",
			type: "shell",
			path: "scripts/Configurer-Client.ps1",
			args: "-Passerelle #{IP_PIHOLE}"

		# Après le réseau : le module de langue est téléchargé.
		client.vm.provision "francais",
			type: "shell",
			path: "scripts/Franciser-Client.ps1",
			reboot: true

		# Lancé à la demande :
		#	vagrant provision client --provision-with test
		client.vm.provision "test",
			type: "shell",
			run: "never",
			path: "scripts/Tester-Labo.ps1",
			args: "-Passerelle #{IP_PIHOLE}"

		client.vm.post_up_message = <<~MESSAGE
			🎉 Labo prêt !
			🥧 Pi-hole : http://127.0.0.1:#{PORT_WEB_HOTE}/admin
			🧪 Tests   : vagrant provision client --provision-with test
		MESSAGE
	end

	# ------------------------------------------------------------------
	# 📱 Machines Android (facultatives : « vagrant up android » ou « capiva »)
	# ------------------------------------------------------------------
	MACHINES_ANDROID.each do |variables|
		nom = variables["nom"]
		modele = LaboAndroid::MODELES.fetch(nom.to_sym)

		config.vm.define nom, autostart: false do |android|
			android.vm.box = modele.box
			android.vm.box_url = modele.fichier

			android.vm.guest = :android
			android.vm.communicator = "android"
			android.vm.boot_timeout = 1800

			# Ni SSH, ni partage de dossiers dans Android.
			android.vm.network "forwarded_port", id: "ssh", guest: 22, host: 2222, disabled: true
			android.vm.synced_folder ".", "/vagrant", disabled: true

			# Une seule carte, à la place de la carte NAT : Android ne choisit pas
			# de façon fiable entre deux cartes et pourrait contourner Pi-hole.
			android.vm.network "private_network",
				type: "dhcp",
				adapter: 1,
				mac: variables["mac"].delete(":"),
				virtualbox__intnet: RESEAU_INTERNE,
				auto_config: false

			android.vm.provider "virtualbox" do |vb|
				vb.name = "labo-pihole-#{nom}"
				vb.gui = true
				vb.memory = variables["memoire"]
				vb.cpus = variables["processeurs"]
				vb.linked_clone = true
				vb.check_guest_additions = false
			end

			# Construit l'image au premier lancement.
			android.trigger.before :up do |declencheur|
				declencheur.name = "📱 Préparation d'Android"
				declencheur.ruby { |_env, machine| LaboAndroid.preparer(machine, variables["port"]) }
			end

			# Garde l'écran allumé.
			android.trigger.after [:up, :reload] do |declencheur|
				declencheur.name = "📱 Réglages d'Android"
				declencheur.ruby do |_env, machine|
					machine.communicate.execute("svc power stayon true", error_check: false)
				end
			end

			android.vm.post_up_message = <<~MESSAGE
				🎉 #{modele.titre} est prêt !
				🧪 Tests            : bash scripts/tester-android.sh #{nom}
				📦 Installer un APK : adb -s #{modele.adresse} install application.apk
			MESSAGE
		end
	end
end
