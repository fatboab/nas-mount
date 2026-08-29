#!/usr/bin/env bash
#
# nas-mount.sh — list, mount, and unmount NFS shares exported by a NAS.
#
# USAGE
#   nas-mount.sh [OPTIONS] list
#   nas-mount.sh [OPTIONS] mount   <share> [<share> ...]
#   nas-mount.sh [OPTIONS] mount   --all
#   nas-mount.sh [OPTIONS] umount  <share> [<share> ...]
#   nas-mount.sh [OPTIONS] umount  --all
#   nas-mount.sh -h | --help
#
# CONFIGURATION (highest priority first)
#   1. Command-line options: --host, --mount-base, --options, --config
#   2. Environment variables: NASMOUNT_HOST, NASMOUNT_MOUNT_BASE, NASMOUNT_NFS_OPTIONS
#   3. Config file (KEY=VALUE), default path: ~/.config/nas-mount/config
#        NAS_HOST=192.168.178.58
#        MOUNT_BASE=/mnt/nas
#        NFS_OPTIONS=
#
#   NAS_HOST has no built-in default and must be set via one of the above.
#   MOUNT_BASE defaults to /mnt/nas if not set anywhere.
#
#   When run via sudo, the config file default path uses the invoking
#   user's home directory (via $SUDO_USER), not root's — so a config file
#   at ~/.config/nas-mount/config is found whether or not you use sudo.
#
# Each share is mounted at MOUNT_BASE/<share-name>, using the NAS's own
# export name (e.g. /volume1/movies -> MOUNT_BASE/movies).
#
# Requires: bash, coreutils, findmnt (util-linux), showmount + mount.nfs
# (from nfs-common on Debian/Ubuntu, nfs-utils on Fedora/RHEL/Arch).
# The mount and umount commands need root — run those with sudo.

set -uo pipefail

CONF_NAS_HOST=""
CONF_MOUNT_BASE=""
CONF_NFS_OPTIONS=""

err() {
  printf 'Error: %s\n' "$*" >&2
}

warn() {
  printf 'Warning: %s\n' "$*" >&2
}

trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

# Reads KEY=VALUE pairs from a config file without sourcing/eval-ing it.
load_config() {
  local config_file="$1"
  [[ -f "$config_file" ]] || return 0
  local line key val
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="$(trim "$line")"
    [[ -z "$line" || "$line" == \#* ]] && continue
    if [[ "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
      key="${BASH_REMATCH[1]}"
      val="$(trim "${BASH_REMATCH[2]}")"
      val="${val%\"}"; val="${val#\"}"
      val="${val%\'}"; val="${val#\'}"
      case "$key" in
        NAS_HOST)    CONF_NAS_HOST="$val" ;;
        MOUNT_BASE)  CONF_MOUNT_BASE="$val" ;;
        NFS_OPTIONS) CONF_NFS_OPTIONS="$val" ;;
      esac
    fi
  done < "$config_file"
}

require_root() {
  if [[ $EUID -ne 0 ]]; then
    err "This action requires root privileges. Re-run with sudo."
    exit 1
  fi
}

require_cmd() {
  local cmd="$1"
  if command -v "$cmd" >/dev/null 2>&1 || [[ -x "/sbin/$cmd" ]] || [[ -x "/usr/sbin/$cmd" ]]; then
    return 0
  fi
  err "Required command '$cmd' not found."
  case "$cmd" in
    showmount|mount.nfs)
      err "Install the NFS client package for your distribution, e.g.:"
      err "  Debian/Ubuntu: sudo apt install nfs-common"
      err "  Fedora/RHEL:   sudo dnf install nfs-utils"
      err "  Arch:          sudo pacman -S nfs-utils"
      ;;
    findmnt)
      err "findmnt is part of util-linux and should already ship with your distribution."
      ;;
  esac
  exit 1
}

