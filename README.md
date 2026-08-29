# nas-mount.sh

A bash script for listing, mounting, and unmounting NFS shares from a NAS.
Works on any Linux machine with the script — the NAS itself isn't touched,
only your local mount points.

- **List** every share the NAS currently exports, and whether it's mounted.
- **Mount** one, several, or all shares.
- **Unmount** one, several, or all shares.

Mounts are on-demand only. Nothing is written to `/etc/fstab`, so shares
don't come back automatically after a reboot — run the script again when
you need them.

---

## Requirements

| Tool | Used for | Package (if missing) |
|---|---|---|
| `bash` | running the script | usually pre-installed |
| `showmount` | listing exports | `nfs-common` (Debian/Ubuntu), `nfs-utils` (Fedora/RHEL/Arch) |
| `mount.nfs` | mounting | same package as above |
| `findmnt` | `umount --all` | `util-linux` — pre-installed on virtually all distros |

If a required tool is missing, the script tells you which package to
install rather than failing silently.

Mounting and unmounting need **root**. Run those commands with `sudo`.
`list` does not need root.

---

## Installation

1. Save the script somewhere on your `PATH`, or run it from wherever you
   downloaded it.
2. Make it executable:
   ```bash
   chmod +x nas-mount.sh
   ```
3. Set up a config file (see below) so you don't have to type `--host`
   every time.

---

## Quick start

```bash
# Create a config file with your NAS address
mkdir -p ~/.config/nas-mount
cat > ~/.config/nas-mount/config <<'EOF'
NAS_HOST=192.168.178.58
MOUNT_BASE=/mnt/nas
EOF

# See what the NAS is sharing
./nas-mount.sh list

# Mount one share
sudo ./nas-mount.sh mount movies

# Mount everything
sudo ./nas-mount.sh mount --all

# Unmount one share
sudo ./nas-mount.sh umount movies

# Unmount everything
sudo ./nas-mount.sh umount --all
```

---

## Commands

| Command | What it does |
|---|---|
| `list` | Lists every share the NAS exports, with its full export path and whether it's currently mounted locally. Doesn't need root. |
| `mount <share> [<share> ...]` | Mounts one or more named shares. |
| `mount --all` | Mounts every share the NAS currently exports. |
| `umount <share> [<share> ...]` (or `unmount`) | Unmounts one or more named shares. |
| `umount --all` | Unmounts every NFS share currently mounted under `MOUNT_BASE`. |
| `-h`, `--help` | Prints usage. |

A `<share>` can be either:
- **a name**, e.g. `movies` — matched against the NAS's export list, or
- **a full export path**, e.g. `/volume1/movies` — used directly, without
  needing to ask the NAS what it exports first.

Each share is mounted at `MOUNT_BASE/<share-name>`, using the NAS's own
export name — e.g. `/volume1/movies` becomes `MOUNT_BASE/movies`.

### Example: mount two specific shares

```bash
sudo ./nas-mount.sh mount movies tv
```

### `list` output

```
Shares exported by 192.168.178.58:

  movies               /volume1/movies                [mounted at /mnt/nas/movies]
  tv                   /volume1/tv                    [not mounted]
  music                /volume1/music                 [not mounted]
```

---

## Configuration

Three things can be configured: the **NAS address**, the **local mount
base directory**, and **extra NFS mount options**. None of these are
hardcoded — the NAS address in particular has no built-in default and
must be set by you.

Settings are resolved in this order, highest priority first:

1. **Command-line options** (apply to that one run only)
2. **Environment variables**
3. **Config file**
4. Built-in default (`MOUNT_BASE` only — `/mnt/nas`)

| Setting | CLI option | Environment variable | Config file key |
|---|---|---|---|
| NAS address | `-H`, `--host <host>` | `NASMOUNT_HOST` | `NAS_HOST` |
| Local mount directory | `-m`, `--mount-base <path>` | `NASMOUNT_MOUNT_BASE` | `MOUNT_BASE` |
| Extra NFS mount options | `-o`, `--options <opts>` | `NASMOUNT_NFS_OPTIONS` | `NFS_OPTIONS` |
| Config file path | `-c`, `--config <file>` | `NASMOUNT_CONFIG` | — |

