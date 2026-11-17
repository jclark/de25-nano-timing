# Installing and using it

For a DE25-Nano that runs [de25-nano-debian](https://github.com/jclark/de25-nano-debian)
v0.2 or later, stage 2 (the board's flash holds that project's HPS image). There is no
release of this repository yet: the two packages come from your own build
([build.md](build.md)).

## Install

Copy the two packages to the board: `de25-nano-core-tic_<version>_arm64.deb`, and
`de25-nano-tic-modules-<kernel release>_<version>_arm64.deb` for the kernel the board runs
(`uname -r`). Then:

```
sudo apt install ./de25-nano-core-tic_*.deb ./de25-nano-tic-modules-*.deb
sudo de25-fpga select tic
sudo reboot
```

- The core package holds the core image and its device tree overlay. It depends on
  `de25-nano-boot-base`, the HPS image it was built for, which a board running the base
  core already has in its flash. So `de25-fpga select` only puts the core on the card for
  the next boot; the flash is not written.
- The modules package holds the driver, built for one kernel. It is loaded at boot by
  itself when the TIC core is the one running. A newer kernel needs the package made for
  that kernel: install it together with the kernel.

After the reboot, `sudo de25-fpga status` names `tic` as the running core, the three extra
serial ports exist (`ls /dev/ttyS[2-4]`), and `dmesg` shows a line saying that the timestamp
hub was found, then one with the number of channels and the units:

```
ptp-de25-tic 20011000.tic: SMTG hub of /soc@0/ethernet@10820000: cross timestamps
ptp-de25-tic 20011000.tic: ptp0: 17 channels (internal 0x10000), FIFO 64, 1600000000 Hz
```

To go back: `sudo de25-fpga select base` and reboot.

### A fixed name for the clock

PTP clocks are numbered in the order their drivers start, so the numbers are not fixed:
with the TIC's driver loaded at boot the TIC is usually `/dev/ptp0` and the Ethernet
port's clock `/dev/ptp1`, the other way round from the base core alone. A udev rule
gives the TIC a fixed name, `/dev/ptp_tic`. In `/etc/udev/rules.d/80-ptp-tic.rules`:

```
SUBSYSTEM=="ptp", ATTR{clock_name}=="DE25-Nano TIC", SYMLINK+="ptp_tic", TAG+="systemd"
```

Then `sudo udevadm control --reload` and `sudo udevadm trigger -s ptp`.

## Use it

Find the clock: `grep . /sys/class/ptp/*/clock_name` lists "DE25-Nano TIC" beside the
Ethernet port's clock.

### Look at timestamps

With `testptp` from the kernel's `tools/testing/selftests/ptp`, eight events from
channel 0 (a PPS on JP1 pin 14):

```
sudo testptp -d /dev/ptp_tic -i 0 -e 8
```

With a PPS they are one second apart, less the few parts per million by which the board's
oscillator is off. `-X` asks for a hardware cross-timestamp.

### chrony

chrony can take the system's time from a PPS on a TIC channel. It reads the events from
the clock and uses the hardware cross-timestamp to relate the clock to the system. In
`/etc/chrony/conf.d/tic.conf`, for a PPS on channel 0:

```
refclock PHC /dev/ptp_tic:extpps:pin=-1 poll 2 refid TIC
```

`pin=-1` because the clock has no programmable pins; add `channel=N` for another channel.

A PPS gives the second's edge but not which second it is, so chrony needs another source
for that. There are two ways:

- **A network time server.** Give the server `iburst`, so that chrony is synchronised
  within seconds of starting and begins to accept the pulses, and give the TIC's source
  `prefer`, so that once it is usable the server is not averaged with it (a server on the
  local network is close enough to the PPS to be averaged in otherwise, and the system
  clock then sits tens of microseconds from the PPS):

  ```
  server <ntp server> iburst
  refclock PHC /dev/ptp_tic:extpps:pin=-1 poll 2 refid TIC prefer
  ```

  This arrangement has not been run on a board yet; the next one has.
- **The receiver's serial messages, through SatPulse.** `satpulsed` gives chrony the time
  of day from the receiver, and the TIC's source is locked to that one, which only numbers
  the seconds. chrony then uses the TIC about 15 seconds after it starts, with no network:

  ```
  refclock SOCK /var/run/chrony.satpulse.sock poll 0 filter 1 refid GNSS noselect
  refclock PHC /dev/ptp_tic:extpps:pin=-1 poll 2 refid TIC lock GNSS
  ```

  For this, `satpulsed` runs without an Ethernet interface (no `interface` line in the
  `[phc]` section of `/etc/satpulse.toml`), so it does not steer the Ethernet port's clock.

chrony must not start before the clock exists. With the udev rule above, a drop-in
`/etc/systemd/system/chrony.service.d/wait-ptp-tic.conf` makes it wait:

```
[Unit]
Wants=dev-ptp_tic.device
After=dev-ptp_tic.device
```

Remove both files before going back to the base core. With `tic.conf` left, chrony fails
to start; with the drop-in left, every boot waits 90 seconds for a device that does not
come before it starts chrony.

Debian's chronyd is killed by its system call filter when it stops with a PHC refclock
that uses `extpps`
([chrony issue 52](https://gitlab.com/chrony/chrony/-/work_items/52)). It happens only at
shutdown and does no other harm.

### SatPulse steering the Ethernet clock

SatPulse can instead discipline the Ethernet port's clock from a PPS on JP1 pin 14, as on
the base core. That works unchanged with the TIC core: the pin goes to both clocks.
Channel 16 of the TIC timestamps the Ethernet clock's PPS output, so with that output
switched on, the difference between channels 16 and 0 is the Ethernet clock's offset from
the receiver's PPS, measured by an independent counter.

## If something is wrong

- **`de25-fpga select tic` says the flash has to be written**: the board's flash holds
  another HPS image than the one the core was built for. On a board running the base core
  that does not happen. `sudo de25-fpga status` says what the flash and the card hold.
- **No `ptp` device after `modprobe`**: `dmesg | grep tic`. "ID ..., not a TIC" means
  another core is running.
- **No events**: the input is not connected, or is held high. Inputs have a pull-up and
  only rising edges count.
- **Messages about missed edges**: edges are arriving faster than they can be read. See
  "Timestamps in 625 ps units" in [how-it-works.md](how-it-works.md).
