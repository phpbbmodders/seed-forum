#!/usr/bin/env bash
#
# Rebuilds a disposable local phpBB board (3.3.x or 4.0 master) on SQLite or,
# with DB_ENGINE set, a fresh database container (see bin/db-container.py), or,
# with SEED_FORUM_IMPORT set, from a real board's MySQL/MariaDB dump loaded into
# a disposable container (bin/import-dump.py), with optional extensions
# enabled. Removes the board configuration, cache, and
# store/ contents (database and extension data; phpBB's .htaccess and index.htm
# stay). Positional arguments are extension checkout directories validated
# by the public runner. Prints install progress; any failing command stops the
# reset. Fixture seeding runs separately in the public runner after this succeeds.
#
# Internal reset backend. Use reset-board.sh --reset --config FILE.
# Configuration supplied by the public runner:
#   PHPBB_ROOT   phpBB source tree to install into; if missing or empty,
#                PHPBB_BRANCH's source is fetched into it first
#   PHPBB_BRANCH 3.3 downloads the current 3.3.x release zip (SHA-256 checked);
#                master exports phpBB's master branch from GitHub with git and
#                installs its Composer packages the way phpBB's release build does
#   PHPBB_PULL_REQUEST optional phpbb/phpbb pull request number (master only);
#                exports that pull request's head instead of the master branch.
#                An existing tree must come from the same source.
#   SERVER_NAME  hostname the installer records for generated URLs
#   SERVER_PORT  port the installer records for generated URLs
#   NGINX_SITE   nginx sites-available path; when enabled, create/update its
#                root, host and port, enable it, validate and reload nginx
#   PHP_FPM_SOCKET optional new-site socket override, otherwise auto-detected
#   DB_ENGINE    sqlite (default), mysql, mariadb, postgres or mssql; any but
#                sqlite starts a new database container and drops the old one
#   SEED_FORUM_IMPORT optional JSON of board.import settings; replaces the
#                installer with bin/import-dump.py (DB_ENGINE stays sqlite)

set -Eeuo pipefail

if [ "${SEED_FORUM_CONFIGURED:-0}" != 1 ]; then
	echo "Use bin/reset-board.sh --reset --config FILE." >&2
	exit 1
fi

: "${PHPBB_ROOT:?}" "${PHPBB_BRANCH:?}" "${SERVER_NAME:?}" "${SERVER_PORT:?}" "${NGINX_SITE:?}"
DB_ENGINE="${DB_ENGINE:-sqlite}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# PHP for this board: the host's, or a container's for MSSQL (bin/board-php.py).
board_php() {
	python3 "$SCRIPT_DIR/board-php.py" "$PHPBB_ROOT" "$@"
}

MANAGED_EXTS_FILE="$PHPBB_ROOT/.seed-forum-mounted-extensions"
# Remove tracked mounts and the legacy KB mount before replacing the mount set.
unmount_extensions() {
	if [ -f "$MANAGED_EXTS_FILE" ]; then
		while IFS= read -r ext_target; do
			if [ -n "$ext_target" ] && mountpoint -q "$ext_target" 2>/dev/null; then
				sudo umount "$ext_target"
			fi
		done < "$MANAGED_EXTS_FILE"
	fi

	# Also handle mounts created by the original single-extension script.
	local legacy_kb_target="$PHPBB_ROOT/ext/phpbbmodders/knowledgebase"
	if mountpoint -q "$legacy_kb_target" 2>/dev/null; then
		sudo umount "$legacy_kb_target"
	fi
}

# Fresh machine or wiped folder: fetch the current phpBB 3.3.x release
# (as reported by phpBB's own version feed) and unpack it into PHPBB_ROOT.
download_release_33() {
	echo "==> $PHPBB_ROOT is missing or empty; downloading the current phpBB 3.3.x release"
	phpbb_version="$(curl -fsSL --max-time 30 https://version.phpbb.com/phpbb/versions.json | jq -r '.stable["3.3"].current')"
	if ! [[ "$phpbb_version" =~ ^3\.3\.[0-9]+$ ]]; then
		echo "Couldn't read the current 3.3.x version from version.phpbb.com (got '$phpbb_version')." >&2
		exit 1
	fi
	release_url="https://download.phpbb.com/pub/release/3.3/$phpbb_version/phpBB-$phpbb_version.zip"
	DOWNLOAD_DIR="$(mktemp -d)"
	trap 'rm -rf "$DOWNLOAD_DIR"' EXIT
	curl -fsSL --max-time 300 -o "$DOWNLOAD_DIR/phpBB-$phpbb_version.zip" "$release_url"
	curl -fsSL --max-time 30 -o "$DOWNLOAD_DIR/phpBB-$phpbb_version.zip.sha256" "$release_url.sha256"
	(cd "$DOWNLOAD_DIR" && sha256sum -c --quiet "phpBB-$phpbb_version.zip.sha256")
	# The zip holds a single top-level phpBB3/ folder; move its contents
	# (dotfiles included) into PHPBB_ROOT.
	unzip -q "$DOWNLOAD_DIR/phpBB-$phpbb_version.zip" -d "$DOWNLOAD_DIR"
	mkdir -p "$PHPBB_ROOT"
	(shopt -s dotglob && mv "$DOWNLOAD_DIR/phpBB3/"* "$PHPBB_ROOT/")
	rm -rf "$DOWNLOAD_DIR"
	trap - EXIT
	echo "==> Extracted phpBB $phpbb_version into $PHPBB_ROOT"
}

