// On exit Claude sends SIGTERM to a held child and everything below it, and SIGKILL half a
// second later, which can end Packager before it has removed a checkout or a container.
// So Packager runs outside of Claude's process tree. A shell stays in its place, passes
// SIGTERM on and ends with its exit code. When that shell is killed, a guard next to
// Packager sends the SIGTERM instead, so a run never outlives the session for long.

// Runs next to Packager. Arguments: the shared folder, the pid of the shell, the command.
const GUARD = `
dir=$1 shell=$2
shift 2
"$@" &
pid=$!
echo "$pid" > "$dir/pid"
[ ! -e "$dir/stop" ] || kill -TERM "$pid" 2>/dev/null
{
  tail --pid="$shell" -s 0.1 -f /dev/null
  [ -e "$dir/stop" ] || [ -e "$dir/code" ] || kill -TERM "$pid" 2>/dev/null
} >/dev/null 2>&1 &
wait "$pid"
echo "$?" > "$dir/code.new"
mv "$dir/code.new" "$dir/code"
exec >/dev/null 2>&1
wait
rm -rf "$dir"
`;

// Without the tools of util-linux and coreutils the command runs directly.
const SHELL = `
guard=$1
shift
command -v "$1" >/dev/null || { echo "$1 was not found on PATH" >&2; exit 127; }
setsid --fork true 2>/dev/null && tail --version >/dev/null 2>&1 || exec "$@"
dir=$(mktemp -d "\${TMPDIR:-/tmp}/packager-launcher.XXXXXX") || exit 1
trap ': > "$dir/stop"; [ ! -s "$dir/pid" ] || kill -TERM "$(cat "$dir/pid")" 2>/dev/null' TERM
setsid --fork sh -c "$guard" packager-guard "$dir" "$$" "$@"
until [ -s "$dir/pid" ]; do sleep 0.02; done
until [ -s "$dir/code" ]; do
  tail --pid="$(cat "$dir/pid")" -s 0.1 -f /dev/null &
  wait "$!"
  [ -s "$dir/code" ] || sleep 0.02
done
exit "$(cat "$dir/code")"
`;

/** Returns the arguments that start *command* so that it can finish its cleanup after Claude has exited. */
export function detached(command: readonly string[]): string[] {
  return ["sh", "-c", SHELL, "packager-launcher", GUARD, ...command];
}
