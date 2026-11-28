#!/usr/bin/env bash
# Nightly maintenance: upgrade every apt package (not only security updates),
# refresh the images of every running Compose project, then reboot if anything
# below the containers changed. Installed as /usr/local/sbin/auto-update and
# run by auto-update.timer. Optional settings: /etc/default/auto-update.
set -uo pipefail
export DEBIAN_FRONTEND=noninteractive

# Raspberry Pi OS keeps the journal in RAM only, so a run that ends in a reboot
# would leave no trace without this file.
exec > >(tee -a /var/log/auto-update.log) 2>&1
echo "=== $(date -Is) auto-update start"

SKIP_PROJECTS=""
# shellcheck disable=SC1091
[ -r /etc/default/auto-update ] && . /etc/default/auto-update

failed=0
apt_opts=(-q -y -o DPkg::Lock::Timeout=1800
  -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)

packages() { dpkg-query -W -f='${Package} ${Version}\n' | sha256sum; }

before="$(packages)"
apt-get "${apt_opts[@]}" update || failed=1
apt-get "${apt_opts[@]}" full-upgrade || failed=1
apt-get "${apt_opts[@]}" autoremove --purge || failed=1
after="$(packages)"

# Projects are discovered from the running containers' labels, so an app added
# to the host later is picked up without touching this script.
while IFS=$'\t' read -r name dir files; do
  [ -n "$dir" ] || continue
  case " $SKIP_PROJECTS " in
    *" $name "*) echo "Compose project: $dir (in SKIP_PROJECTS)"; continue ;;
  esac
  args=(--project-directory "$dir")
  IFS=, read -ra cfgs <<< "$files"
  for f in "${cfgs[@]}"; do args+=(-f "$f"); done
  echo "Compose project: $dir"
  if ! { docker compose "${args[@]}" pull --quiet --ignore-buildable \
      && docker compose "${args[@]}" up -d; }; then
    echo "Compose update failed: $dir"
    failed=1
  fi
done < <(docker ps --format '{{.Label "com.docker.compose.project"}}	{{.Label "com.docker.compose.project.working_dir"}}	{{.Label "com.docker.compose.project.config_files"}}' | sort -u)

docker image prune -f > /dev/null || true

reason=""
[ "$before" != "$after" ] && reason="packages changed"
[ -e /run/reboot-required ] && reason="${reason:+$reason, }reboot-required flag"

[ "$failed" -eq 0 ] || echo "Finished with errors, see above"
echo "=== $(date -Is) auto-update end${reason:+, rebooting: $reason}"
if [ -n "$reason" ]; then
  echo "Rebooting: $reason"
  systemctl reboot
fi
exit "$failed"
