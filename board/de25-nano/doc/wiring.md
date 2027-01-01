# Wiring

This page describes the pinouts of the two 40-pin GPIO headers when the `timing` core is loaded, and how to connect GNSS receivers and PPS sources to the board.

## Electrical notes

All signal pins use 3.3 V logic levels.
Do not connect a 5 V signal to any signal pin; the 5 V pins are for power supply only.

When connecting a GNSS receiver, the UART connection is crossed: connect the receiver's TX to a board RX pin, and the receiver's RX to a board TX pin.

All timestamping inputs have weak internal pull-ups.
An unconnected input reads high and produces no events.

The pin assignments on this page apply only while the `timing` core is loaded.
Before U-Boot loads the core, or if the core fails to load, these pins are not driven.

According to Terasic's manual, each header can supply up to 1 A on 5 V and up to 1.5 A on 3.3 V.

## Header layout

JP1 (`GPIO_0`) runs along the edge of the board with the DC power jack and USB-C sockets, with `GPIO_0` printed beside it.
Pin 1 is at the DC-jack end in the inner row towards the middle of the board; on the underside its pad is square.
JP2 (`GPIO_1`) runs along the opposite edge rotated by 180 degrees, so its pin 1 is at the end with the switches, again in the inner row.

On both headers, odd pins are in the inner row and even pins are in the outer row along the board edge.
Pin 2 faces pin 1, pin 4 faces pin 3, and so on.
On a 40-way ribbon cable, conductor N is pin N.

The power pins are not in the Raspberry Pi positions: 5 V is on pin 11, 3.3 V is on pin 29, and the real ground pins are pins 12 and 30.
A Raspberry Pi add-on board will not fit.

## JP1

Each row shows a facing pair of pins.
"Channel N" is MCTC timestamping channel N.
The "Ethernet PHC" is the PTP hardware clock of the board's Ethernet port (`EMAC0`'s PHC).

