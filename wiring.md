# Wiring

What is on the two 40-pin headers with this core loaded, and how to connect GNSS
receivers to it.

## Rules

- **All signal pins are 3.3 V.** Do not connect a 5 V signal to any of them. The 5 V pin is a
  supply only.
- A receiver's **TX goes to an RX pin** here, and its RX to a TX pin.
- Inputs have a weak pull-up, so an unconnected input reads high and gives no events.
- The signal pins do what this page says only while this core is loaded. With no core
  loaded (before U-Boot loads it, or if it is refused) they are not driven.
- Supply limits, from Terasic's manual: 5 V up to 1 A and 3.3 V up to 1.5 A per header.

## Finding the pins

JP1 (GPIO 0) is the header along the edge of the board with the DC jack and the USB-C
sockets; "GPIO_0" is printed beside it. Its pin 1 is at the DC-jack end, in the row towards
the middle of the board; on the underside its pad is the square one. JP2 (GPIO 1) is along
the opposite edge, turned half a turn: its pin 1 is at the end with the switches, again in
the inner row.

On both headers the odd pins are the inner row and the even pins the row at the board's
edge; pin 2 faces pin 1, pin 4 faces pin 3, and so on. On a 40-way ribbon cable, conductor
n is pin n.

The power pins are not where a Raspberry Pi has them: 5 V is pin 11, 3.3 V is pin 29, and
the grounds are pins 12 and 30. A Raspberry Pi add-on board does not fit.

## JP1

Each row of the table is a pair of facing pins. "Channel n" is the MCTC's timestamp
channel n.

| Inner row | Pin | Pin | Edge row |
|---|---|---|---|
| **10 MHz in** (external input), channel 16 | 1 | 2 | fake ground |
| **10 MHz in** (oscillator input), channel 17 | 3 | 4 | fake ground |
| fake ground | 5 | 6 | **PPS out**: the Ethernet PHC's periodic output (also channel 20, inside the FPGA) |
| free | 7 | 8 | UART TX, `/dev/ttyS1` |
| free | 9 | 10 | UART RX, `/dev/ttyS1` |
| **5 V** | 11 | 12 | **GND** |
| fake ground | 13 | 14 | **Channel 0**; also the Ethernet PHC's timestamp input |
| fake ground | 15 | 16 | **Channel 1** |
| fake ground | 17 | 18 | **Channel 2** |
| fake ground | 19 | 20 | **Channel 3** |
| fake ground | 21 | 22 | **Channel 4** |
| fake ground | 23 | 24 | **Channel 5** |
| fake ground | 25 | 26 | **Channel 6** |
| fake ground | 27 | 28 | **Channel 7** |
| **3.3 V** | 29 | 30 | **GND** |
| free | 31 | 32 | UART TX, `/dev/ttyS2` |
| SPI SCLK (SPI master 0) | 33 | 34 | UART RX, `/dev/ttyS2` |
| SPI MOSI | 35 | 36 | I2C SCL (`10c02a00.i2c`) |
| SPI MISO | 37 | 38 | I2C SDA |
| SPI CE0 | 39 | 40 | SPI CE1 |

## JP2

| Inner row | Pin | Pin | Edge row |
|---|---|---|---|
| **10 MHz in** (external input), channel 18 | 1 | 2 | fake ground |
| **10 MHz in** (oscillator input), channel 19 | 3 | 4 | fake ground |
| fake ground | 5 | 6 | **PPS out**: the MCTC's periodic output (also channel 21, inside the FPGA) |
| free | 7 | 8 | UART TX, `/dev/ttyS3` |
| free | 9 | 10 | UART RX, `/dev/ttyS3` |
| **5 V** | 11 | 12 | **GND** |
| fake ground | 13 | 14 | **Channel 8** |
| fake ground | 15 | 16 | **Channel 9** |
| fake ground | 17 | 18 | **Channel 10** |
| fake ground | 19 | 20 | **Channel 11** |
| fake ground | 21 | 22 | **Channel 12** |
| fake ground | 23 | 24 | **Channel 13** |
| fake ground | 25 | 26 | **Channel 14** |
| fake ground | 27 | 28 | **Channel 15** |
| **3.3 V** | 29 | 30 | **GND** |
| free | 31 | 32 | UART TX, `/dev/ttyS4` |
| SPI SCLK (SPI master 1) | 33 | 34 | UART RX, `/dev/ttyS4` |
| SPI MOSI | 35 | 36 | I2C SCL (`10c02b00.i2c`) |
| SPI MISO | 37 | 38 | I2C SDA |
| SPI CE0 | 39 | 40 | SPI CE1 |

What the words mean:

- **Fake ground**: an FPGA output driven low. It gives each timestamp input a return wire
  beside it, which matters for fast edges on a ribbon cable or on separate jumper wires. It
  is not a supply ground: take a receiver's supply current through pin 12 or 30. Connecting
  a fake ground to ground is harmless; never connect one to a supply.