usage() {
  local prog
  prog="$(basename "$0")"
  cat <<EOF
nas-mount.sh — list, mount, and unmount NFS shares exported by a NAS

USAGE
  $prog [OPTIONS] list
  $prog [OPTIONS] mount   <share> [<share> ...]
  $prog [OPTIONS] mount   --all
  $prog [OPTIONS] umount  <share> [<share> ...]
  $prog [OPTIONS] umount  --all
  $prog -h | --help

COMMANDS
  list                    List shares the NAS currently exports, and
                          whether each is mounted locally.
  mount <share>...        Mount one or more shares, by name (e.g. "movies")
                          or full export path (e.g. "/volume1/movies").
  mount --all             Mount every share the NAS currently exports.
  umount <share>...       Unmount one or more shares, by name or path.
  umount --all            Unmount every NFS share currently mounted under
                          MOUNT_BASE (works even if the NAS is unreachable).

OPTIONS
  -c, --config <file>      Config file to load (default: ~/.config/nas-mount/config)
  -H, --host <host>        NAS hostname or IP
  -m, --mount-base <path>  Local base directory for mounts
  -o, --options <opts>     Extra NFS mount options, e.g. "ro,vers=4.1"
  -v, --verbose            Print resolved configuration before running
  -h, --help               Show this help and exit

CONFIGURATION
  Resolved in this order (highest priority first):
    1. The command-line options above
    2. Environment variables: NASMOUNT_HOST, NASMOUNT_MOUNT_BASE, NASMOUNT_NFS_OPTIONS
    3. Config file, default path ~/.config/nas-mount/config:
         NAS_HOST=192.168.178.58
         MOUNT_BASE=/mnt/nas
         NFS_OPTIONS=

  NAS_HOST has no built-in default and must be set by one of the above.
  MOUNT_BASE defaults to /mnt/nas if not set anywhere.

  Under sudo, the default config path uses the invoking user's home
  directory (\$SUDO_USER), not root's, so the same config file is found
  whether or not you use sudo.

  Each share is mounted at MOUNT_BASE/<share-name>, using the NAS's own
  export name. mount and umount need root — run those with sudo.
EOF
}

# Prints the NAS's exported paths, one per line (e.g. /volume1/movies).
get_export_paths() {
  require_cmd showmount
  local raw
  if ! raw=$(showmount -e "$NAS_HOST" 2>&1); then
    err "Could not query exports from $NAS_HOST:"
    printf '%s\n' "$raw" >&2
    exit 1
  fi
  printf '%s\n' "$raw" | tail -n +2 | awk '{print $1}'
}

# Resolves a bare share name (e.g. "movies") to its full export path.
resolve_share() {
  local query="$1"
  local -a paths matches
  mapfile -t paths < <(get_export_paths)
  matches=()
  local p
  for p in "${paths[@]}"; do
    [[ "$(basename "$p")" == "$query" ]] && matches+=("$p")
  done
  case "${#matches[@]}" in
    0)
      err "No share named '$query' is exported by $NAS_HOST."
      err "Run '$(basename "$0") list' to see available shares."
      return 1
      ;;
    1)
      printf '%s' "${matches[0]}"
      return 0
      ;;
    *)
      err "Share name '$query' is ambiguous on $NAS_HOST: ${matches[*]}"
      err "Mount it by full export path instead."
      return 1
      ;;
  esac
}

