*[Read this in English](operations.md)*

# Exploitation au quotidien

## Mises à jour

Tout se met à jour seul chaque nuit vers 04:00, via `auto-update.timer` (installé par `setup.sh`) :

1. tous les paquets apt, pas seulement les correctifs de sécurité (`apt-get full-upgrade` ; les fichiers de config modifiés localement sont conservés) ;
2. les images de tous les projets Compose en cours d'exécution, donc Home Assistant et Pi-hole ;
3. un redémarrage si un paquet a changé ou si le système le demande (`/run/reboot-required`). L'interruption dure quelques minutes.

Si `unattended-upgrades` est aussi configuré, il continue de tourner en parallèle avec ses propres réglages : les deux se relaient sur le verrou d'apt, et après le passage nocturne il ne trouve en général plus rien à faire.

Home Assistant suit le tag `stable` : chaque version mensuelle est installée la nuit de sa sortie. Il **migre le schéma de la base du recorder vers l'avant au premier démarrage** et jamais en sens inverse : revenir à une version antérieure suppose d'épingler son tag à la place de `stable` dans `docker-compose.yml` et de restaurer une sauvegarde d'avant la mise à jour. Les sauvegardes automatiques quotidiennes ci-dessous servent de filet, et elles ont au plus un jour au moment de la mise à jour.

```
systemctl list-timers auto-update.timer   # prochain passage
tail -n 100 /var/log/auto-update.log      # derniers passages
systemctl is-failed auto-update           # "failed" si le dernier passage a rencontré une erreur
sudo systemctl start auto-update          # lancer maintenant
```

Le journal est écrit dans un fichier car Raspberry Pi OS garde le journal système en RAM : `journalctl -u auto-update` perd tout au redémarrage qui conclut un passage.

Pour suspendre les passages nocturnes un moment (avant un départ, par exemple) : `sudo systemctl stop auto-update.timer`, puis `start` pour les réactiver.

À la main, sans redémarrage :

```
cd ~/home-automation
docker compose pull
docker compose up -d
docker image prune -f      # récupère l'espace de l'image remplacée (~3 Go sur disque)
```

## Sauvegardes

Home Assistant réalise des sauvegardes automatiques dans `config/backups/` (visibles sous Paramètres → Système → Sauvegardes). Elles résident sur la même carte SD que le reste : elles protègent donc des erreurs de manipulation, pas de la mort de la carte.

Rapatrier une copie sur un poste de travail :

```
./scripts/pull-backup.sh                 # → ~/Backups/home-assistant
./scripts/pull-backup.sh /autre/dossier
```

À faire régulièrement : les mises à jour de HA s'installent désormais sans intervention (voir Mises à jour plus haut), et ces copies sont les seules qui survivent à la carte SD.

Pour une copie hors ligne complète de l'état, HA arrêté :

```
docker compose stop homeassistant
sqlite3 config/home-assistant_v2.db "PRAGMA wal_checkpoint(TRUNCATE);"
tar czf ~/ha-config-$(date +%F).tar.gz config/
docker compose start homeassistant
```

## Longévité de la carte SD

La base du recorder écrit en permanence, et les cartes SD s'usent sous un régime soutenu de petites écritures. Options, grossièrement par effort croissant :

- **Réduire ce qui est enregistré.** Le changement le plus efficace — l'essentiel du volume d'écriture vient de capteurs à haute fréquence dont personne ne consulte l'historique. Dans `configuration.yaml` :

  ```yaml
  recorder:
    purge_keep_days: 30
    commit_interval: 30     # 1 s par défaut ; regroupe les écritures
    exclude:
      entity_globs:
        - sensor.*_voltage
        - sensor.*_current
  ```

  Les capteurs de tension/courant des prises connectées remontent une valeur toutes les quelques secondes et dominent la base.

- **Déplacer l'ensemble sur un SSD USB.** Un Pi 4B sait démarrer sur USB ; un SSD supprime le problème d'usure et est nettement plus rapide pour la base.

- **Déporter le recorder vers une base externe** (PostgreSQL/MariaDB, éventuellement sur le VPS) via `recorder: db_url:`. Plus de pièces mobiles ; ne vaut le coup que si l'historique compte beaucoup.