# Fresh machine or wiped folder: export phpBB's master branch (4.0) into
# PHPBB_ROOT. Mirrors the "export" target of phpBB's build/build.xml: the
# phpBB/ folder from git archive, then the same commit's Composer installs
# the locked non-dev packages: the composer wrapper script (which downloads
# a pinned Composer and checks its SHA-256) since phpBB removed the bundled
# composer.phar in December 2026, composer.phar in older commits. Git checks every object against its
# hash; the exported commit is recorded in .seed-forum-phpbb-source.
PHPBB_GIT_URL="https://github.com/phpbb/phpbb.git"
PHPBB_PULL_REQUEST="${PHPBB_PULL_REQUEST:-}"
if [ -n "$PHPBB_PULL_REQUEST" ]; then
	if ! [[ "$PHPBB_PULL_REQUEST" =~ ^[1-9][0-9]*$ ]]; then
		echo "PHPBB_PULL_REQUEST must be a pull request number, not '$PHPBB_PULL_REQUEST'." >&2
		exit 1
	fi
	if [ "$PHPBB_BRANCH" != master ]; then
		echo "PHPBB_PULL_REQUEST needs PHPBB_BRANCH master." >&2
		exit 1
	fi
	PHPBB_GIT_REF="refs/pull/$PHPBB_PULL_REQUEST/head"
else
	PHPBB_GIT_REF="master"
fi
export_master() {
	local cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/seed-forum/phpbb-master.git"
	echo "==> $PHPBB_ROOT is missing or empty; exporting phpBB $PHPBB_GIT_REF from $PHPBB_GIT_URL"
	if [ ! -d "$cache_dir" ]; then
		mkdir -p "$(dirname "$cache_dir")"
		git init -q --bare "$cache_dir"
	fi
	# A shallow fetch is enough for git archive and keeps the cache small.
	git -C "$cache_dir" fetch -q --depth 1 "$PHPBB_GIT_URL" "$PHPBB_GIT_REF"
	local commit
	commit="$(git -C "$cache_dir" rev-parse FETCH_HEAD)"
	BUILD_DIR="$(mktemp -d)"
	trap 'rm -rf "$BUILD_DIR"' EXIT
	local composer=composer.phar
	if git -C "$cache_dir" cat-file -e "$commit:composer" 2> /dev/null; then
		composer=composer
	fi
	git -C "$cache_dir" archive "$commit" phpBB "$composer" | tar -xf - -C "$BUILD_DIR"
	echo "==> Installing Composer packages for phpBB $PHPBB_GIT_REF $commit"
	(cd "$BUILD_DIR/phpBB" && php "../$composer" install --no-dev --optimize-autoloader --ignore-platform-reqs --no-interaction --no-progress)
	mkdir -p "$PHPBB_ROOT"
	(shopt -s dotglob && mv "$BUILD_DIR/phpBB/"* "$PHPBB_ROOT/")
	rm -rf "$BUILD_DIR"
	trap - EXIT
	printf '%s %s %s\n' "$PHPBB_GIT_URL" "$commit" "$PHPBB_GIT_REF" > "$PHPBB_ROOT/.seed-forum-phpbb-source"
	echo "==> Exported phpBB $PHPBB_GIT_REF $commit into $PHPBB_ROOT"
}

# Only runs when PHPBB_ROOT is missing or completely empty, so an existing
# board's files are never touched.
if [ ! -d "$PHPBB_ROOT" ] || [ -z "$(ls -A "$PHPBB_ROOT")" ]; then
	case "$PHPBB_BRANCH" in
		3.3) download_release_33 ;;
		master) export_master ;;
		*) echo "Unsupported PHPBB_BRANCH '$PHPBB_BRANCH' (expected 3.3 or master)." >&2; exit 1 ;;
	esac