### Config file

Default location: `~/.config/nas-mount/config`. Format is plain
`KEY=VALUE` lines; `#` starts a comment. Example:

```ini
# ~/.config/nas-mount/config
NAS_HOST=192.168.178.58
MOUNT_BASE=/mnt/nas
NFS_OPTIONS=
```

The config file is read line-by-line, not executed — you can't put shell
commands in it, only these three settings.

### Running with `sudo`

`sudo` normally resets `$HOME` to root's home directory, which would make
the script look for `/root/.config/nas-mount/config` instead of yours.
This script checks the `$SUDO_USER` variable that `sudo` sets and looks
up *your* home directory instead — so the same config file is found
whether you run the script directly or with `sudo`.

### Verbose mode

Add `-v`/`--verbose` to any command to print the resolved config before
it runs:

```bash
$ ./nas-mount.sh -v list
Config file : /home/alex/.config/nas-mount/config
NAS_HOST    : 192.168.178.58
MOUNT_BASE  : /mnt/nas
NFS_OPTIONS : <none>
...
```

---

## Behaviour notes

- **Already mounted / not mounted is not an error.** Mounting an
  already-mounted share, or unmounting one that isn't mounted, just
  prints a note and exits successfully — safe to run repeatedly.
- **Ambiguous share names are rejected, not guessed.** If the NAS exports
  two shares with the same final path component (e.g.
  `/volume1/photos` and `/volume2/photos`), mounting by the name
  `photos` fails with an error listing both matches. Use the full export
  path instead.
- **`umount --all` doesn't need the NAS to be reachable.** It looks at
  your machine's own mount table (`findmnt`), not the NAS's export list —
  so you can still unmount stale shares if the NAS is down or unplugged.
  `mount` and `mount --all` do need the NAS reachable, since they have to
  ask it what's available.
- **No `/etc/fstab` changes.** Everything is on-demand. If you want a
  share mounted automatically at boot, add it to `/etc/fstab` yourself
  (see your NAS/router documentation, or the fstab entries you may
  already use on a Proxmox host or similar).

---

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `Error: NAS host is not configured.` | No `NAS_HOST` set anywhere | Add it to your config file, or pass `--host`, or set `NASMOUNT_HOST` |
| `Error: This action requires root privileges.` | `mount`/`umount` run without `sudo` | Re-run with `sudo` |
| `Error: Required command 'showmount' not found.` | NFS client package not installed | Install `nfs-common` (Debian/Ubuntu) or `nfs-utils` (Fedora/RHEL/Arch) |
| `Error: Could not query exports from <host>` | NAS unreachable, wrong address, or NFS not enabled on the NAS | Check the NAS is powered on and reachable (`ping <host>`), and that NFS is enabled in its settings |
| `Error: No share named '<x>' is exported by <host>.` | Typo, or share not exported | Run `list` to see the exact names the NAS exports |
| `Error: Share name '<x>' is ambiguous on <host>: ...` | Two exports share the same final path segment | Mount by full export path instead, e.g. `/volume2/photos` |
| `Error: Failed to unmount ... It may be busy` | A program has an open file/handle on the share | Close the program, or check with `fuser -vm <mountpoint>` |
| Config seems to be ignored under `sudo` | Using an older version without the `$SUDO_USER` fix | Confirm you have the current script; check with `-v` which config file it's actually reading |

---

## Limitations

- If the NAS exports two shares with the same final path component (e.g.
  under different volumes), `mount --all` will mount both to the same
  local path, one overwriting the other. This is rare in practice — it
  only happens with duplicate share *names*, not duplicate full paths —
  but be aware of it if your NAS is set up that way.
- Mounts don't survive a reboot by design (see "No `/etc/fstab` changes"
  above).