- **10 MHz in**: pins 1 and 3 of each header are the base's 10 MHz inputs, for a 10 MHz
  signal at 3.3 V logic levels with a duty cycle near 50%; pins 2 and 4, facing them, are
  returns the base drives low. Pin 3 is meant for an oscillator that runs whenever it is
  fitted (the driver uses one by default if it finds it), pin 1 for an external reference
  that may come and go. They are inputs only, with weak pull-ups, so nothing toggles there
  with nothing connected, and nothing needs to be: the counter then runs from the board's
  own oscillator. Each can be the reference of the MCTC's counter
  clock, and each is an MCTC channel that timestamps every Nth edge (once a second by
  default), not every edge. See "The clocks" in [how-it-works.md](how-it-works.md). The
  base can also run the Ethernet PHC from one of them, if asked (install.md, "The Ethernet
  port's clock").
- **Free**: not connected in this design.
- The serial ports have fixed names. I2C buses and PTP clocks do not: Linux numbers them
  in the order their drivers start. The bus number of an I2C controller is in
  `/sys/bus/platform/devices/<address>.i2c/`, as a directory `i2c-<number>`; for the MCTC's
  clock see [install.md](install.md).

The pins that the base core also has are in the same places with the same functions: on
JP1 pins 6, 8, 10, 14 and 33 to 40, on JP2 pins 33 to 40. Wiring made for the base core
stays as it is.

## The channels

| Channel | Pin | |
|---|---|---|
| 0 | JP1 pin 14 | Shared with the Ethernet PHC's timestamp input (its `extts` channel 1), so one PPS wired here is timestamped by both clocks |
| 1 to 7 | JP1 pins 16, 18, 20, 22, 24, 26, 28 | |
| 8 to 15 | JP2 pins 14, 16, 18, 20, 22, 24, 26, 28 | |
| 16, 17 | JP1 pins 1, 3 | The 10 MHz inputs (external, oscillator): every Nth edge, once a second by default |
| 18, 19 | JP2 pins 1, 3 | The same on JP2 |
| 20 | none | Internal: the Ethernet PHC's periodic output, as it leaves for JP1 pin 6 |
| 21 | none | Internal: the MCTC's periodic output, as it leaves for JP2 pin 6 |

Only rising edges are timestamped.

## Connecting a GNSS receiver

A receiver needs five wires: supply, ground, PPS, and the two serial lines. The layout has
four places where those five are next to each other, two for receivers supplied with 5 V
and two for 3.3 V:

| Block | Supply | Ground | PPS | Board TX (to receiver RX) | Board RX (from receiver TX) | Serial port | Channel |
|---|---|---|---|---|---|---|---|
| JP1, 5 V | pin 11 | pin 12 | pin 14 | pin 8 | pin 10 | `/dev/ttyS1` | 0 |
| JP1, 3.3 V | pin 29 | pin 30 | pin 28 | pin 32 | pin 34 | `/dev/ttyS2` | 7 |
| JP2, 5 V | pin 11 | pin 12 | pin 14 | pin 8 | pin 10 | `/dev/ttyS3` | 8 |
| JP2, 3.3 V | pin 29 | pin 30 | pin 28 | pin 32 | pin 34 | `/dev/ttyS4` | 15 |

In each block the PPS pin is next to the real ground pin.

A receiver supplied from the 5 V pin must still have 3.3 V signals. Most receiver modules
on breakout boards with a 5 V input do; check before connecting.

The first receiver belongs on the JP1 5 V block: its PPS then also reaches the Ethernet
PHC, which is what SatPulse and the base's set-up use, and its serial port is the SoC's own
UART, as on the base core.

### More PPS signals

The other twelve inputs (channels 1 to 6 and 9 to 14) take a PPS each, with the fake ground
on the facing pin as its return: signal on the even pin, return on the odd pin beside it.
For a coaxial PPS, the centre goes to the even pin and the shield to the odd one, and the
source's ground must also reach a real ground pin somewhere.

A PPS from equipment with its own mains supply joins that equipment's ground to the
board's. If the board is otherwise floating, expect to see mains-related disturbance on
the PPS lines when that connection is poor.

## The PPS outputs

Pin 6 of each header is an output, with a fake ground on pin 5 beside it.

- **JP1 pin 6** is the Ethernet PHC's periodic output, as on the base core.
- **JP2 pin 6** is the MCTC's periodic output: a pulse at times of the MCTC's clock, set
  through its PHC (period, start or phase, and pulse width: see
  [install.md](install.md)). It is low until a program asks for it. Its edges are on a
  2.5 ns grid.

### Checking the outputs against the inputs

A jumper from pin 6 of either header to any input lets the MCTC timestamp that output on a
pin. Channels 20 and 21 timestamp the same two signals inside the FPGA, so the difference
between an output's channel and the input is the delay of the output pin, the jumper and
the input pin.

## Not wired by this design

- A 10 MHz signal on an ordinary input (not pin 1 or 3) would give ten million events a
  second, which the event queue cannot carry.
- There is no input protection on the board's header pins beyond what the FPGA has. For
  wires that leave the bench, put a series resistor of a few tens of ohms and an ESD diode
  at each input.
