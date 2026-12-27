# Installing and using the timing core

These instructions are for a DE25-Nano running [de25-nano-debian](https://github.com/jclark/de25-nano-debian) v0.3.1 or later.
If your board is on an earlier release, update it first following the "Updating" section of de25-nano-debian's `install.md`.
The driver package also needs the base's `linux-headers-de25-nano` package and the kernel it names, which no release of the base has yet:
until one does, build them with a checkout of the base's `main` (its Tasks K and P) and install them first.
There is no release of this repository yet, so you need to build the two Debian packages yourself following [build.md](build.md).
Use a base checkout of v0.4 or later for the FPGA build. If building with
HDLCD, use the [matching kernel and overlay](build.md#choosing-the-base).

## Installation

Copy both packages to the board: `de25-nano-core-timing_<version>_arm64.deb` and `jclark-mctc-dkms_<version>_all.deb`.
Then install them, select the `timing` core, and reboot:

```
sudo apt install ./de25-nano-core-timing_*.deb ./jclark-mctc-dkms_*.deb
sudo de25-fpga select timing
sudo reboot
```

The `de25-nano-core-timing` package holds the FPGA core image and its device tree overlay.
It depends on `de25-nano-hps-image-base`, which a board running the base core already has in flash.
Because the HPS image does not change, `de25-fpga select timing` only updates the core image on the SD card for the next boot and does not write to flash.

The `jclark-mctc-dkms` package holds the source of the `ptp_jclark_mctc` kernel module.
Installing it also installs dkms, gcc, make and `linux-headers-de25-nano`, which brings the headers of the base's newest kernel.
dkms compiles the module for every installed kernel that has its headers, and again for each new one:
when `apt full-upgrade` brings a new kernel, it brings that kernel's headers too, and dkms builds the module for it.
`sudo dkms status` lists the kernels the module is built for.
Linux loads it at boot whenever the `timing` core is active.

**Install core 0.15 and module 0.15 together.** They use [register interface 0.1](interface.md).
Modules 0.13 through 0.14 also support this interface. Module 0.14 lacks the cycle reads, and modules 0.13 through 0.13.2 also lack the skew correction. Cores before 0.14 and modules before 0.13 use a different ID and different counter units. Mixing generations prevents the driver from binding.

After rebooting, check that everything came up:

- `sudo de25-fpga status` should show `timing` as the active core.
- `ls /dev/ttyS[2-4]` should list the three extra serial ports.
- `dmesg` should show the driver finding the timestamp hub, reporting the channel count and frequency, and registering the periodic output:

```
ptp-jclark-mctc 20011000.mctc: counter clock on reference 2 (oscillator input), inputs present 0x2
ptp-jclark-mctc 20011000.mctc: SMTG hub of /soc@0/ethernet@10820000: cross timestamps
ptp-jclark-mctc 20011000.mctc: ptp0: 21 channels (internal 0x100000), rising and falling edges, FIFO 64, 400000000 Hz
ptp-jclark-mctc 20011000.mctc: one periodic output
```

In this example, a 10 MHz oscillator is connected to JP1 pin 3 (reference 2).
With nothing connected to the 10 MHz inputs, the counter runs on reference 0, which is the onboard 50 MHz oscillator.

To go back to the base core, run `sudo de25-fpga select base` and reboot.

### Selecting the clock reference

When the driver loads, it checks for a 10 MHz signal on the oscillator inputs (JP1 pin 3, then JP2 pin 3) and clocks the MCTC counter from the first one it finds.
If neither is present, it uses the onboard 50 MHz oscillator (reference 0).
See [Clocking and 10 MHz references](how-it-works.md#clocking-and-10-mhz-references) for how reference detection and switching work.

You can change this behaviour with module parameters in `/etc/modprobe.d/ptp-jclark-mctc.conf`:

```
options ptp_jclark_mctc clock=1 ref_rate=1
```

- `clock`: selects the reference for the MCTC counter.
  `-1` (the default) uses the first oscillator input (pin 3) with a 10 MHz signal present, or `0` if none is present.
  `0` selects the onboard 50 MHz oscillator.
  `1` to `4` select JP1 pin 1, JP1 pin 3, JP2 pin 1 and JP2 pin 3.
  If the requested reference is absent or fails to lock, the driver uses reference 0 instead and logs a message in `dmesg`.
- `ref_rate`: sets how many timestamps per second are taken on the 10 MHz input channels (channels 16 to 19) when enabled by a program.
  Valid values are integers from 1 to 1000 that divide 10 MHz exactly (1, 2, 4, 5, 8, 10, 16, and so on); the default is 1.
  Any other value is rejected with a log message and the driver uses 1 instead.
  At higher rates, a program reading events from the MCTC must keep up with every enabled channel or set a channel mask (`PTP_MASK_*`); chrony supports this from version 4.6.

Changes to module parameters require reloading the driver:

```
sudo modprobe -r ptp_jclark_mctc && sudo modprobe ptp_jclark_mctc
```

Reloading the driver also resets the MCTC's software clock state.

If the active reference fails while the driver is running (for example, if the cable is unplugged), the driver logs `counter clock failed` in `dmesg`.
From then on, all time and timestamp calls fail with `-EIO` until the driver is reloaded, so the clock never returns a wrong time.

### Clocking the Ethernet PHC

The Ethernet PHC (`EMAC0`'s PHC, the PTP hardware clock of the board's Ethernet port) keeps its default clock unless you configure another one.
If you have a good 10 MHz oscillator on a header pin, you can clock the Ethernet PHC from it for better holdover as a PTP grandmaster.
Use `de25-fpga` to name the header pin and reboot; for JP1 pin 3:

```
sudo de25-fpga set emac0-clock jp1-3
sudo reboot
de25-fpga status
```

Use `jp1-1` to select JP1 pin 1 instead.
At boot, the base design checks the selected pin once (for a 10 MHz signal and PLL lock) and derives the Ethernet PHC's clock from it.
If the check fails, it falls back to the onboard clock and `de25-fpga status` says why.

To switch back to the internal clock, run `sudo de25-fpga set emac0-clock internal` and reboot.
The hardware clock switch is cleared only by a cold reset; an ordinary reboot is a cold reset on the DE25-Nano (as is a power cycle), whereas a warm reset is not.
This setting belongs to de25-nano-debian and works with the base core as well; see "EMAC0's PTP clock from the FPGA" in de25-nano-debian's `how-it-works.md` for details.

### Giving the MCTC a fixed device name

Linux numbers `/dev/ptpN` devices in the order their drivers start.
With `ptp_jclark_mctc` loaded at boot, the MCTC is usually `/dev/ptp0` and the Ethernet PHC is `/dev/ptp1`, the opposite of the base core.
To give the MCTC a fixed device path at `/dev/ptp_mctc`, create `/etc/udev/rules.d/80-ptp-mctc.rules`:

```
SUBSYSTEM=="ptp", ATTR{clock_name}=="jclark MCTC", SYMLINK+="ptp_mctc", TAG+="systemd"
```

Then reload udev and trigger the rule:

```
sudo udevadm control --reload
sudo udevadm trigger -s ptp
```

## Usage

To list the PTP clocks and their names:

```
grep . /sys/class/ptp/*/clock_name
```

This lists `jclark MCTC` alongside the Ethernet PHC.

### Bin calibration

Each channel divides the 2.5 ns counter period into four intervals called bins.
The driver measures the bin widths and stores their centres once when it loads, normally at boot.
It does not repeat the measurement on a timer or in response to temperature changes.
For a particularly sensitive experiment, let the board warm up and recalibrate the inputs you plan to use before enabling them.

Each of the 21 channels has a writable sysfs file under `bin_centers` on the MCTC platform device.
The driver uses **decimal nanoseconds**. To reuse a table saved in integer picoseconds, divide each value by 1000 and include a decimal point in every value.
Scripts for modules 0.9 and 0.10 also need to change the directory name from `calibration` to `bin_centers`.
For example, to read the table for channel 8, calibrate that channel and save the new table:

```
table=/sys/bus/platform/devices/20011000.mctc/bin_centers/channel8
cat "$table"
echo calibrate | sudo tee "$table" >/dev/null
cat "$table" | tee channel8.ns
```

The channel must be idle for the burst. If it is timestamping either edge or another calibration is running, the write returns `Device or resource busy`.
No cable or signal is needed. The write waits for the burst to finish.
Other inputs, including the source of the counter clock, keep working.

The file gives the four bin centres relative to the start of the counter period.
Saving and restoring the file preserves the exact values used for timestamping.
If the initial measurement fails for a channel, the driver logs a warning and uses `0.3125 0.9375 1.5625 2.1875` for that channel, corresponding to four equal bins.
The driver keeps tables in memory until it is unloaded. Reloading it measures all channels again.
To restore a saved table for the same channel, board and FPGA image:

```
sudo tee "$table" < channel8.ns >/dev/null
```

Supply one line of four decimal numbers separated by spaces or tabs, for example `0.276 0.866 1.548 2.209`.
Each must have a digit before the point and one to ten digits after it. A leading `+` is optional.
After rounding to the nearest multiple of 2⁻³² ns, the centres must be in nondecreasing order, at least 0.0 and less than 2.5 ns.
Consecutive empty bins can give identical centres.
Disable timestamping on that channel before replacing a table. Each event uses the table in effect when the driver processes it.
An invalid write or failed measurement leaves the table unchanged.
[Bin calibration](how-it-works.md#bin-calibration) corrects the spacing within a period. It leaves [skew between inputs](how-it-works.md#skew-calibration) unchanged.

### Input skew

The module starts with zero skew on every channel. To use the [Quartus estimates](how-it-works.md#skew-calibration),
copy `skew.ns` and `load-skew.sh` from the same build's `fpga/out/` to
one directory on the board. After booting that image, before enabling inputs, run

```
sudo sh ./load-skew.sh
```

The script checks the SHA-256 of `/boot/firmware/fpga.rbf` against the table.
This is the file selected for boot. If you have changed it since booting,
wait until the selected image is running. The script writes channels 0–19
and leaves internal channel 20 alone. If a write fails it tries to restore
the earlier values. Repeat after each driver reload or reboot.

Each `skew/channelN` holds a signed decimal number of nanoseconds, with
one to ten digits after the point. A positive value means the input reports
late. For example, to move channel 8's timestamps earlier by 1.375 ns at
the nominal clock rate, disable timestamping on that channel and run

```
skew=/sys/bus/platform/devices/20011000.mctc/skew/channel8
echo 1.375 | sudo tee "$skew" >/dev/null
cat "$skew"
```

Each write replaces the previous value. Write `0.0` to remove the correction.
Changing skew while the channel is enabled or being calibrated returns
`Device or resource busy`. Recalibrating the bins preserves skew.
Both stock and fractional PTP timestamps use the correction.

### Reading timestamps

The driver reports the same rounded nanoseconds on stock and patched kernels.
With the [fractional PTP patch](https://github.com/jclark/linux/commit/23169f571cbec129255518d07ab93bf2ffd55608),
request `PTP_TIMESTAMP_FRAC` using `PTP_EXTTS_REQUEST2`. After a successful request,
add `t.nsec_frac / 2³²` ns to the event time to recover its fractional part.

With `testptp` (from the Linux kernel's `tools/testing/selftests/ptp`), you can capture eight rising-edge events on channel 0 (JP1 pin 14):

```
sudo testptp -d /dev/ptp_mctc -i 0 -e 8
```

With a PPS connected, consecutive timestamps are one second apart, differing by the frequency offset of the onboard oscillator (a few parts per million).
Pass `-X` to request a hardware cross-timestamp against the system clock.
Pass `-E 2` to timestamp falling edges instead, or `-E 3` for both edges.

### Generating a PPS output

JP2 pin 6 outputs a pulse at times of the MCTC clock.
To generate one pulse per second starting on each whole second, high for 100 ms (arguments are in nanoseconds):

```
sudo testptp -d /dev/ptp_mctc -i 0 -p 1000000000 -w 100000000
```

Pass `-p 0` to turn the output off again.
Without `-w`, the pulse width defaults to half the period.
The minimum period is 1 ms.

To read the pulses back, connect JP2 pin 6 to an input pin with a jumper wire and read that channel, for example `-i 8 -e 8` for JP2 pin 14.
With `-E 3` the falling edges are timestamped too, which shows the pulse width.
The timestamps fall on whole seconds of the MCTC clock plus a small constant delay (see [Measuring outputs against inputs](wiring.md#measuring-outputs-against-inputs)).

Because the output follows the MCTC clock, it is only a true PPS once something sets and steers the MCTC clock, such as a servo locked to one of its inputs.

### Using chrony

chrony can synchronize the Linux system clock from a PPS on an MCTC channel.
It reads external timestamp events from the MCTC and uses hardware cross-timestamping (`PTP_SYS_OFFSET_PRECISE`) to relate the MCTC clock to the system clock.

For a PPS on channel 0, create `/etc/chrony/conf.d/mctc.conf`:

```
refclock PHC /dev/ptp_mctc:extpps:pin=-1 poll 2 refid MCTC
```

`pin=-1` is required because the MCTC has no programmable pins.
Add `channel=N` to use a channel other than 0.

A PPS gives the start of each second, but not which second it is, so chrony needs another source to number the seconds.
There are two common ways to provide this.

With a GNSS receiver connected over serial, run `satpulsed` to send time-of-day samples to chrony over its SOCK socket, and lock the MCTC refclock to it:

```
refclock SOCK /var/run/chrony.satpulse.sock poll 0 filter 1 refid GNSS noselect
refclock PHC /dev/ptp_mctc:extpps:pin=-1 poll 2 refid MCTC lock GNSS
```

In this setup, omit the `interface` key from the `[phc]` section of `/etc/satpulse.toml` so that `satpulsed` does not also try to steer the Ethernet PHC.
chrony starts using the MCTC about 15 seconds after startup, with no network connection needed.

Without serial data from the receiver, you can use an NTP server instead:

```
server <ntp server> iburst
refclock PHC /dev/ptp_mctc:extpps:pin=-1 poll 2 refid MCTC prefer
```

`iburst` lets chrony accept the pulses within a few seconds of starting, and `prefer` keeps chrony from averaging the network server with the MCTC afterwards.

chrony must wait until `/dev/ptp_mctc` exists before starting.
With the udev rule above in place, create a systemd drop-in at `/etc/systemd/system/chrony.service.d/wait-ptp-mctc.conf`:

```
[Unit]
Wants=dev-ptp_mctc.device
After=dev-ptp_mctc.device
```

Before switching back to the base core, remove both `/etc/chrony/conf.d/mctc.conf` and `/etc/systemd/system/chrony.service.d/wait-ptp-mctc.conf`.
If you leave `mctc.conf`, chrony fails to start.
If you leave the systemd drop-in, every boot waits 90 seconds for a device that does not appear before starting chrony.

On Debian, `chronyd` is killed by its system call filter when it stops with a PHC refclock that uses `extpps` ([chrony issue 52](https://gitlab.com/chrony/chrony/-/work_items/52)).
This happens only at shutdown and causes no other harm.

## Troubleshooting

### `de25-fpga select timing` says the flash must be written

The HPS image in the board's flash is not the one the `timing` core was built for.
This does not happen on a board running the base core.
Run `sudo de25-fpga status` to see what is in flash and on the SD card.

### `modprobe` cannot find `ptp_jclark_mctc`

dkms builds the module only for kernels whose headers are installed.
Run `sudo dkms status`: if the running kernel is not listed, install `linux-headers-$(uname -r)`, and dkms builds the module for it.

### No `/dev/ptp*` device appears after `modprobe`

Run `dmesg | grep mctc`.
A message saying `ID ..., not an MCTC` means a different core (such as the base core) is running.

### A 10 MHz input is reported as not present

Either no 10 MHz signal is reaching the pin, or its frequency is more than 0.24% off 10 MHz.
An unconnected pin is reported as not present; a pin driven by a circuit with no signal at its own input may not be reported reliably either.
Presence detection tests only the edge rate, so a signal that passes the rate check is still rejected if it does not lock the PLL.

### No events are received on a channel

Check that the input is connected and not held high.
All inputs have internal pull-ups, and timestamp rising edges unless a program asks for falling edges or both.

### Kernel log messages about missed edges

Edges are arriving faster than they can be read from the FIFO.
See [Timestamps and 625 ps resolution](how-it-works.md#timestamps-and-625-ps-resolution) for the rate limits.