fi

if [ -d "$PHPBB_ROOT/install.disabled" ] && [ ! -d "$PHPBB_ROOT/install" ]; then
	echo "==> Restoring install/ (was renamed aside after the last run)"
	mv "$PHPBB_ROOT/install.disabled" "$PHPBB_ROOT/install"
fi

if [ ! -d "$PHPBB_ROOT/install" ]; then
	echo "PHPBB_ROOT ($PHPBB_ROOT) doesn't look like a phpBB source tree (no install/ dir)." >&2
	exit 1
fi

# An existing tree must match the configured branch: installing 3.3 files
# with a master config (or the reverse) would give a board nobody asked for.
tree_version="$(sed -n "s/^@define('PHPBB_VERSION', '\\([^']*\\)');/\\1/p" "$PHPBB_ROOT/includes/constants.php" 2>/dev/null || true)"
case "$PHPBB_BRANCH" in
	3.3) expected_version='^3\.3\.' ;;
	master) expected_version='^4\.' ;;
esac
if ! [[ "$tree_version" =~ $expected_version ]]; then
	echo "PHPBB_ROOT ($PHPBB_ROOT) holds phpBB '${tree_version:-unknown}', not the configured phpbb_branch $PHPBB_BRANCH." >&2
	echo "Set board.phpbb_branch to match it, or empty the board folder to fetch $PHPBB_BRANCH." >&2
	exit 1
fi
# A master tree records the ref it was exported from (trees from before that
# record it came from master). Refuse a tree from another source, so a board
# meant to test a pull request never runs plain master, or the reverse.
if [ "$PHPBB_BRANCH" = master ] && [ -f "$PHPBB_ROOT/.seed-forum-phpbb-source" ]; then
	read -r _ _ tree_ref < "$PHPBB_ROOT/.seed-forum-phpbb-source" || true
	tree_ref="${tree_ref:-master}"
	if [ "$tree_ref" != "$PHPBB_GIT_REF" ]; then
		echo "PHPBB_ROOT ($PHPBB_ROOT) holds phpBB from $tree_ref, not the configured $PHPBB_GIT_REF." >&2
		echo "Empty the board folder to fetch $PHPBB_GIT_REF." >&2
		exit 1
	fi
elif [ -n "$PHPBB_PULL_REQUEST" ]; then
	echo "PHPBB_ROOT ($PHPBB_ROOT) has no record of its phpBB source, so it can't be confirmed as $PHPBB_GIT_REF." >&2
	echo "Empty the board folder to fetch $PHPBB_GIT_REF." >&2
	exit 1
fi
if [ ! -f "$PHPBB_ROOT/vendor/autoload.php" ]; then
	echo "PHPBB_ROOT ($PHPBB_ROOT) has no vendor/ packages; run Composer there or empty the folder." >&2
	exit 1
fi

INPUT_EXT_SOURCES=("$@")

declare -A EXT_NAME_SOURCES=()
EXT_SOURCES=()
EXT_NAMES=()
for ext_src in "${INPUT_EXT_SOURCES[@]}"; do
	if [ ! -d "$ext_src" ]; then
		echo "Extension source ($ext_src) does not exist or is not a directory." >&2
		exit 1
	fi
	if [ ! -f "$ext_src/composer.json" ]; then
		echo "Extension source ($ext_src) is missing composer.json." >&2
		exit 1
	fi
	ext_name="$(jq -r '.name // empty' "$ext_src/composer.json")"
	if ! [[ "$ext_name" =~ ^[a-z0-9_.-]+/[a-z0-9_.-]+$ ]]; then
		echo "Extension source ($ext_src) has an invalid composer package name ('$ext_name')." >&2
		exit 1
	fi
	if [ -n "${EXT_NAME_SOURCES[$ext_name]:-}" ]; then
		if [ "${EXT_NAME_SOURCES[$ext_name]}" = "$ext_src" ]; then
			continue
		fi
		echo "Extension '$ext_name' was provided more than once:" >&2
		echo "  ${EXT_NAME_SOURCES[$ext_name]}" >&2
		echo "  $ext_src" >&2
		exit 1
	fi
	EXT_NAME_SOURCES[$ext_name]="$ext_src"
	EXT_SOURCES+=("$ext_src")
	EXT_NAMES+=("$ext_name")
done

