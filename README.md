# Install ISPConfig servers with Ansible

`site.yml` installs an ISPConfig 3.3 multiserver setup on fresh Debian/Ubuntu servers. It uses the official
[ISPConfig autoinstaller](https://www.ispconfig.org/documentation/installing-ispconfig-with-the-autoinstaller/) and
adds ispconfig-rest with its server tools on the panel. The groups you put a server in decide what it becomes:

| Group | Role | The server gets |
| --- | --- | --- |
| `ispconfig_panel` | `ispconfig_panel` | ISPConfig master: the interface (port 8080) and the master database, plus ispconfig-rest (port 8090), which installs the server tools on the other servers. It hosts nothing for customers unless it is also in another group. |
| `ispconfig_web` | `ispconfig_web` | nginx (or Apache), PHP-FPM with the chosen PHP versions, including PHP 5.3 built from source, Pure-FTPd with a passive port range, jailkit for SSH users, quota |
| `ispconfig_db` | `ispconfig_db` | MariaDB for customer databases, reachable by the web servers |
| `ispconfig_dns` | `ispconfig_dns` | BIND as primary DNS, with the [catalog zone](https://github.com/FELDSAM-INC/ispconfig-rest-hosting/blob/main/dns-catalog/README.md) for secondaries |
| `ispconfig_mail` | `ispconfig_server` | Postfix, Dovecot (IMAP/POP3) and Rspamd (`ispconfig_mail_filter: amavis` for Amavis); Roundcube webmail where the server also runs a web server (`ispconfig_roundcube`) |

Exactly one server is the panel. A server may be in several groups, for example web and database; the autoinstaller
runs once with all its services.

## Requirements

- Ansible core 2.15 or newer on your machine; only the built-in modules are used.
- Fresh servers with Debian 12, Debian 13, Ubuntu 22.04, Ubuntu 24.04 or Ubuntu 26.04, reachable as root (or a user with sudo).
  Ubuntu 26.04 needs ISPConfig 3.3.2 or newer, its first stable release for it; the role keeps the autoinstaller on
  the stable channel there instead of its automatic switch to ISPConfig's develop branch.
  The autoinstaller reconfigures the whole server: do not use servers that already run something.
- Each server's FQDN (at least two dots) as its inventory name. That becomes the ISPConfig server name. For Let's
  Encrypt certificates on the interface, its DNS record must point to the server; otherwise it gets a self-signed one.
- The servers reach the panel's MariaDB (TCP 3306), and the panel reaches the servers over SSH (TCP 22).

## Quick start

```sh
cd ansible
cp hosts.example hosts                          # your servers and groups
cp group_vars/all.example.yml group_vars/all.yml
ansible-vault encrypt_string 'a-long-password' --name ispconfig_admin_password            # paste into all.yml
ansible-vault encrypt_string 'another-long-one' --name ispconfig_master_db_admin_password
ansible-playbook -i hosts site.yml --ask-vault-pass
```

An inventory in the INI format of `hosts.example`:

```ini
[ispconfig_panel]
panel.example.com ispconfig_address=10.0.0.10

[ispconfig_web]
web1.example.com ispconfig_address=10.0.0.11

[ispconfig_db]
db1.example.com ispconfig_address=10.0.0.21

[ispconfig_dns]
ns1.example.com ispconfig_address=10.0.0.31

[ispconfig_mail]
mail1.example.com ispconfig_address=10.0.0.41
```

`ispconfig_address` is the address the ISPConfig servers use for each other, for example on a private network; it
defaults to the server's default IPv4 address. The playbook runs in this order:

1. **Prepare**: checks the inventory and variables, sets the host name and lists all ISPConfig servers in
   `/etc/hosts` on each of them. ISPConfig grants the servers' database accounts on the panel by name and address,
   so the names must resolve to these addresses everywhere. A run limited with `--limit`, or one in which a server
   is unreachable, keeps the existing list and warns; run without `--limit` after adding a server or changing an
   address. The server tools step also needs every server and stops early in a limited run.
2. **Panel**: autoinstaller as a standalone master, then ispconfig-rest.
3. **Servers**: all database, web, DNS and mail servers in parallel (`ispconfig_serial: 1` installs them one by one).
   Each server joins the panel and is then visible in the ISPConfig interface.
4. **Server tools**: the panel installs the [server tools](https://github.com/FELDSAM-INC/ispconfig-rest-hosting/blob/main/server-tools/README.md) on the servers.
5. **DNS secondaries**: optional, see [DNS](#dns).

A run takes 20–60 minutes per server, mostly the autoinstaller. Running the playbook again applies changed REST releases/configuration, refreshes affected server tools and
adds new servers; an unchanged successful deployment is left in place; tags `panel`, `web`, `db`, `dns`, `tools` and `secondaries` limit a run.

## How the servers join the panel

When unattended, the autoinstaller only installs standalone servers. Joining a multiserver setup is its interactive
"expert mode". The role patches one line of the downloaded autoinstaller. The `autoinstall.ini` it generates then
goes through [`autoinstall.php`](roles/ispconfig_server/files/autoinstall.php), which sets the values a joining server
needs: `join_multiserver_setup=y`, the panel's database address and the join account, and no interface. On the panel
it sets your admin password. The role checks that the patched line exists exactly once and stops when a new
autoinstaller release has changed it. The values file holds secrets and is deleted after the run.

- The join account (`ispconfig_master_db_admin_user`, default `ispconfig_join`) is a MariaDB account on the panel with
  all privileges, created for each server's address only. ISPConfig asks for it again when you update a server
  ("MySQL master server root"), so it stays.
- The autoinstaller does not stop on errors and always exits with success. The role checks for ISPConfig's
  configuration and the final "Installation ready" message instead. On failure it shows the end of
  `/root/ispconfig-install-log/ansible.log`, without lines that mention passwords. The autoinstaller's own logs in that
  directory contain the MariaDB root password.
- ISPConfig marks every new server as a database server and the panel as a web server. The role sets the ISPConfig
  services (web and FTP, database, DNS) from the inventory groups, on every run, in the master database and in the
  server's own copy.
- MariaDB listens only where it has to; see [Private network and databases](#private-network-and-databases).
- The autoinstaller is not versioned. Set `ispconfig_autoinstaller_sha256` to install only a copy you have reviewed.

## PHP versions on web servers

`ispconfig_php_versions` lists the PHP versions for websites. 5.6 and 7.0–8.5 come from the sury repository through
the autoinstaller; versions added to the list later are installed on the next run. Each version is added to
ISPConfig (System > Additional PHP Versions). Removing a version from the list does not uninstall it.
Every packaged version gets the autoinstaller's modules (gd, mysql, imap, curl, intl, pspell, sqlite3, tidy, xsl,
zip, mbstring, soap, opcache and, where the version has them, mcrypt, recode and xmlrpc) plus **bcmath**; openssl is
built into PHP. Modules missing on an existing server are installed on the next run, which restarts only the
PHP-FPM versions that received them (the per-website services of `php-limits` restart with them).

**PHP 5.3** has no package for current systems, so the role builds PHP 5.3.29 from source into `/opt/php-5.3`
([`build-php53.sh`](roles/ispconfig_web/files/build-php53.sh), 5–15 minutes):

- PHP 5.3 needs OpenSSL 1.0. The build links its own OpenSSL 1.0.2u and libcurl 7.88.1 statically, so PHP 5.3 never
  loads the system's OpenSSL 3. All three sources are pinned by SHA-256: PHP and OpenSSL as published, and curl
  checked against its maintainer's signature.
- Extensions: mysql, mysqli, PDO MySQL (mysqlnd), gd with JPEG/PNG/FreeType, curl, openssl, mbstring, mcrypt, soap,
  zip, xsl, xmlrpc, bcmath, calendar, exif, ftp, gettext, iconv, sockets, SQLite and others. Not included: intl, imap
  and tidy (their current libraries do not fit PHP 5.3) and opcache (PHP 5.3 has none).
- PHP-FPM only: PHP 5.3 builds no CGI binary next to FPM. Choose PHP-FPM for its websites, which nginx uses anyway.
- It runs as the `php5.3-fpm` service, configured like the packaged versions: `/etc/php/5.3/{cli,fpm}/php.ini`,
  `conf.d` and `fpm/pool.d`, where ISPConfig writes the website pools. `/usr/sbin/php-fpm5.3` starts its FPM with the
  FPM php.ini, as the packaged command does, so the `php-limits` server tool (hosting extension 1.1.1) manages it like
  the other versions. `/usr/bin/php5.3` is its CLI, also in SSH jails (jailkit section `php5_3`). Extra php.ini
  settings: `ispconfig_php53_ini`.
- The build applies a local [security backport](roles/ispconfig_web/files/php-5.3.29-bailout.patch) of
  [PHP commit 712e60f](https://github.com/php/php-src/commit/712e60f9edfd03f0960fc4fc3c2c375f42b90aa2)
  for CVE-2026-109618 and CVE-2026-109619. It follows upstream's minimal mitigation for EOL PHP: allocation
  failures terminate the worker immediately, and shutdown clears request-owned executor and SAPI state.
  On memory exhaustion, PHP shutdown functions, destructors, session saving and output flushing are skipped;
  FPM replaces the worker, and the affected request may receive an upstream error (such as HTTP 502).
  The fatal diagnostic goes to stderr, so FPM pools need `catch_workers_output = yes` to capture it.
- Multipart parsing retains only the first Content-Disposition and Content-Type headers. The new
  `max_multipart_body_parts` setting defaults to `-1` (the sum of `max_input_vars` and `max_file_uploads`),
  counts empty file controls as well as form fields, and can be set through `ispconfig_php53_ini`.
  PHP 5.3 has no session upload-progress feature to disable. PHP 7's singleton-array optimization is not ported
  to PHP 5's different hash table implementation.
- PHP 5.3 has had no upstream security support since 2014, and neither has OpenSSL 1.0.2 since 2019. Offer it only to websites
  that cannot move on, and keep them isolated (PHP-FPM chroot, open_basedir).
- It is rebuilt when its sources, build script, security patch, verification script or paths change. The build
  requires the patch to apply and checks OOM/overflow behavior before replacing the installed PHP.
  A failed build leaves the working one in place. Rerun the web role (`--tags web --limit <web-host>`) to rebuild
  existing installations and restart `php5.3-fpm`; no version-list change is needed. Existing jailkit copies of
  `/opt/php-5.3/bin/php` also need refreshing through your jail update procedure.

`ispconfig_tools_php_version` (8.3) is installed on every server: ispconfig-rest and the server tools need PHP 8.3+.
It becomes the default `php` where the system's PHP is older (Debian 12).

## The panel and ispconfig-rest

ispconfig-rest is installed with its own [installer](https://github.com/FELDSAM-INC/ispconfig-rest#install-on-an-ispconfig-server-recommended).
The defaults pin **REST v1.5.0** and **hosting v1.14.0**. The API runs as the dedicated `ispconfig-rest` account,
with `ispconfig-rest-web.service` and a private PHP-FPM socket; customer websites keep their existing web server.
Installer and manager downloads for v1.5.0 are checked against their SHA-256 digests. Migration credentials are
passed in a root-only password file, removed even when installation fails. The role checks `/up` over HTTPS
with certificate verification before recording a successful deployment, including on unchanged runs. REST 1.4.2
also corrects the ownership of sockets inherited during an FPM reload; REST 1.4.4 runs extension migrations (hosting 1.3+) with
the privileged login of `/etc/mysql/debian.cnf`. API keys are not created;
mint one with `sudo ispconfig-rest key:create "WHMCS"`.

The role manages existing installations too. On the first run after this change, or when the selected release or
configuration changes, it refreshes the privileged manager, updates registered extensions, and reapplies the
installer. A legacy checkout owned by `www-data` is transferred to the dedicated account without following
symlinks or changing hard-linked/foreign-owned files. The installer preserves `APP_KEY`; API keys and application
metadata stay in the database. It regenerates `.env` from ISPConfig and the inventory, so back up any custom
settings first. A root runtime DB login must be replaced with a limited ISPConfig account before upgrading.

For an existing inventory, change old version overrides to the new pins and run:

```sh
ansible-playbook -i hosts site.yml --tags panel,tools --ask-vault-pass
```

Back up the application and ISPConfig database before this maintenance run; moving the runtime identity and
restarting the API causes a short interruption. The role refuses unknown file ownership, hard links, unsafe
installation ancestors or a changed install path so they can be resolved explicitly. Existing backup filesystem
access must be granted to the dedicated API identity; it must never execute customer code.

`ispconfig_rest_extensions` lists extensions as `NAME` or `NAME@REF` (the default is `[hosting@v1.14.0]`). Added
extensions are installed; existing ones are updated to their selected ref. Extensions omitted from the list are
preserved on their registered channel. Use REST 1.4.2+ and hosting 1.1.4+. `main`/`develop` remain available for
development; use `ispconfig_rest_reconfigure: true` for a one-off refresh of a moving branch, then unset it.
For pinned releases, `ispconfig-rest update` stays on the registered tag; select a newer tag in the inventory to upgrade.

With the hosting extension, the panel's root gets its own SSH key (`/root/.ssh/ispconfig-tools`). Its public key is authorized for root on each
server, from the panel's address only. The servers' host keys are read through Ansible's connection, so
`ispconfig-rest server-tools` works without accepting unknown host keys. The server tools are `database`, `web-logs`
and `waf` by default (`ispconfig_rest_server_tools`), plus:

- `file-manager` when `ispconfig_rest_file_manager_key` (the WHMCS public key) and `ispconfig_rest_whmcs_ip` are set;
  list every outgoing address of WHMCS, IPv4 and IPv6, comma separated: a WHMCS host with both connects over IPv6,
- `php-limits` when `ispconfig_rest_php_limits` is true (as in `group_vars/all.example.yml`); PHP versions added or
  changed later are handed to it by the next run of the web servers (`ispconfig-php-limits install-services`, which
  restarts each such PHP-FPM service once),
- `dns-catalog` on the DNS servers (`ispconfig_rest_dns_catalog`),

They are installed again when the servers, components, hosting release or file-manager settings change. This
refreshes existing database workers with the hosting 1.1.4 SQL-output fix. Manual refresh: `ispconfig-rest server-tools
update`. Run both `panel` and `tools` tags for a complete release upgrade.

## DNS

Each DNS server gets the `dns-catalog` server tool: a catalog zone of all its zones, which BIND secondaries follow by
themselves. To set up secondaries in the same run, list them and make the DNS servers their primaries:

```ini
[ispconfig_dns_primaries:children]
ispconfig_dns

[ispconfig_dns_secondaries]
ns2.example.net
```

`site.yml` then runs [`dns-secondary/secondary.yml`](dns-secondary/secondary.yml) at the end; its variables are in
[its guide](dns-secondary/README.md).

## Private network and databases

Put the servers on a private network if your provider offers one, and set `ispconfig_address` to each server's private
address. Ansible itself can keep connecting over the public address (`ansible_host`). Traffic between ISPConfig
servers is unencrypted MariaDB: the servers read the panel's master database every minute, and websites query their
databases on the database servers.

MariaDB listens where it has to (`ispconfig_mariadb_bind_address`):

| Server | MariaDB listens on |
| --- | --- |
| panel | 127.0.0.1 and `ispconfig_address`: the master database is reachable from the private network only (MariaDB before 10.11, i.e. Ubuntu 22.04, takes one address: `ispconfig_address`, local clients use the socket) |
| database servers | all addresses: the web servers over the private network, customers with remote access from outside |
| web and DNS servers | 127.0.0.1 |

When the panel's `ispconfig_address` is not a private address, the role warns: the ISPConfig firewall record opens 3306
to every address, so restrict it to the ISPConfig servers outside ISPConfig, or use a private network.

Databases of websites on another server work without manual steps:

- Every server resolves the others' FQDNs to their `ispconfig_address` (`/etc/hosts`), and ISPConfig records that
  address as each server's IP address (System > Server Config).
- When a database is created for a website on another server, in ISPConfig, through ispconfig-rest or from WHMCS,
  ISPConfig turns on remote access for the web server's address. Changes keep it.
- Websites connect to the database server by its FQDN, which resolves to its private address on the web servers. The
  WHMCS client area shows that name as the database host.
- Customers who want their own remote access add their addresses to the database in WHMCS or ISPConfig; they connect
  to the database server's public address.
- Private addresses are not offered to customers: ispconfig-rest leaves them out of the addresses it reports for DNS
  and connection details. Websites listen on `*` by default; do not assign private addresses to websites or DNS records.

### MariaDB settings of database servers

Database servers get sized MariaDB settings for customer databases in
`/etc/mysql/mariadb.conf.d/91-ispconfig-db.cnf` ([`ispconfig_db`](roles/ispconfig_db/defaults/main.yml)). Memory
follows the server's RAM: the InnoDB buffer pool takes 60 % (`ispconfig_db_buffer_pool_ratio`), the redo log a quarter
of the pool (at most 2 GB); 7.25 GB RAM gives a 4352 MB pool and a 1088 MB redo log. Further defaults: 300
connections, a 4096-table cache (the mariadb service gets `LimitNOFILE=131072` for it), utf8mb4 with `utf8mb4_unicode_ci`, the permissive SQL mode of MySQL 5.x (empty `sql_mode`, for older
applications), `READ-COMMITTED`, `innodb_flush_log_at_trx_commit = 2` (up to a second of transactions lost on an OS
crash or power loss), the performance schema, and a prepared but disabled slow query log.

- The collation applies to databases created with the server default character set; on MariaDB 11.2+ (Debian 13)
  also to utf8mb4 and utf8 databases, which would otherwise get 11.2's `uca1400` collations. ISPConfig itself has no
  collation setting; customers can change their database's default with `ALTER DATABASE ... COLLATE ...` (its user
  has all privileges on it), e.g. in phpMyAdmin under Operations.
- `skip-name-resolve` stays off (`ispconfig_db_skip_name_resolve`): customers may allow remote access by host name.
- `ispconfig_db_mariadb_settings` adds or replaces `[mysqld]` settings. mariadbd checks the file before it is
  installed, so an option the installed MariaDB does not know (e.g. MySQL's `mysql_native_password`) fails the run
  instead of MariaDB's start. Options removed from MariaDB, such as `innodb_log_files_in_group` and
  `innodb_buffer_pool_instances`, only log a warning and are not set; `innodb_data_file_path` must not be changed
  on an existing server.
- A changed file restarts MariaDB, so connections drop for a few seconds. On a database server in production, run the
  playbook at a quiet time.

## Firewall

With `ispconfig_firewall` (default `true`) the autoinstaller installs ufw, and the panel writes each server's firewall
record in ISPConfig (System > Firewall) after the servers have joined. ISPConfig's firewall plugin on the server then
denies incoming traffic except the listed ports. The ports follow the groups of the server:

| Server | TCP | UDP |
| --- | --- | --- |
| every server | SSH (`ispconfig_ssh_port`, default `ansible_port` or 22), 80 (Let's Encrypt certificate of the server name, also over IPv6; without a web server nothing listens there except during issuance and renewal) | |
| panel | `ispconfig_interface_port` (8080), `ispconfig_rest_port` (8090), 3306 (the master database, for the servers) | |
| web servers | 20, 21, `ispconfig_ftp_passive_ports`, 443 | |
| web and mail server with Roundcube | 8081 (webmail) | |
| database servers | 3306 | |
| DNS servers | 53 | 53 |
| mail servers | 25, 465, 587, 110, 995, 143, 993, 4190 | |

Add ports with `ispconfig_firewall_tcp` and `ispconfig_firewall_udp` (lists, host or group variables; `"8000:8010"`
for a range). Ports already in a record stay, so ports added in ISPConfig are kept, and a record switched off there
stays off; the role only adds the missing ones. The records are written through ispconfig-rest with a temporary
administrator key, created only when a record changes and always revoked.

ISPConfig opens a port to every address; it cannot limit a port to the private network. The panel's 3306 stays private
because MariaDB listens on `ispconfig_address` only (see above), which must then be a private address. The first record
of a server resets ufw, so rules added outside ISPConfig are lost; put them in `ispconfig_firewall_tcp`/`_udp`.

`ispconfig_firewall: false` leaves out ufw, ISPConfig's firewall management and the record.

## SSH root login

Every server, the DNS secondaries too, gets `PermitRootLogin prohibit-password` in
`/etc/ssh/sshd_config.d/10-ispconfig-ansible.conf`: root logs in with a key only, so password guessing on root ends
(a production web server saw over 11,000 attempts a day). Ansible and the panel's server tools log in as root with
keys; other accounts, such as the customers' SSH and SFTP users, keep their password logins. sshd takes the first value
it reads, and Debian and Ubuntu include `sshd_config.d` at the top of `sshd_config`, so the file decides over a
`PermitRootLogin` further down; the run checks the effective setting with `sshd -T` and reloads sshd when the file
changes.

The run stops before changing anything when Ansible logs in as root and `/root/.ssh/authorized_keys` has no key (it
would lock itself out), and after writing the file when a value read before it decides (above the `Include` line, or
in a file of `sshd_config.d` that sorts first). `ispconfig_ssh_permit_root_login: "yes"` allows root passwords again,
`''` removes the file and leaves the system's setting.

## Variables

Set them in `group_vars/all.yml`, or per group or host. They are listed with their defaults in
[`ispconfig_server`](roles/ispconfig_server/defaults/main.yml), [`ispconfig_web`](roles/ispconfig_web/defaults/main.yml),
[`ispconfig_db`](roles/ispconfig_db/defaults/main.yml) and [`ispconfig_panel`](roles/ispconfig_panel/defaults/main.yml).

| Variable | Default | Meaning |
| --- | --- | --- |
| `ispconfig_admin_password` | (required) | ISPConfig `admin` login of the panel, 8+ characters |
| `ispconfig_master_db_admin_password` | (required with servers besides the panel) | password of the join account, 16+ characters |
| `ispconfig_address` | default IPv4 address | address the ISPConfig servers use for each other (per host) |
| `ispconfig_hostname` | inventory name | FQDN and ISPConfig server name |
| `ispconfig_php_versions` | 5.3, 5.6, 7.0–8.5 | PHP versions of web servers |
| `ispconfig_ftp_passive_ports` | `40110-40210` | Pure-FTPd passive port range |
| `ispconfig_webserver` | `nginx` | `nginx` or `apache` |
| `ispconfig_jailkit`, `ispconfig_quota` | `true` | jailkit and file system quota on web servers |
| `ispconfig_firewall` | `true` | ufw managed by ISPConfig |
| `ispconfig_ssh_port` | `ansible_port` or 22 | SSH port kept open in the firewall record |
| `ispconfig_firewall_tcp`, `ispconfig_firewall_udp` | `[]` | further ports of the server's firewall record |
| `ispconfig_ssl_cert` | `{}` | self-signed certificate fields: `country`, `state`, `locality`, `organisation`, `organisation_unit`, `email` |
| `ispconfig_autoinstaller_args` | `[]` | further autoinstaller options, e.g. `--monit`, `--unattended-upgrades=autoclean`, `--ssh-harden` |
| `ispconfig_autoinstaller_sha256` | empty | pin the autoinstaller download |
| `ispconfig_channel` | `stable` | ISPConfig `stable` or `dev` |
| `ispconfig_mail_filter` | `rspamd` | spam filter of the mail servers: `rspamd` or `amavis` |
| `ispconfig_roundcube` | `true` | Roundcube webmail on mail servers that also run a web server |
| `ispconfig_set_hostname`, `ispconfig_manage_hosts_file` | `true` | set the host name, manage `/etc/hosts` |
| `ispconfig_ssh_permit_root_login` | `prohibit-password` | root over SSH with a key only; `"yes"` also with a password, `''` the system's setting |
| `ispconfig_rest_install` | `true` | ispconfig-rest and the server tools on the panel |
| `ispconfig_rest_version` | `v1.5.0` | managed REST release (1.4.2+), or main/develop |
| `ispconfig_rest_user` | `ispconfig-rest` | dedicated API web/FPM and checkout account |
| `ispconfig_rest_dir` | `/opt/ispconfig-rest` | installation path; must match an existing deployment |
| `ispconfig_rest_reconfigure` | `false` | one-off installer and worker refresh, including moving branches |
| `ispconfig_rest_port` | `8090` | HTTPS port of ispconfig-rest |
| `ispconfig_rest_extensions` | `[hosting@v1.14.0]` | extensions of ispconfig-rest, `NAME` or `NAME@REF` |

## After ISPConfig updates

- Updating a server that joined the panel asks for the "MySQL master server root" account: the join account and
  its password.
- If an update reconfigures services, it also rewrites `/etc/jailkit/jk_init.ini`. Run the playbook again to restore
  the PHP 5.3 jail section. If the update detects services and proposes to change them, keep the ones you have.

## Migrate old websites into WHMCS-created accounts

After manually changing the WHMCS product and running **Create**, use
the hosting extension's [migration server tool](https://github.com/FELDSAM-INC/ispconfig-rest-hosting/tree/main/site-migration)
to provision the site's domain and databases under that existing ISPConfig client and copy files and SQL.
Use hosting v1.2.6+ for automatic quotas and staging space checked before any write, a movable state_dir, `--php VERSION`, older source
schemas and local destination access; update with `sudo ispconfig-rest extension:update hosting --tag v1.2.6`.
Install it from the REST panel with `sudo ispconfig-rest server-tools install --components migration --server 4`
(replace `4` with the destination web server ID). After its one-time connection setup, run
`ispcp-migrate example.com 123` on that web server; `123` is the new ISPConfig client ID.

## Tests

```sh
php tests/autoinstall-values.php   # the autoinstaller values hook (files/autoinstall.php)
bash tests/rest-deployment.sh      # disposable container: install, legacy identity migration, repeat and failure cleanup
bash tests/php53-security.sh       # build patched CLI/FPM, then check OOM, multipart parsing and worker reuse
bash tests/mariadb-config.sh       # database server MariaDB settings on every supported system's MariaDB
bash tests/hosts-file.sh           # /etc/hosts server list: full runs, --limit and failed servers keep every server
bash tests/ssh-root-login.sh       # root over SSH with a key only, through Ansible's own SSH login (IMAGE=debian:13)
bash tests/e2e/run.sh              # panel, web, database and DNS servers in systemd containers (Docker)
```

The end-to-end test runs the real autoinstaller, so it takes long and downloads a lot. It installs a panel and three
servers joining it, builds PHP 5.3, and checks:

- the service flags and PHP versions in ISPConfig,
- PHP 5.3 and a sury PHP version serving through PHP-FPM,
- where MariaDB listens, and a database on the database server used by a website on the web server,
- ispconfig-rest, the server tools and the catalog zone,
- certificates through DNS challenges with the clients of [ispconfig-acme-dns](https://github.com/FELDSAM-INC/ispconfig-acme-dns)
  (cloned for the test; `ACME_DNS_DIR` uses a local checkout),
- that a second run changes nothing.

`KEEP=1` keeps the containers, `REUSE=1` runs again on kept ones, `BASE=debian:12` tests another system. The test
installs ispconfig-rest from its `develop` branch (`tests/e2e/vars.yml`).

## License

BSD-3-Clause
