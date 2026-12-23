# 🥧 Labo Pi-hole

```
Internet ── (NAT) ── pihole 192.168.50.254 ── réseau interne ── client Windows LTSC (192.168.50.100 à 200)
                     passerelle, DHCP, DNS         ├────── android (192.168.50.50)
                                                   └────── capiva  (192.168.50.51)
```

## Préparer Fedora (une seule fois)

```bash
bash scripts/preparer-fedora.sh
```

Le script installe VirtualBox (RPM Fusion), Vagrant (HashiCorp), Ansible et les outils pour Android. Il peut être relancé sans risque.
Prévois environ 5 Go de RAM libre et 40 Go de disque.

## Utilisation

| Action | Commande |
|---|---|
| Créer le labo | `vagrant up` |
| Tester le filtrage | `vagrant provision client --provision-with test` |
| Passer Windows en français et en BÉPO | `vagrant provision client --provision-with francais` |
| Rejouer Ansible | `vagrant provision pihole --provision-with ansible` |
| Ouvrir une session sur Pi-hole | `vagrant ssh pihole` |
| Éteindre | `vagrant halt` |
| Tout supprimer | `vagrant destroy --force` |

| Accès | Identifiants |
|---|---|
| Interface web : <http://127.0.0.1:8081/admin> | mot de passe `labo-pihole` |
| Windows | `vagrant` / `vagrant` |

## Machines Android (facultatives)

| Machine | Système | Adresse | RAM | Port ADB |
|---|---|---|---|---|
| `android` | Android-x86 9.0-r2 | `192.168.50.50` | 3 Go | `15555` |
| `capiva` | CapivaOS (Android 17), expérimental | `192.168.50.51` | 4 Go | `15556` |

```bash
bash scripts/preparer-fedora.sh                      # Installe les outils
vagrant reload pihole --provision-with ansible       # Une seule fois, si le labo existait déjà
vagrant up capiva                                    # Ou : vagrant up android
bash scripts/tester-android.sh capiva                # Ou : android
```

Le premier lancement construit l'image. Elles n'ont pas d'autre accès au réseau que Pi-hole.

### CapivaOS

- **ISO** : le script utilise le plus récent `lineage-pc-combined-*.iso` du dossier Téléchargements, avec son
  fichier `.sha256`. Sinon, il le télécharge. Prévois environ 20 Go de disque libre pendant la construction.
- **Premier démarrage** : termine la configuration initiale, puis accepte le débogage en cochant « Toujours autoriser ».
- **Vagrant attend sans fin** : n'utilise pas Ctrl+C au premier démarrage, car Vagrant supprimerait la machine.
  Dans un autre terminal, lance `vagrant reload pihole --provision-with ansible`, puis redémarre Android.
- **Souris** : clique dans la fenêtre pour la capturer, et appuie sur Ctrl droit pour la libérer.
- **Écran noir** : au démarrage, choisis « CapivaOS (sans acceleration graphique) ».
- **Nouvelle version** : `vagrant destroy --force capiva`, `vagrant box remove labo/capivaos-android-17`,
  `rm ~/.cache/labo-pihole/capivaos-android-17.box`, puis `vagrant up capiva`.

### Android-x86 : écran noir

Reconstruis l'image sans accélération graphique :

```bash
vagrant destroy --force android
vagrant box remove labo/android-x86-9.0-r2
rm ~/.cache/labo-pihole/android-x86-9.0-r2.box
LABO_ANDROID_NOYAU="nomodeset" vagrant up android
```

## Changer d'image

```bash
export LABO_BOX_CLIENT="compte/autre-box-windows"
export LABO_BOX_PIHOLE="compte/autre-box-debian"
vagrant up
```

Après une mise à jour du labo, recrée la machine Pi-hole :

```bash
vagrant destroy --force pihole
vagrant up
```

## Passer au Pi Zero 2 W

1. Sur Fedora, installe Raspberry Pi Imager : `sudo dnf install rpi-imager`.
2. Écris **Raspberry Pi OS Lite (64-bit)** sur la carte SD. Dans les réglages d'Imager :
	- nom d'hôte : `pihole` ;
	- utilisateur : `ilp` ;
	- SSH : activé, avec ta clé publique.
3. Démarre le Pi, puis vérifie l'accès : `ssh ilp@pihole.local`.
4. Adapte les adresses dans `ansible/inventories/pi-zero.yml`.
5. Désactive le DHCP de la box, en gardant son accès administrateur à portée de main.
6. Lance le playbook, sans `simuler-raspberry-pi-os.yml`, réservé au labo :

```bash
cd ansible
ansible-playbook --inventory inventories/pi-zero.yml --ask-become-pass \
	--extra-vars "pihole_mot_de_passe=..." playbook.yml
```

Le playbook fixe lui-même l'adresse du Pi, puis s'y reconnecte.

## Revenir en arrière sur Fedora

```bash
sudo rm /etc/modprobe.d/labo-virtualbox.conf
sudo dnf remove VirtualBox akmod-VirtualBox vagrant
```