| Inner row | Pin | Pin | Edge row |
|---|---|---|---|
| 10 MHz in (external input), channel 16 | 1 | 2 | fake ground |
| 10 MHz in (oscillator input), channel 17 | 3 | 4 | fake ground |
| fake ground | 5 | 6 | PPS out: the Ethernet PHC's periodic output (normally internal channel 20) |
| free | 7 | 8 | UART TX, `/dev/ttyS1` |
| free | 9 | 10 | UART RX, `/dev/ttyS1` |
| **5 V** | 11 | 12 | **GND** |
| fake ground | 13 | 14 | Channel 0 (also the Ethernet PHC's timestamp input) |
| fake ground | 15 | 16 | Channel 1 |
| fake ground | 17 | 18 | Channel 2 |
| fake ground | 19 | 20 | Channel 3 |
| fake ground | 21 | 22 | Channel 4 |
| fake ground | 23 | 24 | Channel 5 |
| fake ground | 25 | 26 | Channel 6 |
| fake ground | 27 | 28 | Channel 7 |
| **3.3 V** | 29 | 30 | **GND** |
| free | 31 | 32 | UART TX, `/dev/ttyS2` |
| free | 33 | 34 | UART RX, `/dev/ttyS2` |
| free | 35 | 36 | I2C SCL (`10c02a00.i2c`) |
| free | 37 | 38 | I2C SDA |
| free | 39 | 40 | free |

## JP2

| Inner row | Pin | Pin | Edge row |
|---|---|---|---|
| 10 MHz in (external input), channel 18 | 1 | 2 | fake ground |
| 10 MHz in (oscillator input), channel 19 | 3 | 4 | fake ground |
| fake ground | 5 | 6 | PPS out: MCTC periodic output |
| free | 7 | 8 | UART TX, `/dev/ttyS3` |
| free | 9 | 10 | UART RX, `/dev/ttyS3` |
| **5 V** | 11 | 12 | **GND** |
| fake ground | 13 | 14 | Channel 8 |
| fake ground | 15 | 16 | Channel 9 |
| fake ground | 17 | 18 | Channel 10 |
| fake ground | 19 | 20 | Channel 11 |
| fake ground | 21 | 22 | Channel 12 |
| fake ground | 23 | 24 | Channel 13 |
| fake ground | 25 | 26 | Channel 14 |
| fake ground | 27 | 28 | Channel 15 |
| **3.3 V** | 29 | 30 | **GND** |
| free | 31 | 32 | UART TX, `/dev/ttyS4` |
| free | 33 | 34 | UART RX, `/dev/ttyS4` |
| free | 35 | 36 | I2C SCL (`10c02b00.i2c`) |
| free | 37 | 38 | I2C SDA |
| free | 39 | 40 | Skew calibration output (low when off) |

### Pin definitions

A **fake ground** is an FPGA output driven continuously low.
It gives each timestamp input or output a return wire right beside it, which matters for fast edges on a ribbon cable or separate jumper wires.
It is not a supply ground: take a receiver's supply current through pin 12 or pin 30.
Connecting a fake ground to GND is harmless, but never connect one to a supply pin.

The **10 MHz inputs** on pins 1 and 3 of each header are shared with the base design.
They expect a 10 MHz signal at 3.3 V logic levels with a duty cycle near 50%; pins 2 and 4 facing them are fake grounds driven low by the base design.
Pin 3 is for an oscillator that runs whenever it is fitted, and the MCTC driver selects it by default if a 10 MHz signal is present there.
Pin 1 is for an external reference that may come and go.
These pins are input-only with weak pull-ups, so nothing toggles if nothing is connected, and the counter then runs from the onboard oscillator.
Any of the four pins can serve as the MCTC counter reference.
Each pin is also an MCTC channel. Its divider counts the selected edges of either polarity together. With rising edges selected, the default rate is one timestamp per second.
See [Clocking and 10 MHz references](../../../doc/how-it-works.md#clocking-and-10-mhz-references) for details.
The base design can also clock the Ethernet PHC from one of these pins; see [Clocking the Ethernet PHC](../../../doc/install.md#clocking-the-ethernet-phc).

Pins marked **free** are not connected in this design.

The serial ports have fixed names (`/dev/ttyS1` to `/dev/ttyS4`).
Linux numbers I2C buses and PTP clocks in the order their drivers start.
To find the bus number of an I2C controller, look for an `i2c-<number>` directory in `/sys/bus/platform/devices/<address>.i2c/`.
The [udev rules](../../../doc/install.md#giving-the-mctc-a-fixed-device-name) give the clocks stable names, `/dev/ptp_mctc` and `/dev/ptp_emac0`.

All pins used by the base core stay in the same places with the same functions: pins 6, 8, 10, 14, 36 and 38 on JP1, and pins 36 and 38 on JP2.
Any wiring made for the base core continues to work unchanged.

## Channels

Each channel timestamps rising edges, falling edges or both, as the program that enables it asks (rising by default).

| Channel | Pin | Notes |
|---|---|---|
| 0 | JP1 pin 14 | Shared with the Ethernet PHC's timestamp input (`extts` channel 1), so one PPS wired here is timestamped by both clocks |
| 1 to 7 | JP1 pins 16, 18, 20, 22, 24, 26, 28 | External PPS inputs |
| 8 to 15 | JP2 pins 14, 16, 18, 20, 22, 24, 26, 28 | External PPS inputs |
| 16, 17 | JP1 pins 1, 3 | 10 MHz inputs (external, oscillator); timestamps every Nth edge, 1 Hz by default |
| 18, 19 | JP2 pins 1, 3 | 10 MHz inputs (external, oscillator); timestamps every Nth edge, 1 Hz by default |
| 20 | internal | The Ethernet PHC's periodic output, tapped inside the FPGA on its way to JP1 pin 6, or the divided ring oscillator on JP2 pin 40 during skew calibration |

## Connecting a GNSS receiver

A GNSS receiver needs five connections: supply, ground, PPS, and the two serial lines.
The header layout places these five pins next to each other in four blocks, two for 5 V receivers and two for 3.3 V receivers:

| Block | Supply | Ground | PPS | Board TX (to receiver RX) | Board RX (from receiver TX) | Serial port | Channel |
|---|---|---|---|---|---|---|---|
| JP1, 5 V | pin 11 | pin 12 | pin 14 | pin 8 | pin 10 | `/dev/ttyS1` | 0 |
| JP1, 3.3 V | pin 29 | pin 30 | pin 28 | pin 32 | pin 34 | `/dev/ttyS2` | 7 |
| JP2, 5 V | pin 11 | pin 12 | pin 14 | pin 8 | pin 10 | `/dev/ttyS3` | 8 |
| JP2, 3.3 V | pin 29 | pin 30 | pin 28 | pin 32 | pin 34 | `/dev/ttyS4` | 15 |

In each block, the PPS pin is next to the real ground pin.

A receiver powered from a 5 V pin must still use 3.3 V signals on its UART and PPS lines.
Most receiver modules on 5 V breakout boards do, but check before connecting one.

The JP1 5 V block is the right place for your first receiver.
Its PPS input also reaches the Ethernet PHC, which is what SatPulse and the base setup use, and its serial port (`/dev/ttyS1`) is the SoC's own UART rather than a soft UART in the FPGA.

### Additional PPS inputs

The other twelve external inputs (channels 1 to 6 on JP1, and channels 9 to 14 on JP2) take additional PPS signals.
Put the signal on the even pin and its return on the facing fake-ground odd pin.
For a coaxial PPS, connect the centre conductor to the even pin and the shield to the odd pin, and make sure the source's ground also connects to a real ground pin somewhere on the board.

A PPS from equipment with its own mains supply ties that equipment's ground to the board's ground.
If the board is otherwise floating and that ground connection is poor, mains-related disturbance can appear on the PPS lines.

## PPS outputs

Pin 6 of each header is a periodic output, with a fake ground on pin 5 beside it.

- JP1 pin 6 is the Ethernet PHC's periodic output, as on the base core.
- JP2 pin 6 is the MCTC periodic output, configured through the MCTC PTP clock (period, start time or phase, and pulse width; see [Generating a PPS output](../../../doc/install.md#generating-a-pps-output)).
  It stays low until a program enables it, and its edges fall on a 2.5 ns grid.

The [skew calibration program](../../../calibrate/README.md) uses a separate output on **JP2 pin 40**.
It is the last pin in the outer row at the ADC end. Leave one end of a 10–20 cm female-to-female Dupont jumper there.
Move the other end to the inputs on even pins 14 through 28 of each header.
Pin 40 is driven low when idle. Leave it clear of other drivers.

### Measuring outputs against inputs

You can connect pin 6 of either header to any timestamping input pin with a jumper wire so the MCTC timestamps that output externally.
With the skew output off, channel 20 timestamps the signal on JP1 pin 6 inside the FPGA, so the difference between the internal channel and the input channel is the combined delay of the output pin, the jumper wire and the input pin.
For JP2 pin 6 there is no internal channel: the MCTC's periodic output rises at times of the MCTC clock that you chose (whole seconds, for a 1 Hz output with no phase), so the input channel's timestamp minus that time is the whole delay from the output register through the output pin, the jumper wire and the input pin.

## Limitations

Do not connect a 10 MHz signal to an ordinary input (channels 0 to 15).
Ten million edges per second will overflow the event FIFO.
Use pins 1 and 3 instead.

The header pins have no input protection beyond what the FPGA itself provides.
For signals arriving on cables from off the bench, put a series resistor of a few tens of ohms and an ESD diode at each input.