cmd_list() {
  local -a paths
  mapfile -t paths < <(get_export_paths)
  if [[ ${#paths[@]} -eq 0 ]]; then
    echo "No shares are exported by $NAS_HOST."
    return 0
  fi
  echo "Shares exported by $NAS_HOST:"
  echo
  local p mp state
  for p in "${paths[@]}"; do
    mp="$MOUNT_BASE/$(basename "$p")"
    state="not mounted"
    mountpoint -q "$mp" 2>/dev/null && state="mounted at $mp"
    printf '  %-20s %-30s [%s]\n' "$(basename "$p")" "$p" "$state"
  done
}

# Mounts a share given its full export path (e.g. /volume1/movies).
mount_export() {
  local export_path="$1"
  local mp
  mp="$MOUNT_BASE/$(basename "$export_path")"

  if mountpoint -q "$mp" 2>/dev/null; then
    echo "Already mounted: $mp"
    return 0
  fi

  require_root
  require_cmd mount.nfs

  if ! mkdir -p "$mp" 2>/dev/null; then
    err "Could not create mount point $mp"
    return 1
  fi

  local opts="${NFS_OPTIONS:-defaults}"
  echo "Mounting $NAS_HOST:$export_path -> $mp"
  if mount -t nfs -o "$opts" "$NAS_HOST:$export_path" "$mp"; then
    echo "Mounted $mp"
  else
    err "Failed to mount $NAS_HOST:$export_path at $mp"
    return 1
  fi
}

# Mounts a share given either a bare name or a full export path.
mount_share() {
  local query="$1" export_path
  if [[ "$query" == /* ]]; then
    export_path="$query"
  else
    export_path="$(resolve_share "$query")" || return 1
  fi
  mount_export "$export_path"
}

mount_all() {
  local -a paths
  mapfile -t paths < <(get_export_paths)
  if [[ ${#paths[@]} -eq 0 ]]; then
    err "No shares are exported by $NAS_HOST."
    return 1
  fi
  local rc=0 p
  for p in "${paths[@]}"; do
    mount_export "$p" || rc=1
  done
  return $rc
}

umount_mountpoint() {
  local mp="$1"
  if ! mountpoint -q "$mp" 2>/dev/null; then
    echo "Not mounted: $mp"
    return 0
  fi
  require_root
  echo "Unmounting $mp"
  if umount "$mp"; then
    echo "Unmounted $mp"
  else
    err "Failed to unmount $mp. It may be busy — check with 'fuser -vm $mp'."
    return 1
  fi
}

# Unmounts a share given either a bare name or a full export path.
# Does not query the NAS, so this works even if the NAS is unreachable.
umount_share() {
  local query="$1" mp
  mp="$MOUNT_BASE/$(basename "$query")"
  umount_mountpoint "$mp"
}

# Returns the home directory to use for the default config path. When run
# via sudo, $HOME is reset to root's home by default, but the config file
# almost always belongs to the invoking (non-root) user — so prefer that.
config_home() {
  if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]]; then
    local home=""
    if command -v getent >/dev/null 2>&1; then
      home="$(getent passwd "$SUDO_USER" 2>/dev/null | cut -d: -f6)"
    fi
    if [[ -z "$home" && -r /etc/passwd ]]; then
      home="$(awk -F: -v u="$SUDO_USER" '$1==u {print $6}' /etc/passwd)"
    fi
    [[ -n "$home" ]] && { printf '%s' "$home"; return; }
  fi
  printf '%s' "$HOME"
}

umount_all() {
  require_cmd findmnt
  local -a mounted
  mapfile -t mounted < <(findmnt -rn -t nfs,nfs4 -o TARGET 2>/dev/null | grep -F "$MOUNT_BASE/" || true)
  if [[ ${#mounted[@]} -eq 0 ]]; then
    echo "No NFS shares are mounted under $MOUNT_BASE."
    return 0
  fi
  local rc=0 mp
  for mp in "${mounted[@]}"; do
    umount_mountpoint "$mp" || rc=1
  done
  return $rc
}

main() {
  local config_path="${NASMOUNT_CONFIG:-$(config_home)/.config/nas-mount/config}"
  local cli_host="" cli_mount_base="" cli_options="" verbose=0
  local -a args=()

  while [[ $# -gt 0 ]]; do
    case "$1" in
      -c|--config)     config_path="$2"; shift 2 ;;
      -H|--host)       cli_host="$2"; shift 2 ;;
      -m|--mount-base) cli_mount_base="$2"; shift 2 ;;
      -o|--options)    cli_options="$2"; shift 2 ;;
      -v|--verbose)    verbose=1; shift ;;
      -h|--help)       usage; exit 0 ;;
      --)              shift; args+=("$@"); break ;;
      *)               args+=("$1"); shift ;;
    esac
  done

  if [[ ${#args[@]} -eq 0 ]]; then
    usage
    exit 1
  fi

  local cmd="${args[0]}"

  load_config "$config_path"

  NAS_HOST="${cli_host:-${NASMOUNT_HOST:-${CONF_NAS_HOST:-}}}"
  MOUNT_BASE="${cli_mount_base:-${NASMOUNT_MOUNT_BASE:-${CONF_MOUNT_BASE:-/mnt/nas}}}"
  NFS_OPTIONS="${cli_options:-${NASMOUNT_NFS_OPTIONS:-${CONF_NFS_OPTIONS:-}}}"

  if [[ "$cmd" != "help" && -z "$NAS_HOST" ]]; then
    err "NAS host is not configured."
    err "Set it with --host, the NASMOUNT_HOST environment variable, or NAS_HOST in $config_path."
    exit 1
  fi

  if [[ $verbose -eq 1 ]]; then
    {
      echo "Config file : $config_path"
      echo "NAS_HOST    : $NAS_HOST"
      echo "MOUNT_BASE  : $MOUNT_BASE"
      echo "NFS_OPTIONS : ${NFS_OPTIONS:-<none>}"
    } >&2
  fi

  case "$cmd" in
    list)
      cmd_list
      ;;
    mount)
      if [[ ${#args[@]} -lt 2 ]]; then
        err "mount requires a share name or --all."
        usage
        exit 1
      elif [[ "${args[1]}" == "--all" ]]; then
        [[ ${#args[@]} -gt 2 ]] && warn "extra arguments ignored after --all: ${args[*]:2}"
        mount_all
      else
        local rc=0 share
        for share in "${args[@]:1}"; do
          mount_share "$share" || rc=1
        done
        exit $rc
      fi
      ;;
    umount|unmount)
      if [[ ${#args[@]} -lt 2 ]]; then
        err "umount requires a share name or --all."
        usage
        exit 1
      elif [[ "${args[1]}" == "--all" ]]; then
        [[ ${#args[@]} -gt 2 ]] && warn "extra arguments ignored after --all: ${args[*]:2}"
        umount_all
      else
        local rc=0 share
        for share in "${args[@]:1}"; do
          umount_share "$share" || rc=1
        done
        exit $rc
      fi
      ;;
    help)
      usage
      ;;
    *)
      err "Unknown command: $cmd"
      usage
      exit 1
      ;;
  esac
}

main "$@"
