# Usage Guide

For requirements and initial setup, see the [README](../README.md).

Manage a disposable local phpBB board, 3.3.x or 4.0 (master), on SQLite or another
database (see [Database](#database)). Configure local
extensions and their seed scripts in YAML. Mount extensions, change their
enabled state, seed fixtures, or purge cache independently of resetting.

The reset fills an empty board folder with the phpBB branch the config names in `board.phpbb_branch`
(see [phpBB Branch](#phpbb-branch)). The seed scripts,
`bin/seed-standard-fixtures.php`, `bin/seed-kb-fixtures.php`, `bin/seed-wiki-fixtures.php`,
`bin/seed-seenotes-fixtures.php`, `bin/seed-translationhelper-fixtures.php` and
`bin/seed-kinerity-fixtures.php`, can also be
run on their own with `bin/run-seed.php` against any installed board.

## Quick Start

Only `--reset` wipes and reinstalls the board. Running without an operation
prints help.

```bash
bin/reset-board.sh --validate
bin/reset-board.sh --reset --dry-run
bin/reset-board.sh --reset
```

The default config is `config/local.yml`, ignored by Git and not supplied in
a fresh clone. Copy `config/local.yml.example`, edit its board and checkout
paths, and remove any extension or nginx configuration you do not need.
Select another config with `--config FILE`.

## Configuration

```yaml
variables:
  TEST_BOARD: /tmp/seed-forum-board
  KB_CHECKOUT: /path/to/knowledgebase
  SFS_CHECKOUT: /path/to/sfscompanion

board:
  root: ${TEST_BOARD}
  server_name: localhost
  server_port: '8092'
  seeds:
    - bin/seed-standard-fixtures.php

extensions:
  knowledgebase:
    source: ${KB_CHECKOUT}
    seeds:
      - bin/seed-kb-fixtures.php
  sfscompanion:
    source: ${SFS_CHECKOUT}
    seeds: []
```

Variable names and extension labels are chosen in the config. Environment
variables override the configured variable defaults. `${NAME}` references
can refer to other variables. Undefined references, cycles, duplicate
keys, and unknown fields are rejected. No shell commands are evaluated.

Each checkout's `composer.json` name determines its mount under
`board.root/ext/vendor/name` and its phpBB extension name. Add extensions
as config entries; positional checkout arguments are no longer supported.

Relative board/source paths resolve from the config directory. Seed paths
resolve from this tooling repository; absolute paths also work. Each seed
is a PHP CLI script receiving the board root as its first argument. Board
seeds run first, then extension seeds in config order.

The committed example runs both standard and Knowledgebase seeds. For a
standard-only board, use `extensions: {}`. For a KB-only board, use
`board.seeds: []` and keep the Knowledgebase entry.

The committed example contains paths from the original development machine;
replace them before use. Optional `board.nginx_site` selects a local nginx config.
When configured, reset creates a missing site, enables it with a
`sites-enabled` symlink, and sets its root, hostname, and listen port
from the board settings. Existing sites keep their other directives
and listener addresses. The site path must be under `sites-available`,
with one server block per board. Omit this field to leave nginx alone.

New sites listen on localhost IPv4 and IPv6. They use the detected
PHP-FPM socket; set the `PHP_FPM_SOCKET` environment variable if multiple
PHP versions are installed. Before reloading, the script runs `nginx -t`.
It restores the previous file and enabled-link state if validation or
reload fails. An inactive nginx service is started when setup succeeds.

`server_port` sets phpBB's generated URLs and, when `nginx_site` is
configured, the site's listen port. For example, this config creates
and serves the bare board on `localhost:8093` during reset:

```yaml
board:
  root: /tmp/seed-forum-board
  server_name: localhost
  server_port: '8093'
  nginx_site: /etc/nginx/sites-available/phpbb-bare.conf
  seeds:
    - bin/seed-standard-fixtures.php
extensions: {}
```

This is an example, not an already installed site. Reset installs the board
and configures nginx when `nginx_site` is present. Without that field, configure
your web server separately.

## phpBB Branch

`board.phpbb_branch` picks the phpBB the board runs:

- `'3.3'` (the default when the key is left out): the current 3.3.x release.
  Quote it; an unquoted `3.3` is read as a number and also accepted.
- `master`: phpBB 4.0 from the `master` branch of
  [phpbb/phpbb](https://github.com/phpbb/phpbb).

```yaml
board:
  root: /tmp/seed-forum-board-40
  phpbb_branch: master
  server_port: '8095'
  seeds:
    - bin/seed-standard-fixtures.php
```

The branch matters when reset fills an empty board folder and when it checks
an existing one. For an empty folder, `3.3` downloads the release zip and
checks its SHA-256. `master` fetches the newest `master` commit with git
(a shallow fetch into `~/.cache/seed-forum/phpbb-master.git`, or under
`$XDG_CACHE_HOME`), exports its `phpBB/` folder, and installs its Composer
packages with the same commit's Composer: its `composer` wrapper script, which
downloads the Composer version phpBB pins and checks its SHA-256, or the
bundled `composer.phar` in commits from before phpBB removed it. This is the same
`composer install --no-dev` step phpBB's own release build runs. The exported
commit is written to `.seed-forum-phpbb-source` in the board folder. To pick
up a newer `master`, empty the board folder and reset again.

When the folder already holds phpBB, reset checks that its version belongs
to the configured branch (3.3.x for `3.3`, 4.x for `master`) and that it
has `vendor/` packages. Otherwise it stops before changing anything.

### Testing against an open phpBB pull request

`board.phpbb_pull_request` builds a `master` board from an open
[phpbb/phpbb](https://github.com/phpbb/phpbb) pull request instead of the
`master` branch, for testing an extension against a core change that is not
merged yet. It takes the pull request's number and only works with
`phpbb_branch: master`:

```yaml
board:
  root: /tmp/seed-forum-board-40-pr6927
  phpbb_branch: master
  phpbb_pull_request: 6927
  server_port: '8096'
  seeds:
    - bin/seed-standard-fixtures.php
```

Reset fetches the pull request's head (`refs/pull/6927/head`) the same way it
fetches `master`, and records that ref in `.seed-forum-phpbb-source`. A board
folder keeps the phpBB it was filled with, so reset refuses a folder built
from another source: a pull-request board never quietly runs plain `master`,
or the reverse. Use a separate board folder for each, and empty it to pick up
new commits on the pull request.

On a new nginx site, `master` boards route through `index.php` and 3.3
boards through `app.php`. In phpBB 4.0, `app.php` only redirects to
`index.php`. An existing site keeps its routing; delete it to have reset
write a new one.

[`config/wiki-master.yml`](../config/wiki-master.yml) is a working
example: a 4.0 board on port 8095 with the standard and wiki fixtures and
the [phpbb-ext-wiki](https://github.com/phpbbmodders/phpbb-ext-wiki)
checkout. Replace its paths before use.

## Database

`board.database` picks the database phpBB is installed into:

- `sqlite` (the default): a SQLite file in the board's `store/`.
- `mysql` (MySQL 8.4), `mariadb` (MariaDB LTS), `postgres` (PostgreSQL 16)
  or `mssql` (SQL Server 2022 Developer): a Docker container for this board
  alone.

```yaml
board:
  root: /tmp/seed-forum-board-pg
  database: postgres
  server_port: '8096'
  seeds:
    - bin/seed-standard-fixtures.php
```

Every reset starts a fresh container and removes the board's old one, so
nothing carries over. The container only listens on 127.0.0.1, on a free
port, with a random password. `bin/db-container.py` starts and stops it and
writes the connection details to `.seed-forum-database.json` in the board
folder, readable only by you. `--status` shows the container and whether it
is running. Switching a board back to `sqlite` removes its container on the
next reset; to remove one yourself:

```bash
python3 bin/db-container.py stop /tmp/seed-forum-board-pg
```

MySQL, MariaDB and PostgreSQL boards use the host's PHP, which needs the
`mysqli` or `pgsql` extension. PHP packages for Linux hosts don't include
the MSSQL driver, so for an `mssql` board every PHP command (the installer,
phpBB's CLI and the seeds) runs in an image built once from
`docker/php-drivers/Dockerfile`, through `bin/board-php.py`. Starting an
`mssql` container accepts Microsoft's SQL Server Developer licence, and
building the image accepts Microsoft's ODBC driver licence. An MSSQL board's
`config.php` has `dbhost` set to `127.0.0.1,PORT` and no `dbport`: phpBB's
`mssqlnative` driver joins host and port with `:` outside Windows, which
Microsoft's Linux driver can't read. Like the host's PHP, the image also has
`zip` and GD (PNG and JPEG), for seeds that read ZIP files or make images.

nginx and the host's PHP-FPM can't serve an `mssql` board, so such a config
may not set `board.nginx_site`. Serve it with PHP's built-in server instead,
on the board's `server_port`, until you stop it:

```bash
python3 bin/serve-board.py /tmp/seed-forum-board-mssql 8097
```

That works for any board without an nginx site. It runs four PHP workers
(set `PHP_CLI_SERVER_WORKERS` to change that): with one, a connection a
browser opens ahead of time and never uses holds the server, and the page
waits. PHP's built-in server rewrites no URLs, so on a 3.3 board with clean
URLs (`enable_mod_rewrite`, which some seeds turn on) a link like
`/knowledgebase` falls through to the board index. Turn that setting off for
such a board (`bin/board-php.py BOARD_ROOT BOARD_ROOT/bin/phpbbcli.php
config:set enable_mod_rewrite 0`) so links go through `app.php`. phpBB 4.0
routes everything through `index.php` and needs no change.

The MSSQL image sees only the board and the seed-forum checkout (read-only).
A test that needs a writable directory outside the board, such as an
extension's private backup directory, can create `BOARD_ROOT.outside` next to
the board; `bin/board-php.py` mounts it read-write at the same path when it
exists. Host PHP uses that path directly. Remove it when the test is done.

`bin/board-sql.php` runs one SQL statement through phpBB's own database
layer and prints the rows as JSON, so a test can read or change a board the
same way on every database:

```bash
python3 bin/board-php.py BOARD_ROOT bin/board-sql.php BOARD_ROOT \
  "SELECT config_value FROM phpbb_config WHERE config_name = ?" '["board_disable"]'
```

Reset installs phpBB with no extensions, then enables the configured ones
through phpBB's CLI, the way an admin would; one that can't be enabled stops
the reset with phpBB's message. phpBB 3.3's installer otherwise hides why an
extension failed and stops before its last step. An extension the installer
enables by itself, such as phpBB 3.3's `phpbb/viglink`, is purged again.
phpBB's CLI enable keeps the cached service container it built before, so
reset and `--enable` purge the cache after enabling; otherwise seeds and pages
would not find the new extensions' services.

## Importing A Real Board

Instead of installing a fresh board, `--reset` can load a real board's
MySQL or MariaDB dump (`mysqldump` output) into a disposable MariaDB container,
to test extensions and styles against real posts and members. Add
`board.import` and leave out every seed (fixtures are for fresh boards) and
`board.database` (the import has its own container).

```yaml
board:
  root: /path/to/seeded-board/real-copy
  phpbb_branch: '3.3'
  server_port: '8116'
  nginx_site: /etc/nginx/sites-available/phpbb-real-copy.conf
  import:
    sql: /path/to/forum.sql
    db_port: '33116'
    login_users: [2, 14]
```

| Key | Meaning |
| --- | --- |
| `sql` | The dump to load. It is only read; the copy lives in the container. |
| `db_port` | Required. The `127.0.0.1` port the container listens on; must differ from `server_port`. |
| `database` | Only for a dump that doesn't name its own database (`USE` / `CREATE DATABASE`). |
| `table_prefix` | Defaults to `phpbb_`. |
| `image` | Defaults to `mariadb:11.8`. |
| `container` | Defaults to `seed-forum-<board folder>-db`. |
| `login_users` | Member IDs whose password becomes `KbTest1234!`, so you can sign in as them. |

Reset then:

1. replaces the board's container, refusing to touch a container another board or tool created;
2. streams the dump into it;
3. makes the copy safe to run locally: email, Jabber and SMTP off, every extension
   of the real board disabled (their code isn't on this board), and the URL and
   cookie settings pointed at `server_name` and `server_port`;
4. writes `config.php`, then updates the database to the board's phpBB code
   with `db:migrate` (a dump newer than the code is refused);
5. mounts and enables the configured extensions, and installs configured styles,
   as for any other board.

The dump holds real members' email addresses, private messages and IP addresses,
and the container now does too. Keep the board local, and remove the container when
you are done; reset prints the command (`docker rm -f <container>`). `--status`
shows the container and whether it is running.

## Styles

Add local styles by directory name. Their parent style must already be installed
(prosilver is installed with the board). Each source folder needs the style's
own description file: `style.cfg` for phpBB 3.3, `composer.json` for phpBB 4.0
(master) boards. For example:

```yaml
styles:
  ProMinoDeux:
    source: /path/to/ProMinoDeux
    default: true
```

Use `styles: {}` when no custom styles are needed. Reset copies and installs
configured styles even with `--skip-seed`. To install or refresh them on an
existing board without resetting its data:

```bash
bin/reset-board.sh --config config/local.yml --install-styles
```

Only one entry may set `default: true`. Users using the previous board default
move to the new default; other style choices are preserved. Styles are copied,
so rerun `--install-styles` after editing the source. The command purges cache.

## Options

| Option | Behavior |
| --- | --- |
| `--config FILE` | Select YAML configuration; defaults to `config/local.yml`. |
| `--reset` | Wipe/reinstall, mount and enable selected extensions, then seed. |
| `--mount` | Add selected mounts while retaining existing managed mounts. Already mounted targets are rejected. |
| `--remount` | Replace the full managed mount set with the selected extensions. |
| `--unmount` | Remove all managed mounts, or only those selected by `--only`. |
| `--enable` | Enable selected extensions through phpBB CLI, skipping any that are already enabled. |
| `--disable` | Disable selected extensions through phpBB CLI without purging their data, skipping any that are not enabled. |
| `--seed-only` | Run seeds on an existing board, with repeat protection. |
| `--install-styles` | Copy/install configured styles and select the default without resetting data. |
| `--skip-seed` | Skip all seeds during reset. |
| `--purge-cache` | Purge phpBB cache independently or after other operations. |
| `--only LABELS` | Select comma-separated extension config labels; excludes board seeds. |
| `--dry-run` | Validate and print the selected operation without executing it. |
| `--status` | Show the board root, configured port/URL, sources, mount state, and enabled/disabled extensions. Warns about each configured extension that is not mounted, and about an unmounted copy left in its folder. |
| `--validate` | Check config, sources, package names, and seed PHP syntax. No installed board needed. |
| `--help` | Show command help. |

Supply an operation with `--dry-run`. Choose only one of reset, mount,
remount, or unmount. Enable and disable cannot be combined. `--skip-seed`
requires reset. Status and validation cannot accompany changes.

Commands run in this order: disable, unmount/remount, mount, enable,
seed, style installation, then purge cache. Reset performs its own mount and enable steps.
Disabling precedes unmounting regardless of argument order.

```bash
bin/reset-board.sh --config config/local.yml --mount --enable --only sfscompanion
bin/reset-board.sh --remount --purge-cache
bin/reset-board.sh --purge-cache
bin/reset-board.sh --disable --unmount --only sfscompanion
bin/reset-board.sh --seed-only --only knowledgebase
bin/reset-board.sh --reset --skip-seed
bin/reset-board.sh --status
```

The sfscompanion examples require that entry in your config. `--only`
uses config labels, not Composer names. With remount it replaces the
entire managed mount set with the selection. With unmount it removes
only the selection. Mounting does not enable extensions; combine with
`--enable` when needed. Disable extensions before unmounting if you plan
to continue using the board without them. Bind mounts do not survive a
restart: run `--status` first, and `--remount` when it warns that an
extension is not mounted. A dry run lists every enable and disable, since
asking phpBB which extensions are enabled may warm the board's cache.

Status reports the configured port and URL; it does not test whether a web
server is listening there. Apply nginx setting changes with `--reset`.

phpBB's cache purge clears cached data, templates, the container, and
routes, and increments the asset version. It does not empty a separate
extension cache directory or restart PHP to clear OPcache.

## Seed Protection And Mount Records

Seed attempts are recorded in `.seed-forum-seeds.json` under the board
root. A lock prevents simultaneous seed execution. Completed, failed,
or interrupted seed attempts cannot be repeated; reset starts a new
ledger. Failed seeds may leave partial data and are not rolled back.
Extensions with seeds must be enabled before using `--seed-only`, or
enabled in the same command with `--enable`.

Calling a seed script directly bypasses the ledger. Boards seeded before
the ledger existed should be reset before using `--seed-only`. The
standard and KB scripts also reject their existing fixture forums.

Mounts use bind mounts because symlinks can break phpBB asset URLs.
`.seed-forum-mounted-extensions` records managed targets under the board
root. `.seed-forum-extension-names.json` remembers label/package mappings
so selected unmounts can work after a checkout disappears. The legacy
Knowledgebase mount is also recognized. Unmounting preserves source
checkouts and board data. Failed unmounts retain remaining mount records
for retry.

## Fixtures

Standard fixtures use phpBB's forum, user, group, permission, and posting
APIs. They include two categories, three public forums, a nested project
forum, a private staff forum, two custom groups, 12 topics, and 30 replies.
Reference Library is read-only for ordinary members. Topic states include
sticky, announcement, and locked; content includes quotes, lists, links,
and code blocks.

Standard users are `forum_alex`, `forum_blair`, `forum_casey`, `forum_drew`,
and `forum_moderator`. The first four are members; the last has staff
access and moderation permissions.

Knowledgebase fixtures include public comments and private changelog forums;
four KB users; three review teams and a contributor group; 37 branching
categories under four main roots, each with a six-level path; and 265 articles,
including 216 bulk entries for pagination. Cases cover approval and revision
states, user/group authors and co-authors, redirects, cross-listing, Markdown,
BBCode, all custom-field widgets, required fields, private drafts, and
attachments with thumbnail and maintenance cases. `kb_reader` has view-only
KB access. KB seeding preserves unrelated forum permissions. PHP GD is needed
for the image fixture. See [Knowledgebase fixtures](knowledgebase-fixtures.md)
for the category paths, team permissions, browser coverage, and known defects.

`bin/seed-wiki-fixtures.php` seeds the phpBB Modders Wiki: a discussion forum, four users
(`wiki_reader`, `wiki_editor`, `wiki_uploader`, `wiki_moderator`), and 86 saved versions across articles
in every state (version histories, pending and stale edits, a never-approved article, a redirect, sticky
articles, forty bulk articles, uploaded files embedded with `[[File:name]]`, and a real discussion topic).
See [Wiki fixtures](wiki-fixtures.md).

`bin/seed-seenotes-fixtures.php` seeds phpBB Modders See Notes, after the standard fixtures: it adds a
switched-off reason to the extension's starter reasons, clears General's description, and puts the
`forum_*` members in every state the extension shows. `forum_alex` has a current reason with a quoted PM, an edited note and an older entry;
`forum_blair` has a note by a moderator who has since been deleted; `forum_casey` has only a switched-off
reason and none current, so no reason line shows but the notes keep its history; `forum_drew` has none at all. `forum_alex` and `forum_blair`
also get phpBB warnings, and user notes are added, for the extension's read-only user notes box.

`bin/seed-translationhelper-fixtures.php` sets a board up for phpBB Modders Translation Helper: it
adds a test Swedish language (`sv`, a copy of the board's English files with its own `iso.txt`) and a
small fixture extension, `seedforum/translatable` 1.0.0, made of plain files rather than a bind mount,
so Translation Helper can write its language folder without touching a source checkout. Its English
files cover quotes, HTML, a placeholder, a plural and a second file; `language/sv/common.php`
translates part of them. `bin/translationhelper-upgrade-fixture.php BOARD_ROOT` then replaces the
fixture with 1.1.0 the way many administrators upgrade (delete the folder, upload the new one): one
English string changes, one is removed, one is added, and no Swedish files come with it. Add
`--readonly-language` to leave the new `language/` folder unwritable for the web server, to see the
"could not be put back" warning. `config/translationhelper-33.yml` and `config/translationhelper-40.yml`
build these boards on phpBB 3.3 and 4.0.

`bin/seed-kinerity-fixtures.php` builds a large knowledge base in the `kinerity/knowledgebase`
extension, to test moving a board to phpBB Modders Knowledge Base: by default 2,000 categories up to
five levels deep and 50,000 articles (set `SEED_KINERITY_CATEGORIES` and `SEED_KINERITY_ARTICLES` for
other sizes; the content is the same on every run). Category descriptions use BBCode, some longer than
255 characters. Articles are approved, waiting, deleted or denied; most are in one category, about a
quarter in two to four, and a few in none or only in a category that no longer exists
(`SEED_KINERITY_LEFTOVERS=0` leaves those out: kinerity never leaves them behind itself, and its article
list stops with an error on them; that list also loads every article at once, so kinerity itself only
displays boards of a few thousand articles). Titles,
descriptions and text include BBCode, smilies, links, HTML special characters and Unicode, and some
authors are deleted members. A `KB Reviewers` group (with `forum_blair`) gets kinerity's approve
permission, `forum_drew` a Never on posting and `forum_casey` a Yes on changing authors, on top of the
roles kinerity sets up; a kinerity notification and a member's setting for it are left behind. It needs
the standard fixtures first. See [Moving from kinerity/knowledgebase](#moving-from-kinerityknowledgebase).

All fixture users use `KbTest1234!`. Installer admin credentials are
`admin` / `KbTest1234!`, intended for disposable local boards.
These credentials are public. Keep the board local; do not expose it to the internet.

## Moving from kinerity/knowledgebase

`config/kinerity-33.yml` and `config/kinerity-40.yml` build a board for testing the move from
`kinerity/knowledgebase` to `phpbbmodders/knowledgebase`, on phpBB 3.3 or 4.0. Set
`KINERITY_DATABASE` (and, for a second board beside the first, `PHPBB_ROOT`, `SERVER_PORT` and
`NGINX_SITE`) in the environment to pick another database. kinerity cannot be enabled from phpBB's
command line, because its first migration reads the current user's name, which the CLI has none of. So
the reset installs the board without it, and `config/kinerity-33-switch.yml` (or `-40-`) handles both
extensions afterwards:

```bash
bin/reset-board.sh --config config/kinerity-33.yml --reset
bin/reset-board.sh --config config/kinerity-33-switch.yml --mount --only kinerity
```

Enable `kinerity/knowledgebase` in the ACP: by hand, or with phpbb-release-tools'
`phpbb-test-board/acp_extension.py enable kinerity/knowledgebase --url http://localhost:8161`. Then seed
it, disable it, and enable phpBB Modders Knowledge Base, which imports kinerity's data:

```bash
bin/reset-board.sh --config config/kinerity-33-switch.yml --seed-only --only kinerity
bin/reset-board.sh --config config/kinerity-33-switch.yml --disable --only kinerity
bin/reset-board.sh --config config/kinerity-33-switch.yml --mount --enable --only knowledgebase
```

kinerity cannot be installed on MSSQL (its first migration inserts a sample category with a fixed id,
which MSSQL refuses for an identity column), so there is no MSSQL kinerity board.

The last command enables it through phpBB's command line. To test the ACP instead, use `--mount`
alone, then `acp_extension.py enable phpbbmodders/knowledgebase`. The Knowledge Base repository's
`tests/board/kinerity_import_check.php` then compares the import with kinerity's data. Never use a
`-switch` config with `--reset`.

## Requirements And Checks

Requires Bash, Python 3.9+ with PyYAML (`python3-yaml`), and PHP compatible
with the board (phpBB 4.0 needs PHP 8.2 or newer). Reset also uses `jq`,
plus `sqlite3` for a SQLite board or Docker for any other database (see
[Database](#database)) and for a board built from a dump; a `3.3` reset uses `curl`, `unzip` and `sha256sum`, and a
`master` reset uses `git` and `tar`. Mount/unmount and web-group permission repairs use `sudo`.
The permission setup assumes the local web group is `www-data`; `cache/`
and `store/` permissions are repaired after enable, disable, seed, and purge
commands, so folders the CLI creates there stay writable by the web server.

If the board directory is missing or empty, reset fetches the configured
branch (see [phpBB Branch](#phpbb-branch)). Existing phpBB source trees of
that branch are reused. Nonempty directories that are not phpBB trees
are rejected. Mount, remount, enable, disable, seed, and cache commands
require an installed board. Unmount requires an existing board directory.

Reset removes `config.php`, the cache, and everything under `store/` except
the `.htaccess` and `index.htm` that phpBB ships there. That includes a
SQLite database (other databases get a new container) and every extension's own folder (uploads, attachments,
wiki starter templates), so files from an earlier board never carry over;
extensions and seeds create their folders again. Reset refuses to clean
`store/` when it is a symlink, resolves outside the board, or has a mount
point inside it. Symlinks inside `store/` are removed, not followed.

```bash
python3 -m unittest discover -s tests -v
bash -n bin/reset-board.sh
bash -n bin/rebuild-board.sh
bin/reset-board.sh --validate
```

## Layout

- `bin/reset-board.sh`: public command entry point.
- `bin/seed-forum.py`: config parsing, validation, selection, and operations.
- `bin/rebuild-board.sh`: internal reset backend.
- `bin/build-install-config.py`: builds installer YAML from the template.
- `bin/db-container.py`: starts, stops and describes a board's database container.
- `bin/board-php.py`: runs PHP for a board, on the host or in the MSSQL driver image.
- `bin/board-sql.php`: runs one SQL statement through phpBB's database layer.
- `bin/serve-board.py`: serves a board without nginx, with PHP's built-in server.
- `docker/php-drivers/Dockerfile`: PHP with the MSSQL driver, for `mssql` boards.
- `bin/import-dump.py`: loads a real board's dump into a disposable container (`board.import`).
- `bin/nginx-site.py`: creates/enables or updates a board site with rollback.
- `bin/run-seed.php`: seed ledger and execution lock.
- `bin/seed-bootstrap.php`: shared phpBB bootstrap for standard fixtures and state checks.
- `bin/seed-standard-fixtures.php`: core forum fixtures, independent of KB.
- `bin/seed-kb-fixtures.php`: Knowledgebase-specific fixtures.
- `bin/seed-wiki-fixtures.php`: Wiki-specific fixtures.
- `bin/seed-seenotes-fixtures.php`: See Notes-specific fixtures.
- `bin/seed-translationhelper-fixtures.php`: Translation Helper test language and fixture extension.
- `bin/translationhelper-upgrade-fixture.php`: upgrades that fixture extension to 1.1.0 by replacing its folder.
- `bin/seed-kinerity-fixtures.php`: a large kinerity/knowledgebase knowledge base, for testing the move to phpBB Modders Knowledge Base.
- `bin/extension-state.php`: reads enabled/disabled extension state.
- `config/local.yml.example`: example runner configuration; edit its local paths.
- `config/bare.yml`: original development-board profile; edit paths and style choices before use.
- `config/wiki-master.yml`: phpBB 4.0 (master) wiki board example; edit its paths before use.
- `config/kinerity-33.yml`, `config/kinerity-40.yml`: kinerity/knowledgebase boards on phpBB 3.3 and 4.0, with `-switch` configs for the move to phpBB Modders Knowledge Base.
- `config/install.yml.example`: phpBB installer settings template.
- `config/import.yml.example`: example board built from a real board's dump; edit its paths before use.
- `config/nginx-site.conf.example`: template for new nginx board sites.
- `config/phpbb-bare.conf`: concrete localhost:8093 bare-board site example.
- `tests/test_runner.py`: command and config regression tests.
- `tests/test_nginx_site.py`: site creation, updates, and rollback checks.
