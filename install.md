# Installing and using it

For a DE25-Nano that runs [de25-nano-debian](https://github.com/jclark/de25-nano-debian)
v0.3.1 or later. A board on an earlier release is brought up to date as that project's
install.md says, under "Updating". There is no release of this repository yet: the two
packages come from your own build ([build.md](build.md)).

## Install

Copy the two packages to the board: `de25-nano-core-timing_<version>_arm64.deb`, and
`jclark-mctc-modules-<kernel release>_<version>_arm64.deb` for the kernel the board runs
(`uname -r`). Then:

```
sudo apt install ./de25-nano-core-timing_*.deb ./jclark-mctc-modules-*.deb
sudo de25-fpga select timing
sudo reboot
```

- The core package holds the core image and its device tree overlay. It depends on
  `de25-nano-hps-image-base`, the HPS image it was built for, which a board running the base
  core already has in its flash. So `de25-fpga select` only puts the core on the card for
  the next boot; the flash is not written.
- The modules package holds the driver, built for one kernel. It is loaded at boot by
  itself when this core is the one running. A newer kernel needs the package made for
  that kernel: install it together with the kernel.

After the reboot, `sudo de25-fpga status` names `timing` as the running core, the three extra
serial ports exist (`ls /dev/ttyS[2-4]`), and `dmesg` shows a line saying that the timestamp
hub was found, then one with the number of channels and the units:

```
ptp-jclark-mctc 20011000.mctc: counter clock on reference 2 (oscillator input); 10 MHz inputs present 0x2
ptp-jclark-mctc 20011000.mctc: SMTG hub of /soc@0/ethernet@10820000: cross timestamps
ptp-jclark-mctc 20011000.mctc: ptp0: 22 channels (internal 0x300000), FIFO 64, 1600000000 Hz
ptp-jclark-mctc 20011000.mctc: periodic output, on channel 21
```

(Here with a 10 MHz oscillator on JP1 pin 3, which is reference 2. With nothing on the
10 MHz inputs the clock is on reference 0, the board's own oscillator.)

To go back: `sudo de25-fpga select base` and reboot.

### The clocks' references

With a 10 MHz oscillator on pin 3 of a header, the MCTC's clock runs from it (JP1's if
there is one on each header); otherwise from the board's own oscillator. See "The clocks"
in [how-it-works.md](how-it-works.md). The choice is made by
the driver when it loads, and two module parameters change it, in
`/etc/modprobe.d/ptp-jclark-mctc.conf`:

```
options ptp_jclark_mctc clock=1 ref_rate=1
```

- `clock`: the reference of the MCTC's counter. -1 (the default): the first oscillator
  input (pin 3) with 10 MHz present, else 0. 0: the board's own 50 MHz oscillator. 1 to 4:
  JP1 pin 1, JP1 pin 3, JP2 pin 1, JP2 pin 3. A reference that is not
  present or does not lock is not used: the clock goes on reference 0 and `dmesg` says so.
- `ref_rate`: timestamps a second on the 10 MHz inputs' channels (16 to 19), when a program
  enables them: 1 to 1000, a value that divides 10 MHz exactly (1, 2, 4, 5, 8, 10, 16, ...);
  default 1. Another value is refused, with a message, and 1 is used.
  At high rates, a program reading the MCTC's events must keep up with every enabled channel
  or set a channel mask (`PTP_MASK_*`); chrony does so from version 4.6.

Changing them needs the driver loaded again
(`sudo modprobe -r ptp_jclark_mctc && sudo modprobe ptp_jclark_mctc`), which also starts
the clock afresh.

If the MCTC's reference fails while it runs (its cable pulled, say), `dmesg` says
"counter clock failed", and the clock gives no time (its time calls fail with an I/O
error) until the driver is loaded again: it never gives a wrong time.

### The Ethernet port's clock

The Ethernet port's PHC keeps its own clock unless you ask for another. To run it from a
10 MHz input, for better holdover as a PTP grandmaster with a good oscillator there, name
the header pin with the base's setting and reboot; for JP1 pin 3:

```
sudo de25-fpga set eth0-clock jp1-3
sudo reboot
de25-fpga status
```

At boot the base checks the pin once (about 10 MHz there, and its PLL locked) and makes the
port's clock from it. If the pin fails the check, it makes the clock from the board's own
clock instead, and `de25-fpga status` says why. `jp1-1` names JP1 pin 1 instead. To go
back, `sudo de25-fpga set eth0-clock internal` and **power the board off and
on**: a reboot is not enough, since only a cold start clears the switch. This is the base's
setting, not this core's, and it works with the base core too: de25-nano-debian's
how-it-works.md, "eth0's PTP clock from the FPGA", has the details.

### A fixed name for the clock

PTP clocks are numbered in the order their drivers start, so the numbers are not fixed:
with the MCTC's driver loaded at boot the MCTC is usually `/dev/ptp0` and the Ethernet
port's clock `/dev/ptp1`, the other way round from the base core alone. A udev rule
gives the MCTC a fixed name, `/dev/ptp_mctc`. In `/etc/udev/rules.d/80-ptp-mctc.rules`:

```
SUBSYSTEM=="ptp", ATTR{clock_name}=="jclark MCTC", SYMLINK+="ptp_mctc", TAG+="systemd"
```

Then `sudo udevadm control --reload` and `sudo udevadm trigger -s ptp`.

## Use it

Find the clock: `grep . /sys/class/ptp/*/clock_name` lists "jclark MCTC" beside the
Ethernet port's clock.

### Look at timestamps

With `testptp` from the kernel's `tools/testing/selftests/ptp`, eight events from
channel 0 (a PPS on JP1 pin 14):

```
sudo testptp -d /dev/ptp_mctc -i 0 -e 8
```

With a PPS they are one second apart, less the few parts per million by which the board's
oscillator is off. `-X` asks for a hardware cross-timestamp.

### A PPS output

JP2 pin 6 gives a pulse at times of the MCTC's clock. With `testptp`, one a second, at the
start of each second of the clock, high for 100 ms (period and width in nanoseconds):

```
sudo testptp -d /dev/ptp_mctc -i 0 -p 1000000000 -w 100000000
```

and off again with `-p 0`. Without `-w` the pulse is half the period. The period is 1 ms
or more. The pulses are also events on channel 21, so they can be read back as timestamps
(`-i 21 -e 8`): whole seconds of the clock, plus a small constant.

The output follows the clock: it is only as good a PPS as the clock is a clock. Something
must set and steer the MCTC's clock (a servo on one of its inputs, for instance) before its
seconds mean anything.

### chrony

chrony can take the system's time from a PPS on an MCTC channel. It reads the events from
the clock and uses the hardware cross-timestamp to relate the clock to the system. In
`/etc/chrony/conf.d/mctc.conf`, for a PPS on channel 0:

```
refclock PHC /dev/ptp_mctc:extpps:pin=-1 poll 2 refid MCTC
```

`pin=-1` because the clock has no programmable pins; add `channel=N` for another channel.

A PPS gives the second's edge but not which second it is, so chrony needs another source
for that.

- **Normally: the receiver's serial messages, through SatPulse.** `satpulsed` gives chrony
  the time of day from the receiver, and the MCTC's source is locked to that one, which only
  numbers the seconds. chrony uses the MCTC about 15 seconds after it starts, with no
  network:

  ```
  refclock SOCK /var/run/chrony.satpulse.sock poll 0 filter 1 refid GNSS noselect
  refclock PHC /dev/ptp_mctc:extpps:pin=-1 poll 2 refid MCTC lock GNSS
  ```

  For this, `satpulsed` runs without an Ethernet interface (no `interface` line in the
  `[phc]` section of `/etc/satpulse.toml`), so it does not steer the Ethernet port's clock.
- **Without serial data: a network time server.** `iburst` on the server lets chrony
  accept the pulses within seconds of starting; `prefer` on the MCTC's source keeps the
  server from being averaged with it afterwards:

  ```
  server <ntp server> iburst
  refclock PHC /dev/ptp_mctc:extpps:pin=-1 poll 2 refid MCTC prefer
  ```

chrony must not start before the clock exists. With the udev rule above, a drop-in
`/etc/systemd/system/chrony.service.d/wait-ptp-mctc.conf` makes it wait:

```
[Unit]
Wants=dev-ptp_mctc.device
After=dev-ptp_mctc.device
```

Remove both files before going back to the base core. With `mctc.conf` left, chrony fails
to start; with the drop-in left, every boot waits 90 seconds for a device that does not
come before it starts chrony.

Debian's chronyd is killed by its system call filter when it stops with a PHC refclock
that uses `extpps`
([chrony issue 52](https://gitlab.com/chrony/chrony/-/work_items/52)). It happens only at
shutdown and does no other harm.

## If something is wrong

- **`de25-fpga select timing` says the flash has to be written**: the board's flash holds
  another HPS image than the one the core was built for. On a board running the base core
  that does not happen. `sudo de25-fpga status` says what the flash and the card hold.
- **No `ptp` device after `modprobe`**: `dmesg | grep mctc`. "ID ..., not an MCTC" means
  another core is running.
- **A 10 MHz input is not present**: no 10 MHz on that pin, or one more than 0.24% off.
  A pin with nothing connected is not present; one driven by a circuit with no signal at
  its own input may not be reliably either. "Present" tests only the rate of edges; a signal
  that is present but does not lock its PLL is not used either.
- **No events**: the input is not connected, or is held high. Inputs have a pull-up and
  only rising edges count.
- **Messages about missed edges**: edges are arriving faster than they can be read. See
  "Timestamps in 625 ps units" in [how-it-works.md](how-it-works.md).