Taille actuelle de la base :

```
ls -lh config/home-assistant_v2.db
```

## Vérifications de santé

```
docker compose ps
docker compose logs --tail=100 homeassistant
journalctl -t zigbee-recover -n 20        # événements de reconnexion du dongle
vcgencmd measure_temp                     # température du SoC
df -h /                                   # espace sur la carte SD
```

Les diagnostics propres à Home Assistant sont sous Paramètres → Système → Réparations et Paramètres → Système → Journaux.

## Redémarrer

```
docker compose restart homeassistant   # HA seul
sudo reboot                            # tout le Pi ; HA revient tout seul
```

Le conteneur est en `restart: unless-stopped` et le service Docker est activé au démarrage : Home Assistant redémarre donc automatiquement après une coupure de courant. Rien d'autre n'a besoin de se lancer à l'ouverture de session — contrairement à l'installation macOS, aucun LaunchAgent ni session utilisateur n'entre en jeu.

## Bluetooth : deux conditions, pas une

Le Pi possède un adaptateur Bluetooth intégré (`hci0`) que `default_config` détecte — le Mac n'en avait pas, c'est donc propre au Pi. S'il n'est pas configuré correctement, Home Assistant journalise à chaque démarrage :

```
ERROR (MainThread) [habluetooth.manager] Missing required permissions for Bluetooth
management. Automatic adapter recovery is unavailable. Add NET_ADMIN and NET_RAW
capabilities to the container
PermissionError: Missing NET_ADMIN/NET_RAW capabilities for Bluetooth management
```

Le message ne cite que les capacités, mais **les deux** conditions suivantes sont nécessaires, et chacune seule est insuffisante :

1. **`cap_add: [NET_ADMIN, NET_RAW]`** sur le conteneur (dans `docker-compose.yml`).
2. **L'adaptateur allumé côté hôte** — `hciconfig hci0` doit afficher `UP RUNNING`.

Vérifié par élimination sur cette installation :

| Capacités | `hci0` | Résultat |
|---|---|---|
| aucune | DOWN | `PermissionError` |
| `NET_ADMIN`+`NET_RAW` | DOWN | `PermissionError` |
| aucune | UP | `PermissionError` |
| `NET_ADMIN`+`NET_RAW` | UP | **propre** |

Quand l'adaptateur est éteint, la vérification des capacités échoue d'une manière qui remonte comme une erreur de permissions plutôt que comme « adaptateur indisponible » : c'est ce qui rend le diagnostic trompeur. On conclut facilement que les capacités ne fonctionnent pas, alors que l'élément manquant est la radio non alimentée.

Pour que l'adaptateur se rallume seul après un redémarrage, `/etc/bluetooth/main.conf` contient :

```
[Policy]
AutoEnable=true
```

Vérifier l'état avec `hciconfig hci0` et `systemctl is-active bluetooth`. Si l'adaptateur est bloqué logiciellement : `sudo rfkill unblock bluetooth`.

À noter qu'avec `network_mode: host`, `CAP_NET_ADMIN` permet au conteneur de reconfigurer la pile réseau de l'hôte. C'est un privilège réel ; il est accordé ici parce que le Bluetooth fonctionne avec, et que le conteneur est une image officielle de confiance. Si le Bluetooth ne doit jamais servir, retirer les deux capacités et ignorer l'adaptateur découvert dans Paramètres → Appareils et services est l'option la moins privilégiée — l'erreur est sinon inoffensive et n'affecte pas le Zigbee.

## Secrets dans `config/`

`config/` est ignoré par git et doit le rester. Ce dossier contient, en clair :

- `secrets.yaml`
- `.storage/auth` — comptes utilisateurs, jetons de rafraîchissement, jetons d'accès longue durée
- `.storage/core.config_entries` — identifiants des intégrations, dont le jeton GitHub de HACS et les jetons de notification push des applications mobiles

Si l'un de ces éléments a déjà été commité ou partagé, il faut le renouveler : le jeton HACS depuis les paramètres GitHub, et les jetons propres à HA depuis Paramètres → Personnes / votre profil → Jetons d'accès longue durée.
