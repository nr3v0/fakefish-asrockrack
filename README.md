# fakefish-asrockrack

FakeFish (Redfish shim) in front of the BMC of an ASRock Rack board that has the **newer AMI web interface**
(MegaRAC SP-X: the one that logs in with `POST /api/session`). Power and boot override go over IPMI; the
virtual CD is the BMC's own "Remote Media", driven through its web interface.

It builds on [fakefish-ipmi](https://github.com/nr3v0/fakefish-ipmi): the image is built `FROM` that
provider's image and replaces only the virtual-media scripts.

## Why these boards need a shim

The BMC announces Redfish, and on some firmware that is all it does. On the board this was written for
(ROMED6U-2L2T, BMC firmware 1.13.00) the Redfish service answers its root page and then rejects every login,
including accounts that work in the web interface and over IPMI, and still does so after its Redfish settings
are restored to factory defaults. IPMI and the web interface work, so this provider uses those:

| Standard Redfish, as the caller sends it | What this provider does on the BMC |
|---|---|
| `GET Systems/1` (`PowerState`) | `ipmitool chassis power status` |
| `ComputerSystem.Reset` `On`, `ForceOff`, `ForceRestart`, `GracefulShutdown` | `ipmitool chassis power on / off / cycle / soft` (the scripts of fakefish-ipmi) |
| `PATCH Systems/1` boot once from `Cd` | `ipmitool chassis bootdev cdrom`, with `options=efiboot` for UEFI |
| `VirtualMedia.InsertMedia {"Image": "http://server/dir/file.iso"}` | downloads the ISO, copies it to an NFS share, sets the BMC's Remote Media to that share (`PUT /api/settings/media/general`) and starts the file (`POST /api/settings/media/remote/start-media`) |
| `VirtualMedia.EjectMedia` | `POST /api/settings/media/remote/stop-media` |
| `GET VirtualMedia/Cd` | reads `/api/settings/media/remote/configurations` |

**Which AMI provider?** If the BMC's web interface logs in at `/rpc/WEBSES/create.asp` (older boards), use
fakefish-ipmi. If it logs in at `/api/session`, use this one. Everything except the virtual CD is the same.

## State

Version 0.1.0. Checked on one board, a ROMED6U-2L2T with BMC firmware 1.13.00, through a container built
from this repository, up to and including a boot from the virtual CD: see "Checked on hardware" below. A
second ASRock Rack BMC with the same web interface answered the read calls. `make test` runs the
virtual-media scripts against a stand-in BMC. Other boards and firmware versions are untested.

## Layout

| Path | What |
|---|---|
| `asrockrack_scripts/` | `vmedia.sh` (the web-interface calls), `mountcd.sh`, `unmountcd.sh`, `mediastatus.sh`. The power and boot scripts come with the fakefish-ipmi image |
| `tests/` | `fake-ami.py` (stand-in BMC) and `run.sh` (`make test`) |
| `quadlet.mk`, `quadlet/` | `make run` (throw-away containers) and the Quadlet units; the same file in every provider |
| `VERSION`, `CHANGELOG.md` | The release number and what changed |
| `.github/workflows/` | Tests on pull requests; build and push on a version tag |

## Behaviour worth knowing

- Credentials are the BMC user and password from the Redfish caller (Basic Auth). They reach `curl` on stdin
  and `ipmitool` through its environment, never a command line, and are not stored. A rejected login is
  answered with 401. Over IPMI these BMCs refuse a login without giving a reason, which looks like a BMC that
  is not there; fakefish-ipmi's `ipmi-probe.py` then asks the BMC a question that needs no login, and only a
  BMC that answers it is reported as "login rejected" (otherwise 503). The account needs administrator
  privilege for the media calls.
- **The BMC reads the ISO from an NFS share, not from the caller's URL.** `InsertMedia` downloads the URL into
  the container, copies it to the share with libnfs `nfs-cp` (NFSv3, no mount, no root) as
  `fakefish-<bmc-address>.iso`, and starts that file. The same name is used every time, so the share holds one
  ISO per board.
- **Two machines need the share:** the container writes to it, and the BMC mounts it. The export must allow
  both addresses. When the BMC cannot mount it, `InsertMedia` fails with the BMC's own words, "Could not mount
  the remote path".
- **The settings are written until the BMC keeps them.** A BMC that has Remote Media switched off turns it on
  and ignores the "mount CD" flag sent in the same request; the share then stays unmounted. The script reads
  the settings back and writes them again (two writes the first time, none afterwards).
- **A start that fails says why.** The BMC accepts the start request and reports the outcome in the CD slot:
  the script passes its reason on ("unable to open the image" for a file that is not an ISO, "maximum users
  reached", ...) and clears the slot, which would otherwise refuse the next start.
- **"Starting" is waited for.** One firmware shows status 100 in the CD slot for about three seconds between
  the start request and "started". Only the failures the BMC names (2 to 17) end the wait early.
- The NFS server is given by address: the BMC does not accept a host name.
- The BMC's Remote Media settings (server, path, share type `nfs`) are written only when they differ from
  `VMEDIA_NFS_*`. Local media settings are left alone.
- Mounting stops a running virtual CD first. `mountcd.sh` and `unmountcd.sh` never change the power state.
- Every script logs out of the web interface when it ends: the BMC has a small number of web sessions.
- `EjectMedia` leaves the ISO on the share and the Remote Media settings in place.
- Give `--remote-bmc` the bare address (no `https://`): `ipmitool` takes a host, and the web calls add the
  scheme themselves.
- The BMC ships with a self-signed certificate. `TLS_PIN=auto` records its key at first contact and requires
  it afterwards (see the shared core's page).

## Settings

Set on the container (`-e` or an env file).

| Variable | Default | Meaning |
|---|---|---|
| `VMEDIA_NFS_SERVER` | required for `InsertMedia` | Address of the NFS server the BMC reads ISOs from |
| `VMEDIA_NFS_EXPORT` | required for `InsertMedia` | The exported folder on that server |
| `VMEDIA_NFS_SUBDIR` | empty | Folder below the export for the ISOs (it must exist) |
| `FAKEFISH_DEFAULT_BOOT_MODE` | `UEFI` | Boot mode assumed when the caller names none (shared core setting) |
| `MEDIA_POLL_SECONDS`, `MEDIA_POLL_TRIES` | `5`, `12` | How often and how many times the BMC is asked again while it mounts the share, starts or stops the CD |
| `AM_TIMEOUT` | `60` | Seconds allowed for one web-interface call |
| `IPMI_TIMEOUT` | `10` | Seconds allowed for one `ipmitool` call (from fakefish-ipmi) |
| `TLS_PIN` | `off` | `auto`: trust the BMC's key on first use (shared core setting) |

## Build, test, run

```sh
make -C ../fakefish-ipmi core build   # the shared base image and the IPMI provider, once
make test                             # virtual-media scripts against the stand-in BMC
make build
cp .env.example .env                  # set INSTANCES: <name>=<BMC address>=<port>
make run                              # throw-away containers; make stop removes them
```

Then point the Redfish client at `https://<this host>:<port>/redfish/v1/Systems/1` with the BMC's own user
and password. One container serves one board.

## Checked on hardware

ROMED6U-2L2T, BMC firmware 1.13.00. Every call went through FakeFish in a container built from this
repository.

| Step | Result |
|---|---|
| `GET Systems/1` | `PowerState: On`, boot `Continuous` / `Hdd` / `UEFI` |
| `GET VirtualMedia/Cd` with nothing mounted | `Inserted: false`, 2.8 s (login, read, logout) |
| `EjectMedia` with nothing mounted | 204 |
| `InsertMedia` with an `http://` URL (835 MB live ISO), Remote Media off beforehand | 204 in 27 s: download, copy to the share, settings, start; `Inserted: true` |
| `InsertMedia` with a 1 MB file that is not an ISO | 400; the BMC's slot shows status 12, "unable to open" |
| `GracefulShutdown` | 204; `PowerState: Off` 10 s later |
| boot once from `Cd`, UEFI, then `On` | 204 and 204; the machine booted the live ISO from "AMI Virtual CDROM0" in UEFI mode (the live system reported in 5 min 46 s after `On`, at 177 s uptime). IPMI shows the override cleared afterwards |
| `EjectMedia` while the live system was running | 204 in 5 s; `Inserted: false` |
| `ForceRestart` with no CD and no override | 204; the live system did not come back |
| `TLS_PIN=auto` | the BMC's key was recorded at first contact and accepted afterwards |

A second board (same web interface, Redfish root 1.0.2, four CD slots), from version 0.1.1 on:

| Step | Result |
|---|---|
| `GET Systems/1`, `GET VirtualMedia/Cd` | `On`; `Inserted: false`, 2.8 s |
| `InsertMedia` with 0.1.0 | 400, "status 100": the slot's "starting" state was taken for a failure (fixed in 0.1.1) |
| `InsertMedia` (835 MB live ISO), the running system watching | 204 in 16 s; the operating system got a USB drive "Virtual CDROM0" |
| `EjectMedia`, and again with nothing mounted | 204 in 6 s; 204 |
| `GracefulShutdown` of a running system | 204; `Off` after 190 s and 196 s (two runs) |
| `On` | 204; the system was back in about 7 minutes |
| `ForceOff` during the power-on self-test | 204; `Off` at once. One second later the board read `On` again by itself |
| `On` when already on, `ForceOff` when already off | 204 |
| `ForceRestart` during the power-on self-test | 204; the system then booted from disk |

Not exercised on hardware: a wrong login (covered by the stand-ins only), `ForceOff` and `ForceRestart`
under a running operating system, a Legacy boot from the CD, an `https://` image URL, a boot from the virtual
CD on the second board.

## Not covered

- CIFS shares, floppy and hard-disk images (the BMC offers them; the scripts use NFS and the CD slot only).
- Images in folders below the configured path: the BMC lists only `.iso` files directly in it.
- Getting the BMC's own Redfish service to accept a login.

## Shared with the other providers

Everything the providers have in common is described once, in [the shared core's page](https://github.com/nr3v0/fakefish-ipmi/blob/main/docs/core.md):
[settings](https://github.com/nr3v0/fakefish-ipmi/blob/main/docs/core.md#settings), [who may do what](https://github.com/nr3v0/fakefish-ipmi/blob/main/docs/core.md#who-may-do-what), the [UniFi PDU outlet](https://github.com/nr3v0/fakefish-ipmi/blob/main/docs/core.md#unifi-pdu-outlet-power_backendpdu),
[boot once from CD](https://github.com/nr3v0/fakefish-ipmi/blob/main/docs/core.md#boot-once-from-cd), [media state](https://github.com/nr3v0/fakefish-ipmi/blob/main/docs/core.md#media-state),
[running it](https://github.com/nr3v0/fakefish-ipmi/blob/main/docs/core.md#running-it) (`make run`, Quadlet units) and [versions and releases](https://github.com/nr3v0/fakefish-ipmi/blob/main/docs/core.md#versions-and-releases).

What is particular to this provider:

- **Power and boot override** are IPMI calls to the BMC, as in fakefish-ipmi: key macros and screen checks do
  not apply.
- **The image is built `FROM` fakefish-ipmi**, not directly from the core, so a change to the IPMI power
  scripts reaches this provider with its next build.
