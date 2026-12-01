#!/bin/bash
# dns-secondary/secondary.yml with BIND 9.18 on Ubuntu 24.04, as in production: the secondary refuses zone transfers
# (BIND serves them to anyone by default; 2026-12-01 a production secondary handed out whole zones over AXFR) and
# still answers queries, a list of the operator's replaces "none", an allow-transfer of the operator's own in
# named.conf.options stops the run before anything changes, and a second run changes nothing.
set -euo pipefail
cd "$(dirname "$0")/.."
name=ispcp-dns-secondary-test
docker rm -f $name >/dev/null 2>&1 || true
trap 'docker rm -f $name >/dev/null 2>&1 || true' EXIT
docker run -d --name $name -v "$PWD:/repo:ro" "${IMAGE:-ubuntu:24.04}" sleep infinity >/dev/null
docker exec -i $name bash -euo pipefail <<'TEST'
export DEBIAN_FRONTEND=noninteractive ANSIBLE_LOCALHOST_WARNING=False ANSIBLE_NOCOLOR=1
apt-get update -qq >/dev/null
apt-get install -y -qq --no-install-recommends bind9 bind9-dnsutils iproute2 ansible-core >/dev/null
fail() { echo "FAIL: $*" >&2; exit 1; }

# Stand-in of the primary's dns-catalog server tool: its export and the NOTIFY registration
secret=$(tsig-keygen -a hmac-sha256 ispcp-catalog.ns1.example.test | sed -n 's/.*secret "\(.*\)";/\1/p')
printf '{"catalog": "catalog.ns1.example.test.invalid", "key": {"name": "ispcp-catalog.ns1.example.test", "algorithm": "hmac-sha256", "secret": "%s"}, "notify": []}\n' "$secret" > /etc/ispcp-test-export.json
cat > /usr/local/sbin/ispconfig-dns-catalog <<'TOOL'
#!/bin/sh
case "$1" in
  export) cat /etc/ispcp-test-export.json ;;
  secondary) if grep -qx "$3" /etc/ispcp-test-notify 2>/dev/null; then echo "Already registered."; else echo "$3" >> /etc/ispcp-test-notify; echo "Added."; fi ;;
esac
TOOL
chmod 755 /usr/local/sbin/ispconfig-dns-catalog

# A zone on the secondary; its options decide who may transfer it, as for the catalog's member zones
cat > /etc/bind/db.axfr.example.test <<'ZONE'
$TTL 300
@ IN SOA ns.axfr.example.test. hostmaster.axfr.example.test. 1 3600 600 86400 300
@ IN NS ns.axfr.example.test.
ns IN A 192.0.2.53
inside IN TXT "only in the zone"
ZONE
echo 'zone "axfr.example.test" { type primary; file "/etc/bind/db.axfr.example.test"; };' >> /etc/bind/named.conf.local
# A commented-out transfer list is no setting of the operator's
sed -i 's|^options {|options {\n\t// allow-transfer { any; };|' /etc/bind/named.conf.options
[ -f /etc/bind/rndc.key ] || rndc-confgen -a >/dev/null 2>&1
mkdir -p /run/named && chown bind: /run/named
named -u bind
for _ in $(seq 1 30); do dig +short @127.0.0.1 axfr.example.test SOA | grep -q . && break; sleep 1; done
address=$(ip -4 route get 192.0.2.1 | sed -n 's/.* src \([0-9.]*\).*/\1/p')

# Records an AXFR from that address of the secondary gets
transfer() { dig +tries=1 +time=3 -b "$1" @"$1" axfr.example.test AXFR | grep -c '"only in the zone"' || true; }
play() { cd /tmp && ansible-playbook -i /repo/tests/dns-secondary/inventory /repo/dns-secondary/secondary.yml \
    -e ispcp_install_packages=false -e ispcp_manage_service=false "$@"; }

[ "$(transfer 127.0.0.1)" = 1 ] || fail "BIND alone should serve the transfer (test setup)"
echo "ok: BIND alone serves transfers to anyone"

play > /tmp/run1.log || { cat /tmp/run1.log; fail "first run"; }
[ "$(transfer 127.0.0.1)" = 0 ] && [ "$(transfer "$address")" = 0 ] || fail "the secondary still serves transfers"
grep -q $'^\tallow-transfer { none; };$' /etc/bind/named.conf.options || fail "no allow-transfer in named.conf.options"
dig +norec @"$address" axfr.example.test SOA | grep -q 'flags: qr aa' || fail "the secondary stopped answering"
# The catalog zone stays unloaded here (the stand-in primary has no zone data), its configuration is what counts
named-checkconf -p | grep -q '^zone "catalog.ns1.example.test.invalid" {' || fail "catalog zone missing"
echo "ok: the secondary refuses transfers and answers queries"

play > /tmp/run2.log || { cat /tmp/run2.log; fail "second run"; }
[ "$(grep -cE '^(primary|secondary) +: .* changed=0 ' /tmp/run2.log)" = 2 ] || { cat /tmp/run2.log; fail "a second run changed something"; }
echo "ok: a second run changes nothing"

play -e '{"ispcp_secondary_allow_transfer": ["127.0.0.1"]}' > /tmp/run3.log || { cat /tmp/run3.log; fail "own list"; }
[ "$(transfer 127.0.0.1)" = 1 ] && [ "$(transfer "$address")" = 0 ] || fail "the operator's list is not applied"
echo "ok: an operator's list replaces none"

sed -i 's|^\(\s*directory .*\)$|\1\n\tallow-transfer { any; };|' /etc/bind/named.conf.options
before=$(sha256sum /etc/bind/named.conf.options)
if play > /tmp/run4.log; then fail "a run with the operator's own allow-transfer went on"; fi
grep -q 'sets allow-transfer outside the block of this playbook' /tmp/run4.log || { cat /tmp/run4.log; fail "no explanation"; }
[ "$(sha256sum /etc/bind/named.conf.options)" = "$before" ] || fail "named.conf.options changed"
echo "ok: an allow-transfer of the operator's own stops the run before any change"

play -e '{"ispcp_secondary_allow_transfer": []}' > /tmp/run5.log || { cat /tmp/run5.log; fail "empty list"; }
[ "$(grep -c $'^\tallow-transfer {' /etc/bind/named.conf.options)" = 1 ] && [ "$(transfer "$address")" = 1 ] \
    || fail "an empty list should leave the transfers to the operator's own setting"
echo "ok: an empty list keeps the operator's own setting"

if play -e ispcp_secondary_allow_transfer=none > /tmp/run6.log; then fail "a string was accepted"; fi
grep -q 'ispcp_secondary_allow_transfer is a list' /tmp/run6.log || { cat /tmp/run6.log; fail "no explanation for a string"; }
echo "ok: a string instead of a list is refused"
TEST
