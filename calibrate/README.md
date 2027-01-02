# Skew calibration

`mctc-skew` measures the [skew](../doc/how-it-works.md#skew-calibration) of the MCTC's external timestamp inputs.
It runs on the board and shows a web page that guides you in connecting a jumper to one pin after another.
The result is a file of corrections that you can load into the driver.

For the Tang Mega 138K use the [Dock guide](../board/tang-mega/README.md#guided-calibration).
The regular image uses J13 pin 14 for J9 and J13. The
[mixed image](../board/tang-mega/osides/README.md) uses J13 pin 4 for J8 and J9.
Channel 10 reads the output back. A stock kernel can use the offline PCI reader.
The wiring and installation instructions below are for the DE25-Nano.

The fractional PTP reader needs Python 3 and nothing outside its standard library.
The de25-nano-debian image does not include Python: install it with `sudo apt install python3`.
The kernel must have the [fractional PTP patch](../doc/install.md#reading-timestamps).

## Running a calibration

Use one Dupont jumper, 10–20 cm long, with a female socket on each end.
Leave one end on **JP2 pin 40**, the corner pin in the outer row at the ADC end.
Move the other end to each input in turn. Disconnect other signals from those inputs and leave any 50 Ω termination off.
Core 0.18 with driver 0.17 or later uses the FPGA's ring oscillator, so you can leave the 10 MHz inputs empty.

The program is one file. [Build it](../doc/build.md#calibration-program) on your computer and copy it to the machine with the MCTC:

```
calibrate/build.sh
scp build/calibrate/mctc-skew MACHINE:
```

On that machine, run

```
sudo ./mctc-skew
```

It prints the addresses to open in a browser, on port 8080. By default any machine on the local network can connect, including a phone.
There is no password, so use `--bind 127.0.0.1` on a network you do not trust.
Turn the drawing until it matches the board in front of you, then follow the steps.
The program sees which input the signal arrives at. It tells you if the jumper is on the wrong pin and starts measuring when it is on the right one.

`--dry-run` simulates the board, on any computer and without root. There is no real jumper: click a pin on the drawing to connect a pretend one there.
Run `./mctc-skew --help` for the other options.

The program leaves busy inputs alone and needs channel 20 free. Stop the calibration on the page or press Ctrl-C in the terminal when finished.
Closing the browser leaves the program running. After a crash, first make sure nobody is using channels 0–15 or 20.
Then restart with `--reclaim`. Starting a calibration with this option disables capture on all those channels and clears any previous ring selection.

## Signal sources

The page shows which pin to use. By default the program selects the ring when the driver offers it and falls back to Ethernet on older systems.

| Option | Fixed end | Signal |
|---|---|---|
| `--source ring` | JP2 pin 40 | Divided ring oscillator with a varying division ratio |
| `--source fixed` | JP2 pin 40 | Same oscillator divided by 131072 for comparison |
| `--source ethernet` | JP1 pin 6 | Ethernet PHC periodic output 1, about 500 Hz |

For Ethernet the two clocks must run from different oscillators. For example, connect a 10 MHz oscillator to JP1 pin 3.
The MCTC [uses it by default](../doc/install.md#selecting-the-clock-reference) while the [Ethernet PHC](../doc/install.md#clocking-the-ethernet-phc) stays on the board crystal.
This method takes over the Ethernet output and turns it off at the end. Restart any program generating a PPS there.
The ring methods leave both periodic outputs alone.

## Calibration file

The file is saved in the current directory and can be downloaded from the page. To apply it, stop any program using the inputs and run

```
sudo ./mctc-skew load FILE
```

Each `channelN` line is the skew in nanoseconds, in the form that [`channelN/skew`](../doc/install.md#input-skew) takes.
The values are for rising edges.
Load the file again after each reboot or driver reload.
It applies to one board and one FPGA image, and `load` refuses a file made with another image.

## Method

The jumper carries the signal to one input at a time, and an internal channel timestamps the same edges inside the FPGA.
The mean difference between the two is the delay of that path. Subtracting the reference input's mean leaves the skew, since the output, the jumper and the internal channel are common to all.
Only rising edges are timed. The delay of a falling edge depends much more on the cable, and the [bin calibration](../doc/how-it-works.md#bin-calibration) counts rising edges.
The reference is measured again at the end. The skew is taken from the mean of its two measurements, and their difference shows how repeatable the numbers are.

Rounding to the sampler's bins averages out only if the edges fall evenly over the whole tick (2.5 ns on the DE25-Nano, 10 ns on the Dock).
The program measures the pulse rate on the internal channel and checks the distribution of paired edges against both channels' calibrated bin widths.
It collects more edges if coverage is poor. For Ethernet it chooses a period and checks the phase step as well.
Even bin counts cannot rule out a bias within bins. The [accuracy checks](../plan/skew-calibration.md#accuracy-checks) compare the sources on the same FPGA image.
It also checks for missing edges and for a delay that varies or shifts, which usually means a loose contact.

## Front ends

The web page is one front end. Everything else is in the `skewcal` package and knows nothing about it.

| Module | Purpose |
|---|---|
| `session.py` | The procedure. `Session.state()` returns all there is to show, as plain data. `Session.submit()` carries out a command. |
| `guide.py` | The current step in words |
| `measure.py`, `calfile.py` | Arithmetic and the calibration file |
| `ptp.py`, `sim.py` | The real and the simulated MCTC: events, bin tables, skew and the signal source |
| `board.py`, `boards/` | What a board's description contains, and finding the descriptions |
| `web.py`, `static/` | The web front end. `board.js` draws any board from its description. |

A terminal or desktop program can use `Session` directly, in place of the call to `web.serve()` in `skew.py`.
It can also run on another machine and use the JSON interface described at the top of `web.py`.

## Boards

Each board has a description in that board's directory, such as [`de25_nano.py`](../board/de25-nano/calibrate/de25_nano.py).
It defines `BOARD`, with the inputs, pins, signal sources, drawing and instructions.
`skewcal.boards` looks for these modules in `board/*/calibrate/` and beside itself, where `build.sh` puts them. `mctc-skew` is a zip archive of `skew.py`, `skewcal` and every board's module, which Python runs without unpacking.

On real hardware the program follows `/dev/ptp_mctc` to its device and asks each board whether the device is its own.
It takes the counter rate from the image metadata. A dry run simulates the DE25-Nano unless you name another board after `--dry-run`.

## Tests

| Command | Purpose |
|---|---|
| `python3 test_skew.py` | The procedure on simulated boards, without a front end |
| `python3 ../board/de25-nano/calibrate/test_de25_nano.py` | The DE25-Nano's description against [wiring.md](../board/de25-nano/doc/wiring.md), its sources and saved files |
| `node test_browser.mjs` | The whole procedure in Chrome. Needs Node 22 or later. |
| `node test_browser.mjs python3 testing/skew_testboard.py --dry-run testboard` | The same with an invented board |

For the Dock run `python3 ../board/tang-mega/calibrate/test_dock.py` and `node test_browser.mjs python3 skew.py --dry-run tang-mega-138k`.

The invented board has different connectors, channel numbers, tick and bins, to show that the shared code does not depend on the DE25-Nano.
