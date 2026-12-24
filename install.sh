#!/bin/sh
set -eu

repository=${PACKAGER_REPOSITORY:-shpeckman/packager}
prefix=${PACKAGER_PREFIX:-"${HOME:?HOME is required}/.local"}
bindir=${PACKAGER_BINDIR:-"$prefix/bin"}

case $(uname -s) in
  Linux)
    ;;
  *)
    echo "packager-install: unsupported operating system: $(uname -s)" >&2
    exit 1
    ;;
esac

case $(uname -m) in
  x86_64|amd64)
    architecture=x86_64
    ;;
  aarch64|arm64)
    architecture=arm64
    ;;
  *)
    echo "packager-install: unsupported architecture: $(uname -m)" >&2
    exit 1
    ;;
esac

if [ -n "${PACKAGER_DOWNLOAD_URL:-}" ]; then
  base_url=$PACKAGER_DOWNLOAD_URL
elif [ -n "${PACKAGER_TAG:-}" ]; then
  base_url="https://github.com/$repository/releases/download/$PACKAGER_TAG"
else
  base_url="https://github.com/$repository/releases/latest/download"
fi

asset="packager-linux-$architecture.tar.gz"
work=$(mktemp -d "${TMPDIR:-/tmp}/packager-install.XXXXXXXX")
staging=
cleanup() {
  rm -rf "$work"
  if [ -n "$staging" ]; then
    rm -f "$staging"
  fi
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

for tool in curl tar sha256sum install awk; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "packager-install: required tool not found: $tool" >&2
    exit 1
  fi
done

download() {
  curl --fail --location --silent --show-error \
    --proto '=https' --tlsv1.2 \
    "$base_url/$1" --output "$work/$1"
}

echo "Downloading $asset"
download "$asset"
download "$asset.sha256"

if ! (cd "$work" && sha256sum --check "$asset.sha256"); then
  echo "packager-install: archive checksum verification failed" >&2
  exit 1
fi

tar -xzf "$work/$asset" -C "$work"

if command -v ldd >/dev/null 2>&1; then
  # Static binaries can make ldd fail; the runtime probe below is authoritative.
  libraries=$(ldd "$work/packager" 2>/dev/null || true)
  missing=$(printf '%s\n' "$libraries" | awk '/not found/ {print $1}')
  if [ -n "$missing" ]; then
    echo "packager-install: missing shared libraries:" >&2
    printf '%s\n' "$missing" >&2
    exit 1
  fi
fi

if ! "$work/packager" --version >/dev/null 2>&1; then
  echo "packager-install: downloaded binary cannot run on this host" >&2
  exit 1
fi

install -d "$bindir"
staging="$bindir/.packager.tmp.$$"
install -m 0755 "$work/packager" "$staging"
mv -f "$staging" "$bindir/packager"
staging=

echo "Installed packager to $bindir/packager"
case ":${PATH:-}:" in
  *":$bindir:"*) ;;
  *)
    echo "Add $bindir to PATH, for example:"
    printf '  export PATH="%s:$PATH"\n' "$bindir"
    ;;
esac