echo "==> Wiping previous install state under $PHPBB_ROOT"
# Web requests can leave cache files owned by www-data.
sudo rm -f "$PHPBB_ROOT/config.php"
# Everything under store/ except phpBB's own .htaccess and index.htm: the
# database, install_config.php and extension data from earlier boards.
sudo bash "$SCRIPT_DIR/clean-store.sh" "$PHPBB_ROOT"
sudo find "$PHPBB_ROOT/cache" -mindepth 1 ! -name '.htaccess' ! -name 'index.htm' -exec rm -rf {} +
sudo chown -R "$(id -u):$(id -g)" "$PHPBB_ROOT/cache" "$PHPBB_ROOT/store"

# A fresh database container replaces the old one; a SQLite board drops any
# container left from an earlier configuration.
if [ "$DB_ENGINE" = sqlite ]; then
	python3 "$SCRIPT_DIR/db-container.py" stop "$PHPBB_ROOT"
else
	python3 "$SCRIPT_DIR/db-container.py" start "$PHPBB_ROOT" "$DB_ENGINE"
fi

# Bind-mount the configured extension checkouts into ext/. A bind mount, not a
# symlink. phpBB resolves the extension's install
# path with realpath() when it builds asset URLs (INCLUDECSS, etc.) -
# realpath() follows a symlink straight through to the source checkout, which
# sits outside PHPBB_ROOT, so the "relative" URL it computes ends up
# being the raw filesystem path instead (a 404, and everything the
# extension styles goes unstyled). A bind mount is the same directory
# reachable at two paths, not a symlink, so realpath() resolves it as
# living under PHPBB_ROOT like any other extension.
mount_extensions() {
	echo "==> Mounting extensions"
	: > "$MANAGED_EXTS_FILE"
	for i in "${!EXT_SOURCES[@]}"; do
		ext_src="${EXT_SOURCES[$i]}"
		ext_name="${EXT_NAMES[$i]}"
		ext_target="$PHPBB_ROOT/ext/$ext_name"
		mkdir -p "$(dirname "$ext_target")"
		if [ -L "$ext_target" ]; then
			rm -f "$ext_target"
		fi
		if mountpoint -q "$ext_target" 2>/dev/null; then
			sudo umount "$ext_target"
		fi
		mkdir -p "$ext_target"
		echo "    $ext_name <= $ext_src"
		sudo mount --bind "$ext_src" "$ext_target"
		printf '%s\n' "$ext_target" >> "$MANAGED_EXTS_FILE"
	done
}

unmount_extensions

if [ -n "${SEED_FORUM_IMPORT:-}" ]; then
	mount_extensions
	# An imported board is already installed, so install/ is set aside first:
	# nobody should be able to run the installer over the imported data.
	echo "==> Disabling install/ before importing"
	mv "$PHPBB_ROOT/install" "$PHPBB_ROOT/install.disabled"
	python3 "$SCRIPT_DIR/import-dump.py"
else
	echo "==> Generating install config"
	# Inside the board, not /tmp, so the installer can read it when PHP runs in a
	# container (MSSQL); it holds the database password, so only the owner may read it.
	INSTALL_YML="$PHPBB_ROOT/store/.seed-forum-install.yml"
	trap 'rm -f "$INSTALL_YML"' EXIT
	# No extensions here: they are mounted and enabled through phpBB's CLI after
	# the install, below. The 3.3 installer hides why an extension failed to
	# enable, then stops before its last step with exit 0, leaving
	# store/install_config.php behind. An empty list makes the installer enable
	# every extension it finds in ext/ (phpBB 3.3 ships phpbb/viglink); those are
	# purged again below. The configured checkouts are not mounted yet, so the
	# installer never sees them: its container has no config['version'], and an
	# is_enableable() that compares it would stop the install.
	(umask 077 && PHPBB_ROOT="$PHPBB_ROOT" SERVER_NAME="$SERVER_NAME" SERVER_PORT="$SERVER_PORT" \
		python3 "$SCRIPT_DIR/build-install-config.py" > "$INSTALL_YML")

	echo "==> Running the phpBB CLI installer"
	# -v prints the installer's log lines; without it a failed extension enable
	# ("could not be enabled") is silent and the install stops part-way with exit 0.
	(cd "$PHPBB_ROOT" && board_php install/phpbbcli.php install "$INSTALL_YML" -n -v)
	rm -f "$INSTALL_YML"
	trap - EXIT

	# A fresh install always resets assets_version back to a low number
	# (currently 2), which a browser from an earlier session/board on this
	# same origin may already have cached CSS/JS under - it'd keep serving
	# that stale response since the cache key (URL + query string) matches.
	# A timestamp is guaranteed higher than anything previously cached.
	(cd "$PHPBB_ROOT" && board_php bin/phpbbcli.php config:set assets_version "$(date +%s)" --no-interaction)

	if [ -f "$PHPBB_ROOT/store/install_config.php" ]; then
		echo "The phpBB installer stopped before finishing (store/install_config.php is still there)." >&2
		exit 1
	fi

	# Reset extensions the installer enabled, then enable only the configured ones.
	state="$(cd "$PHPBB_ROOT" && board_php "$SCRIPT_DIR/extension-state.php" "$PHPBB_ROOT")"
	# Read the list before calling PHP. The SQL Server wrapper uses docker run -i
	# and can consume the remaining names if the loop feeds them through stdin.
	mapfile -t installer_enabled < <(jq -r '.enabled[]' <<< "$state")
	for ext_name in "${installer_enabled[@]}"; do
		if [ -n "$ext_name" ]; then
			echo "==> Removing installer-enabled extension $ext_name"
			(cd "$PHPBB_ROOT" && board_php bin/phpbbcli.php extension:disable "$ext_name" --no-interaction)
			(cd "$PHPBB_ROOT" && board_php bin/phpbbcli.php extension:purge "$ext_name" --no-interaction)
		fi
	done

	mount_extensions
