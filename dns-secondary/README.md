# BIND secondaries for ISPConfig catalog zones

[`secondary.yml`](secondary.yml) configures Debian/Ubuntu secondaries with BIND 9.18+ for the catalog zones of
ISPConfig DNS servers that run the [dns-catalog server tool](https://github.com/FELDSAM-INC/ispconfig-rest-hosting/blob/main/dns-catalog/README.md). It reads each
server's catalog name and key with `ispconfig-dns-catalog export`, registers the secondaries for NOTIFY there, installs
BIND, writes the keys (root:bind 0640), the catalog zones and the `catalog-zones` block of `named.conf.options`, checks
the configuration and reloads BIND. Running it again changes nothing; it also adds new primaries or secondaries.

The same block sets `allow-transfer { none; };`: BIND serves zone transfers to anyone unless told otherwise, and a
secondary would hand out every zone of the catalog. Queries and the transfers from the primaries are not affected. When
`named.conf.options` already has an `allow-transfer` of its own, the playbook stops before changing anything; remove it
or set `ispcp_secondary_allow_transfer: []` to keep it.

Like the ISPConfig servers, the secondaries get `PermitRootLogin prohibit-password`: root logs in over SSH with a key
only (`ispconfig_ssh_permit_root_login`, see [SSH root login](../README.md#ssh-root-login)).

```sh
cd dns-secondary
cp inventory.example.yml inventory.yml     # list the ISPConfig DNS servers and the secondaries
ansible-playbook -i inventory.yml secondary.yml
```

[`site.yml`](../site.yml) runs it at the end when the inventory has hosts in `ispconfig_dns_secondaries`, with
`ispconfig_dns_primaries` as a child group of `ispconfig_dns`.

The playbook needs root (`become`) on both groups and Ansible 2.15 or newer. Variables:

| Variable | Host group | Default | Meaning |
| --- | --- | --- | --- |
| `ispcp_primary_addresses` | primaries | the host's IPv4 address | addresses the secondaries transfer from (IP addresses, not names) |
| `ispcp_secondary_addresses` | secondaries | the host's IPv4 address | addresses the primaries notify |
| `ispcp_secondary_allow_transfer` | secondaries | `[none]` | who may transfer zones from the secondary (BIND address match list, for example `[192.0.2.30, 'key "tertiary"']`); `[]` leaves it to `named.conf.options` |
| `ispcp_install_packages` | secondaries | `true` | install `bind9` |
| `ispcp_manage_service` | secondaries | `true` | enable and start `named` |

The dns-catalog guide describes the catalog zone, setting up a secondary by hand and how to check it.
