# Skew calibration

`skew.py` measures the [skew](../how-it-works.md#skew-calibration) of the MCTC's external timestamp inputs.
It runs on the board and shows a web page that guides you in connecting a jumper to one pin after another.
The result is a file of corrections that you can load into the driver.

It needs Python 3 and nothing outside Python's standard library.
The de25-nano-debian image does not include Python: install it with `sudo apt install python3`.
The kernel must have the [fractional PTP patch](../install.md#reading-timestamps).

## Running a calibration

You need one jumper with a female socket on each end (a Dupont wire), about 20 cm long.
One end stays on JP1 pin 6. The other goes on each input in turn.

The Ethernet PHC and the MCTC counter must run from different oscillators, so that the edges move through the counter's tick.
With nothing connected, both run from the same crystal on the board and the program cannot calibrate.
Connect a 10 MHz oscillator to JP1 pin 3: the MCTC [uses it by default](../install.md#selecting-the-clock-reference), while the Ethernet PHC [stays on the board's crystal](../install.md#clocking-the-ethernet-phc) unless you have changed that.

Copy this directory to the board and run

```
sudo ./skew.py
```

It prints the addresses to open in a browser, on port 8080. By default any machine on the local network can connect, including a phone.
There is no password, so use `--bind 127.0.0.1` on a network you do not trust.
Turn the drawing until it matches the board in front of you, then follow the steps.
The program sees which input the signal arrives at. It tells you if the jumper is on the wrong pin and starts measuring when it is on the right one.

`--dry-run` simulates the board, on any computer and without root. There is no real jumper: click a pin on the drawing to connect a pretend one there.
Run `./skew.py --help` for the other options.

The program takes over JP1 pin 6, the Ethernet PHC's periodic output 1, and turns that output off when it ends.
Restart any program that generates a PPS there.
Inputs that another program has enabled are left alone and cannot be measured.

## Calibration file

The file is saved in the current directory and can be downloaded from the page. To apply it, stop any program using the inputs and run

```
sudo ./skew.py load FILE
```

Each `channelN` line is the skew in nanoseconds, in the form that [`channelN/skew`](../install.md#input-skew) takes.
The values are for rising edges.
Load the file again after each reboot or driver reload.
It applies to one board and one FPGA image, and `load` refuses a file made with another image.

## Method

The Ethernet PHC generates a square wave of about 500 Hz on JP1 pin 6.
The jumper takes it to one input at a time, and channel 20 timestamps the same edges inside the FPGA.
The mean difference between the two is the delay of that path. Subtracting the reference input's mean leaves the skew, since the output, the jumper and channel 20 are common to all.
Only rising edges are timed. The delay of a falling edge depends much more on the cable, and the [bin calibration](../how-it-works.md#bin-calibration) counts rising edges.
The reference is measured again at the end. The skew is taken from the mean of its two measurements, and their difference shows how repeatable the numbers are.

Rounding to the sampler's bins averages out only if the edges fall evenly over the whole 2.5 ns tick.
The program chooses an output period that achieves this and checks it in every measurement.
It also checks for missing edges and for a delay that varies or shifts, which usually means a loose contact.

## Front ends

The web page is one front end. Everything else is in the `skewcal` package and knows nothing about it.

| Module | Purpose |
|---|---|
| `session.py` | The procedure. `Session.state()` returns all there is to show, as plain data. `Session.submit()` carries out a command. |
| `guide.py` | The current step in words |
| `layout.py` | Positions and functions of the pins, and the parts to draw |
| `measure.py`, `calfile.py` | Arithmetic and the calibration file |
| `ptp.py`, `sim.py` | The real and the simulated board |
| `web.py`, `static/` | The web front end |

A terminal or desktop program can use `Session` directly, in place of the call to `web.serve()` in `skew.py`.
It can also run on another machine and use the JSON interface described at the top of `web.py`.

`python3 test_skew.py` runs the whole procedure on the simulated board without a front end, and checks `layout.py` against the tables in [wiring.md](../wiring.md).
