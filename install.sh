#!/bin/sh
set -eu

fail() {
  printf 'packager-install: %s\n' "$1" >&2
  exit 1
}

cleanup() {
  if [ -n "$work" ]; then
    rm -rf "$work"
  fi
  if [ -n "$staging" ]; then
    rm -f "$staging"
  fi
}

fetch() {
  curl --fail --location --silent --show-error --proto '=https' --tlsv1.2 "$@"
}

# Prints the tag of the latest release, which GitHub reveals by redirecting to it.
latest_tag() {
  location=$(fetch --head --output /dev/null --write-out '%{url_effective}' \
    "https://github.com/$repository/releases/latest") || return 1
  case $location in
    */releases/tag/?*) printf '%s\n' "${location##*/releases/tag/}" ;;
    *) return 1 ;;
  esac
}

# Whether the user wants the plugin for the host NAME. The script itself may
# arrive on stdin, so the question goes to the terminal; without one it is no.
wants_plugin() {
  [ "$plugins" = ask ] || return 0
  (: </dev/tty >/dev/tty) 2>/dev/null || return 1
  printf 'Install the packager plugin for %s? [y/N] ' "$1" >/dev/tty
  read -r answer </dev/tty || return 1
  case "$answer" in
    [Yy] | [Yy][Ee][Ss]) return 0 ;;
    *) return 1 ;;
  esac
}

# offer_plugin NAME LIST MARK COMMAND...: runs COMMAND if the user wants the
# plugin. Does nothing when COMMAND's program is missing, or when its LIST
# subcommand fails or already shows MARK. Runs in / to leave out the settings
# of the project in the current directory.
offer_plugin() {
  name=$1 list=$2 mark=$3
  shift 3
  command -v "$1" >/dev/null 2>&1 || return 0
  # shellcheck disable=SC2086 # LIST is several words
  listed=$(cd / && "$1" $list </dev/null 2>/dev/null) || return 0
  case "$listed" in *"$mark"*) return 0 ;; esac
  wants_plugin "$name" || return 0
  if ! (cd / && "$@" </dev/null); then
    echo "packager is installed, but its $name plugin is not. To try again: $*" >&2
  fi
}

# Offers the agent plugin to the hosts on this machine.
offer_plugins() {
  case $plugins in
    no) return 0 ;;
    # Under sudo the plugin would land in root's settings, not the user's.
    ask) [ -z "${SUDO_USER:-}" ] || return 0 ;;
  esac
  # The plugin reads JSON that releases up to 0.11.0 do not print.
  case "$("$bindir/packager" --help 2>/dev/null </dev/null)" in
    *"packager runner list [--json]"*) ;;
    *)
      [ "$plugins" = ask ] || echo "packager $tag is too old for the agent plugin" >&2
      return 0
      ;;
  esac
  offer_plugin "Claude Code" "plugin list --json" '"packager@packager"' \
    claude plugin install packager --marketplace "$repository"
  offer_plugin pi list "github.com/$repository" \
    pi install "git:github.com/$repository"
}

# Everything runs from here, so that a partly downloaded script does nothing.
main() {
  repository=${PACKAGER_REPOSITORY:-shpeckman/Packager}
  prefix=${PACKAGER_PREFIX:-"${HOME:?HOME is required}/.local"}
  bindir=${PACKAGER_BINDIR:-"$prefix/bin"}
  plugins=${PACKAGER_PLUGINS:-ask}
  work=
  staging=

  case $plugins in
    ask | yes | no) ;;
    *) fail "PACKAGER_PLUGINS must be ask, yes or no: $plugins" ;;
  esac
  [ "$(uname -s)" = Linux ] || fail "unsupported operating system: $(uname -s)"
  case $(uname -m) in
    x86_64 | amd64) machine=x86_64 ;;
    aarch64 | arm64) machine=aarch64 ;;
    *) fail "no published package for $(uname -m); build from source with: make install" ;;
  esac

  for tool in curl tar sha256sum install awk mktemp; do
    command -v "$tool" >/dev/null 2>&1 || fail "required tool not found: $tool"
  done

  tag=${PACKAGER_TAG:-}
  if [ -z "$tag" ]; then
    [ -z "${PACKAGER_DOWNLOAD_URL:-}" ] || fail "PACKAGER_DOWNLOAD_URL needs PACKAGER_TAG"
    tag=$(latest_tag) || fail "could not find the latest release of $repository"
  fi
  base_url=${PACKAGER_DOWNLOAD_URL:-"https://github.com/$repository/releases/download/$tag"}
  asset="Packager-${tag#v}-$machine.tar.gz"

  trap cleanup EXIT
  trap 'exit 1' HUP INT TERM
  work=$(mktemp -d "${TMPDIR:-/tmp}/packager-install.XXXXXXXX")

  echo "Downloading $asset"
  status=0
  fetch --output "$work/$asset" "$base_url/$asset" 2>"$work/error" || status=$?
  if [ "$status" -eq 22 ] && [ "$machine" = x86_64 ]; then
    # Older releases have one package, for x86_64, without the machine in its name.
    asset="Packager-${tag#v}.tar.gz"
    echo "Not available, downloading $asset"
    fetch --output "$work/$asset" "$base_url/$asset" || {
      # The first error may be the real one, such as a server failure.
      cat "$work/error" >&2
      fail "could not download $base_url/$asset"
    }
  elif [ "$status" -ne 0 ]; then
    cat "$work/error" >&2
    fail "could not download $base_url/$asset; build from source with: make install"
  fi
  fetch --output "$work/$asset.sha256" "$base_url/$asset.sha256" || fail "could not download $base_url/$asset.sha256"
  (cd "$work" && sha256sum --check "$asset.sha256") || fail "archive checksum verification failed"

  mkdir "$work/package"
  tar -xzf "$work/$asset" -C "$work/package"
  binary="$work/package/bin/packager"
  [ -f "$binary" ] || fail "$asset does not contain bin/packager"

  if command -v ldd >/dev/null 2>&1; then
    # Static binaries can make ldd fail; the runtime probe below is authoritative.
    libraries=$(ldd "$binary" 2>/dev/null || true)
    missing=$(printf '%s\n' "$libraries" | awk '/not found/ {print $1}')
    [ -z "$missing" ] || fail "missing shared libraries:
$missing"
  fi
  "$binary" --version >/dev/null 2>&1 || fail "downloaded binary cannot run on this host"

  [ ! -d "$bindir/packager" ] || fail "a directory is in the place of the program: $bindir/packager"
  install -d "$bindir"
  staging="$bindir/.packager.tmp.$$"
  install -m 0755 "$binary" "$staging"
  mv -f "$staging" "$bindir/packager"
  staging=

  echo "Installed packager $tag to $bindir/packager"
  case ":${PATH:-}:" in
    *":$bindir:"*) ;;
    *)
      echo "Add $bindir to PATH, for example:"
      printf '  export PATH="%s:$PATH"\n' "$bindir"
      ;;
  esac
  offer_plugins
}

main
