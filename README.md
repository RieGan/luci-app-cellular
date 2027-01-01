# luci-app-cellular

LuCI app for OpenWrt that controls a 4G/5G modem through ModemManager: status, network
mode, bands, operator, APN, SIM, SMS, USSD and voice calls. A change that breaks the
mobile connection is undone automatically.

## Features

Everything is under **Network → Cellular**:

- **Overview**: operator, technology, signal (RSRP, RSRQ, SNR) for LTE and 5G, cells,
  the [tower](#tower), IP address, traffic, SIM and modem details.
- **Network settings**: network mode, bands, network scan and operator choice, APN and
  login, radio on/off, modem restart, SIM slot and PIN.
- **eSIM**: list, add, use, rename and delete profiles on the eSIM chip of the modem, see
  [below](#esim).
- **SMS**: conversations by number, sending, deleting, USSD codes.
- **Calls**: dial, answer, hang up, DTMF tones. Can be turned off.
- **Tests**: [speed test](#speed-test) with ping under load and a history, a
  [band test](#band-test) that finds and keeps the best LTE band, and an
  [antenna check](#antenna-check) (T99W175 only).
- **Advanced**: service settings, [IMEI change](#t99w175-imei) and an AT console (the
  last two on the Foxconn T99W175 only).
- An optional second package adds [SIP phones](#optional-sip-phones).

### Automatic rollback

Mode, bands, operator and APN changes wait for the connection to come back. If the
modem is not registered and the interface not up within 90 seconds (configurable), the
previous settings are restored.

## Tested hardware

| Modem | OpenWrt | Result |
|---|---|---|
| Foxconn T99W175 / Dell DW5930e (SDX55), USB `05c6:9025`, QMI, ModemManager 1.24.0 | 25.12.0 | Status, mode, bands, scan, operator, APN, reset, radio, reading SMS, AT console and temperature work |

Not confirmed on that modem, tested with one Indonesian (3) SIM card:

- **Sending SMS**: the message reached the network, which refused it (`call-barred`), so
  a delivered message has not been seen yet.
- **USSD**: the network returned an error.
- **Voice calls**: the modem firmware refuses ModemManager's dial request
  (`InvalidArgument`), so no call was placed. The modem also has no USB audio
  interface, so a call would be silent.

Changing the SIM PIN and changing the IMEI have not been tried on hardware.

**eSIM** on that modem (built-in chip in slot 2): reading the chip works. A download was
tested up to the point where the operator's server would receive the activation code.
Installing, using and deleting a profile have not been tried with a real eSIM plan yet.

Other modems should work as far as ModemManager supports them. The pages only offer
what the modem reports.

## Install

OpenWrt 25.12 or newer (apk). Set up an interface with the protocol ModemManager first
(Network → Interfaces). Download `luci-app-cellular-1.*.apk` from the
[releases page](https://github.com/RieGan/luci-app-cellular/releases), copy it to the
router and install it:

```sh
scp -O luci-app-cellular-1.*.apk root@192.168.1.1:/tmp/
ssh root@192.168.1.1 'apk update && apk add --allow-untrusted /tmp/luci-app-cellular-1.*.apk'
```

`--allow-untrusted` is needed because the package is not signed by OpenWrt. It works on
every architecture and also installs `modemmanager`, `luci-proto-modemmanager`,
`sms-tool`, `qmi-utils`, `ucode-mod-socket`, `tc-tiny`, `kmod-sched-cake` and `kmod-usb-serial-option`.

## Configuration

`/etc/config/cellular`, section `main` (also on the Advanced page):

| Option | Default | Description |
|---|---|---|
| `enabled` | `1` | Run the service |
| `interval` | `10` | Seconds between readings, 5–60 |
| `rollback` | `90` | Seconds to wait before a change is undone, 30–300 |
| `at_bind` | `0` | Enable the AT port of the T99W175, see below |
| `sms_log` | `1` | Log the sender of each new SMS (never the text) |
| `calls` | `auto` | `auto`: SIM calls when the modem supports them; `off`: never |
| `ack_queue` | `0` | `1`: limit the ACKs sent during downloads, see [below](#ack-queue) |
| `speedtest_server` | | `host:port` of an Ookla server; empty picks the nearest one |

Mode, operator and APN are stored in `/etc/config/network`, in the interface that uses
the modem. Bands are stored in the modem itself.

### T99W175: AT port

With `at_bind=1` the app loads the `option` driver for the serial ports of the modem
(USB `05c6:9025`). That gives the AT console, the IMEI change, the modem temperature, the
antenna check and the 5G cell of an NSA connection in the cell list.
The data connection stays on QMI.

- ModemManager reads its rules only at start, so the app restarts it once when the
  option is first turned on. Mobile data stops for about half a minute.
- Turning the option off keeps the ports until the next reboot.
- Do not open the other serial ports by hand. Anything that talks to them can hang the
  modem until it is restarted.
- `AT^USBSWITCH=9008` and `=900E` are blocked, because they put the modem in a download
  mode that needs special tools to leave.

### T99W175: IMEI

**Network → Cellular → Advanced → IMEI** stores another IMEI in the modem. It needs the
AT port above.

- Write down the current IMEI first. The app does not keep a copy after the change.
- The modem restarts, so mobile data stops for a few minutes. Do not cut the power.
- If mobile data worked before and does not come back within `rollback` seconds after the
  restart, the previous IMEI is restored. If it did not work before, the new IMEI stays.
- The IMEI is stored in the modem itself: removing the app does not change it back.
- In some countries changing an IMEI is illegal. Check your local law.

## Speed test

**Network → Cellular → Tests** measures download, upload and ping, both idle and while
the link is busy. It always runs over the modem, also when another link is the default
route. It takes about 30 seconds and up to about 400 MB of mobile data.

The last 50 results are kept in `/etc/cellular/`, also after a firmware upgrade. The
servers come from speedtest.net and belong to Ookla and its partners, which see the
public IP address of the modem.

## Band test

The same page can find the best LTE band. Signal strength does not predict speed, so the
test measures each band that is turned on, together with your 5G bands:

1. Every LTE band alone: one download, three uploads and ping during all of them. The
   download goes on for up to 30 seconds, because some networks move it to 5G late.
2. The best two together, and, if they are close, each of them once more.
3. The winner is turned on. Two bands together only win with a score at least 10 % higher.

The score counts download, upload and ping under load equally. The test takes about 10 to
15 minutes and 1 to 2 GB, mobile data stops several times, and it only starts by hand.

The previous bands return when no band passes, when the test is interrupted (also by a
reboot), and when the modem later has no service for 5 minutes on the chosen band. A
change you make on the Network page is never undone this way. 3G bands are off during
the test and return afterwards. 5G bands are not compared: the tower chooses among them.

## Tower

The Overview page shows the number, sector and rough distance of the LTE tower in use,
which helps to place the router and aim antennas. The distance comes from the signal
delay in steps of 150 m, and reflections can make it look farther. The CellMapper link
opens the map of that network; it sends only the network code, so search there for the
tower number. Channel widths need the AT port of the T99W175.

## ACK queue

During a fast download the router sends thousands of confirmations (ACKs) per second. On
a T99W175 that made other small packets disappear: pings got lost and small downloads
stalled. With `ack_queue=1` ACKs are sent at up to 400 kbit/s, and only those that a
newer one replaces are dropped. Other traffic has no limit.

In a short test from the LAN, lost pings went from 18 of 301 to 0 of 300. Ping did not
get lower: that depends on how busy the mobile network is. The option is off by default
and does nothing when another traffic shaper, such as SQM, is active on the modem.

## Antenna check

On the T99W175 with the AT port on, the same page shows the signal strength of every
antenna path, averaged over up to 6 readings. A path 12 dB or more below the others is
marked: its plug or cable may be loose. Save a reading before you move an antenna to see
the difference afterwards.

## eSIM

For modems with an eSIM chip that use QMI. Install the extra package first:

```sh
apk add lpac
```

Then open **Network → Cellular → eSIM**, paste the activation code of your operator
(`LPA:1$...`, the text inside the QR code) and download the profile. Ask the operator
first if the plan works in a router: some allow phones only.

- The modem uses one SIM slot at a time. While the app works with the eSIM chip, mobile
  data stops: about 20 seconds to read it, a few minutes to download a profile.
- No second internet connection is needed. The app switches between the eSIM slot and
  your SIM card for every step of the download. If the router has another connection, it
  uses that instead.
- **Use** changes the SIM and the APN together. Without a connection within `rollback`
  seconds, the previous SIM and APN come back.
- Most activation codes work only once. Do not delete a profile that you still need.
- The operator receives the IMEI of the modem and the number of the eSIM chip (EID).

## Optional: SIP phones

The separate package `luci-app-cellular-voip` turns the router into a small SIP server
(Asterisk) for phones on the LAN, with one SIP provider for outside calls. You do not
need it for anything above, and nothing installs it for you.

```sh
apk add --allow-untrusted /tmp/luci-app-cellular-voip-*.apk
```

It adds **Network → Cellular → SIP phones** and does nothing until you enable it there.

- Phones can only register from the LAN networks you choose. No firewall port is opened.
- SIP calls use mobile data. They are not connected to SIM calls.
- If Asterisk is already in use, its own files stay as they are: the app adds one
  `#tryinclude` line each to `pjsip.conf` and `extensions.conf`. It uses UDP port 5060.
- `apk del luci-app-cellular-voip` removes those lines and the generated files.

Tested with a local Asterisk as the provider: registration, a wrong password, and a call
with audio in both directions. Not tested with a commercial provider.

## Security notes

- Anyone who can log in to LuCI with write access can send SMS and place calls, which may
  cost money. Set a root password.
- The SIP passwords are stored in plain text in `/etc/config/cellular_voip` (mode 0600).

## How it works

`/usr/sbin/cellulard` (ucode, run by procd) polls ModemManager with `mmcli` and publishes
the ubus object `cellular`. Slow actions run in worker processes and return a job id, so
LuCI never waits for the modem.

```sh
ubus call cellular status
ubus call cellular set_mode '{"allowed":"4g","preferred":"none"}'   # returns {"job":"1"}
ubus call cellular job '{"id":"1"}'
```

`logread -e cellulard` shows new SMS senders and AT port events.

## Development

```sh
scripts/check.sh                                     # unit tests, syntax, JSON, shellcheck, privacy
scripts/build.sh                                     # build both packages into dist/
scripts/deploy.sh [--with-voip] [root@192.168.50.1]  # build, copy and install
```

`check.sh` and `build.sh` use podman or docker. Without them, set `UCODE` to a ucode
command that sees the repository as `/w`, and `SDK_DIR` to an unpacked OpenWrt SDK.
`deploy.sh` passes `SSH_OPTS` to ssh and scp. `check.sh` also needs `node`, `jq` and
`shellcheck`.

### Release

1. Bump `PKG_VERSION` (and reset `PKG_RELEASE`) in both `Makefile`s.
2. Commit, then tag and push: `git tag vX.Y.Z && git push origin main vX.Y.Z`.
3. CI builds the packages with the OpenWrt SDK and attaches them to the GitHub release.

## License

Apache-2.0, see [LICENSE](LICENSE).