fi

# Enable extensions the way an admin would, in config order; phpBB's own error
# stops the reset if one can't be enabled.
for ext_name in "${EXT_NAMES[@]}"; do
	echo "==> Enabling $ext_name"
	(cd "$PHPBB_ROOT" && board_php bin/phpbbcli.php extension:enable "$ext_name" --no-interaction)
	state="$(cd "$PHPBB_ROOT" && board_php "$SCRIPT_DIR/extension-state.php" "$PHPBB_ROOT")"
	if ! jq -e --arg name "$ext_name" '.enabled | index($name)' <<< "$state" > /dev/null; then
		echo "phpBB did not enable $ext_name; see the message above." >&2
		exit 1
	fi
done

# phpBB's CLI enable leaves the cached service container as it was built
# before (with no extensions, after the installer's own were purged above), so
# seeds and pages would not find the new extensions' services until a purge.
if [ "${#EXT_NAMES[@]}" -gt 0 ]; then
	(cd "$PHPBB_ROOT" && board_php bin/phpbbcli.php cache:purge --no-interaction)
fi

echo "==> Fixing permissions for the web server group (www-data)"
# Through sudo, like the rest of this script: being listed in www-data in
# /etc/group is not enough when this process started before that membership
# (or was started by a program that drops it), and web requests can leave
# files owned by www-data that only root can change.
for d in cache store files config images/avatars/upload; do
	if [ -d "$PHPBB_ROOT/$d" ]; then
		sudo chgrp -R www-data "$PHPBB_ROOT/$d"
		sudo chmod -R g+rwX "$PHPBB_ROOT/$d"
	fi
done
sudo chgrp www-data "$PHPBB_ROOT"
sudo chmod g+rwx "$PHPBB_ROOT"

# Not the same directory as $PHPBB_ROOT/files above - this is an
# extension's OWN attachment dir in its source checkout. Knowledgebase's
# ACP controller unconditionally chmod()s it to 0777 on every config-page
# load; group-write alone doesn't let www-data do that (chmod requires
# being the owner), so it needs real ownership, not just group access.
for ext_src in "${EXT_SOURCES[@]}"; do
	if [ -d "$ext_src/files" ]; then
		sudo chown -R www-data:www-data "$ext_src/files"
		sudo chmod -R u+rwX,g+rwX "$ext_src/files"
	fi
done

# phpBB refuses to serve normal pages to anonymous users while install/
# is present (it shows the board-disabled notice instead) - rename it
# aside like a real deployment would, and restore it next time this
# script runs so the installer can use it again.
if [ -d "$PHPBB_ROOT/install" ]; then
	echo "==> Disabling install/ so the board actually serves pages"
	mv "$PHPBB_ROOT/install" "$PHPBB_ROOT/install.disabled"
fi

# Configure this board's site without changing any other site's directives.
# The helper creates missing sites, updates existing listeners, validates nginx,
# and restores the previous file/link if setup or service reload fails.
if [ "${SEED_FORUM_NGINX_ENABLED:-0}" = 1 ]; then
	python3 "$SCRIPT_DIR/nginx-site.py"
else
	echo "==> No nginx site configured; point your web server at $PHPBB_ROOT"
fi
