#!/bin/bash
# roles/ispconfig_server/tasks/ssh.yml on a real OpenSSH server that Ansible reaches as root over SSH: root loses
# password logins and keeps key logins (2026-12-05: 11,850 password guesses a day on a production web server), other
# accounts keep password logins, a second run changes nothing, '' restores the system's setting, and a run that would
# lock Ansible out or that another setting overrides stops.
set -euo pipefail
cd "$(dirname "$0")/.."
name=ispcp-ssh-root-login-test
docker rm -f $name >/dev/null 2>&1 || true
trap 'docker rm -f $name >/dev/null 2>&1 || true' EXIT
docker run -d --name $name -v "$PWD:/repo:ro" "${IMAGE:-ubuntu:24.04}" sleep infinity >/dev/null
docker exec -i $name bash -euo pipefail <<'TEST'
export DEBIAN_FRONTEND=noninteractive ANSIBLE_NOCOLOR=1 ANSIBLE_HOST_KEY_CHECKING=False ANSIBLE_CONFIG=/repo/ansible.cfg
apt-get update -qq >/dev/null
apt-get install -y -qq --no-install-recommends openssh-server openssh-client sshpass ansible-core >/dev/null </dev/null
fail() { echo "FAIL: $*" >&2; exit 1; }

# As the production servers: PermitRootLogin yes in sshd_config below its Include line, root with a password and a key
grep -q '^Include /etc/ssh/sshd_config.d/\*.conf' /etc/ssh/sshd_config || fail "sshd_config without the Include (test setup)"
echo 'PermitRootLogin yes' >> /etc/ssh/sshd_config
# OpenSSH 9.8+ refuses connections from a source after failed logins; this test fails logins on purpose
mkdir -p /run/sshd
if grep -q '^persourcepenalties' <<<"$(sshd -T 2>/dev/null)"; then echo 'PerSourcePenaltyExemptList 127.0.0.1' >> /etc/ssh/sshd_config; fi
echo 'root:old-root-password' | chpasswd
useradd -m customer && echo 'customer:customer-password' | chpasswd
ssh-keygen -q -t ed25519 -N '' -f /root/.ssh/id_ed25519
cp /root/.ssh/id_ed25519.pub /root/.ssh/authorized_keys
mkdir -p /run/sshd
/usr/sbin/sshd
for _ in $(seq 1 30); do ssh-keyscan -T 1 127.0.0.1 >/dev/null 2>&1 </dev/null && break; sleep 1; done
echo "ok: OpenSSH $(ssh -V 2>&1 | cut -d, -f1) running"

login() { # login USER PASSWORD: a password login, or a key login of root without a password
  if [ -n "${2:-}" ]; then
    sshpass -p "$2" ssh -n -o StrictHostKeyChecking=no -o PubkeyAuthentication=no -o PreferredAuthentications=password "$1@127.0.0.1" true 2>/dev/null
  else
    ssh -n -o StrictHostKeyChecking=no -o BatchMode=yes -i /root/.ssh/id_ed25519 "$1@127.0.0.1" true 2>/dev/null
  fi
}
play() { cd /tmp && ansible-playbook -i /repo/tests/ssh-root-login/inventory /repo/tests/ssh-root-login/play.yml "$@" </dev/null; }

login root old-root-password || fail "root password login before the run (test setup)"
echo "ok: before the run root logs in with a password"

play -l server > /tmp/run1.log || { cat /tmp/run1.log; fail "first run"; }
grep -q 'changed=2' /tmp/run1.log || { cat /tmp/run1.log; fail "the first run should write the setting and reload sshd"; }
grep -qx 'PermitRootLogin prohibit-password' /etc/ssh/sshd_config.d/10-ispconfig-ansible.conf || fail "no drop-in"
# (sshd -T to a variable: grep -q in a pipe would end sshd with SIGPIPE under pipefail)
settings=$(sshd -T); grep -qE '^permitrootlogin (without|prohibit)-password$' <<<"$settings" || fail "sshd does not use the setting"
if login root old-root-password; then fail "root still logs in with a password"; fi
login root || fail "root lost its key login"
login customer customer-password || fail "another account lost its password login"
echo "ok: root logs in with a key only, other accounts keep their passwords"

play -l server > /tmp/run2.log || { cat /tmp/run2.log; fail "second run"; }
grep -q 'server *: .* changed=0 ' /tmp/run2.log || { cat /tmp/run2.log; fail "a second run changed something"; }
echo "ok: a second run changes nothing"

# Ansible logging in as root with a password, and root without a key: the run stops before root loses that login
play -l server -e ispconfig_ssh_permit_root_login=yes > /tmp/run3.log || { cat /tmp/run3.log; fail "yes"; }
login root old-root-password || fail "yes should allow root passwords again"
mv /root/.ssh/authorized_keys /root/.ssh/authorized_keys.saved
if play -l server-by-password > /tmp/run4.log; then fail "a run that locks Ansible out went on"; fi
grep -q 'has no key' /tmp/run4.log || { cat /tmp/run4.log; fail "no explanation for the missing key"; }
login root old-root-password || fail "root lost its password login although the run stopped"
mv /root/.ssh/authorized_keys.saved /root/.ssh/authorized_keys
echo "ok: without a key of root the run stops before root loses its password login"

# A value sshd reads first decides: the run stops instead of claiming the setting
printf 'PermitRootLogin yes\n' > /etc/ssh/sshd_config.d/05-own.conf
if play -l server > /tmp/run5.log; then fail "an overridden setting was accepted"; fi
grep -q 'a value read before it decides' /tmp/run5.log || { cat /tmp/run5.log; fail "no explanation for the override"; }
rm /etc/ssh/sshd_config.d/05-own.conf
echo "ok: a setting read before the drop-in stops the run"

play -l server -e "ispconfig_ssh_permit_root_login=''" > /tmp/run6.log || { cat /tmp/run6.log; fail "empty value"; }
[ ! -e /etc/ssh/sshd_config.d/10-ispconfig-ansible.conf ] || fail "'' should remove the drop-in"
settings=$(sshd -T); grep -qx 'permitrootlogin yes' <<<"$settings" || fail "'' should restore the system's setting"
echo "ok: '' restores the system's setting"

if play -l server -e ispconfig_ssh_permit_root_login=no > /tmp/run7.log; then fail "no was accepted"; fi
grep -q 'root needs at least key logins' /tmp/run7.log || { cat /tmp/run7.log; fail "no explanation for no"; }
echo "ok: no is refused"
echo "ALL OK"
TEST
