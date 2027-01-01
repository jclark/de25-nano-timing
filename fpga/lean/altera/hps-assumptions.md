# Agilex 5 HPS assumptions

The timing core depends on the HPS for register access, interrupts,
the Ethernet PPS and cross-timestamps. The references below use Altera's
[Agilex 5 HPS Technical Reference Manual](https://docs.altera.com/r/docs/814346/current)
(TRM 814346, 26.1.1, PDF dated 2026-10-30) and the
[HPS register map RC28][registers] for CS and R1 devices. Section numbers
refer to that PDF.

The [clock crossing assumptions](../microarchitecture.md#clock-crossings)
cover the FPGA side separately.

## Register access and interrupts

The [address map][map] (§10.2.2, table 312) places the lightweight
HPS-to-FPGA window at 0x20000000 in the configuration we use.
[Platform Designer](../../../board/de25-nano/tcl/ts_fabric.tcl) adds 0x11000 and decodes
256 bytes. The [overlay](../../../board/de25-nano/overlay/mctc.dtso) must therefore expose
0x20011000. The [three UART offsets](../../../board/de25-nano/tcl/uart_fabric.tcl) are
0x12000, 0x12200 and 0x12400 on the same bridge.

Firmware must [configure and enable the bridge][config] (§11.8.2)
and permit non-secure MPU access through the [target firewalls][firewall]
(§13.4.2.2, tables 360 and 362). The bridge and EMAC1 both start
secure-only. The relevant `mpu` bits in the [register map][registers]
are in `lwhps2fpga_scr.lwsoc2fpga` and `L4_per_scr.emac1` under
`L4_NOC_FW`. Only cross-timestamps need access to EMAC1.

The [bridge][bridge] (§11.5.3, tables 320–321) takes a clock from the
FPGA and requires `h2f_reset` on `lwhps2fpga_axi_reset`. The base
includes `h2f_reset` and loss of PLL lock in its system reset.
The 100 MHz bus must keep running if the separate counter clock stops
so a stalled NOW_LO can time out. Reconfiguration requires
[draining outstanding transfers][reset] before bridge reset (§8.7.2).

The [intended use][light] (§11.2.3) is strongly ordered single accesses.
The 32-bit AXI bridge also allows narrow transfers, bursts and up to 16
pending transactions. The driver uses noncacheable device mappings
consistent with the [DII0 restriction][mpfe] (§4.1.5.2.8, p. 141).
The [register contract](../../../doc/interface.md#access-and-discovery) requires
one aligned little-endian word per access. A repeated read of EVT
could pop a second event.

**Write ordering.** In [mctc_write](../../../kernel/driver/mctc_main.c), reading
STATUS after a write must observe the device after it accepted the write.
A command can still be busy. [Memory.Load](../TsSpec/Memory.lean)
assumes that order. The [adapter proof](../microarchitecture.md#axi4-lite)
requires both address and data of the older write to reach the adapter
by the read address handshake. The driver relies on the
[Linux accessors and mapping](../driver.md#lock-and-device-ordering)
and the generated interconnect to preserve this order.
Releasing a spinlock cannot substitute for readback.

**Interrupt numbering.** The [GIC map][irq] (§4.2.5.1, table 83)
numbers the second bank of FPGA interrupts from 32. The base presents
that bank as a 32-bit vector starting at bit 0. The [extension](../../../board/de25-nano/ext/logic.svh)
uses bits 0–3 for MCTC and the three UARTs. These are SPI numbers 49–52
in the overlay and interrupt IDs 81–84 in the GIC. The design uses
[level triggering][irqguide] (§4.2.7.1). MCTC keeps the request high
if work remains after a bounded interrupt drain.

## Ethernet signals and clocks

The [timestamp interface][signals] (§5.1.5.5, table 107) exposes
PPS output 1 to the FPGA. Software programs its period and width
(§5.1.6.9.4, `MAC_PPS_Control.PPSCMD1`). The base connects EMAC0
output 1 to JP1 pin 6. [Channel 20](../../../board/de25-nano/ext/logic.svh) observes it
before the output pin and cable unless the skew source is selected.
Auxiliary input 0 serves the hub.
With `tsn0.ppstrig_sel` set, input 1 can capture rising edges from JP1
pin 14. MCTC channel 0 samples that pin independently on either edge.

The [overlay](../../../board/de25-nano/overlay/mctc.dtso) names EMAC1 for hub access.
[mctc_smtg_probe](../../../kernel/driver/mctc_smtg.c) requires that MAC to be
disabled for Ethernet and takes its clocks and resets. The [FPGA interface
initialization sequence][init] (§5.1.7.3) calls for FPGA user mode,
a 250 MHz controller clock, stable receive and transmit clocks and a
valid PTP reference before reset release. [Tables 160–161][settings]
(§5.1.7.1.1) require static settings during reset. The PTP source
selection in `tsn_global.ptp_clk_sel` is shared by all three MACs.

For Ethernet over the FPGA the prescribed settings include GMII
(`tsn1.phy_intf_sel = 0`) and `fpgaintf_en_3.tsn1 = 1`.
The [hub-only connection](../../../doc/NOTES.md#timestamp-hubs-fabric-counter-input)
has no PHY. The base routes EMAC1 to the FPGA and supplies 100 MHz to
both PHY clock inputs, outside the Ethernet rates in table 156.
The driver assumes the firmware settings and these clocks suffice for
hub access. It does not program a PHY mode or start the Ethernet DMA.

## Cross-timestamps

The [hub diagram][hub] (§5.1.6.11.3, figure 80) shows a common trigger
and two 64-bit sources, each with its own clock. The HPS system timer
must be enabled. The [generic counter][timer] (§15.5.4, figure 337)
reaches the CPU cluster's `CNTVALUEB` asynchronously. The driver assumes
the system capture matches `arch_timer_read_counter()` in rate and epoch,
including any virtual counter offset. The [counter copy](../../src/ts_raw.sv)
and its clock drive `hub_cnt` and `hub_cnt_clk`. The design assumes the
hub accepts this 400 MHz input and captures the same tick count as NOW.
The common trigger alone gives no bound on the skew between samples.

The [programming sequence][program] (§5.1.7.15) uses GPO0 to trigger
capture. Bit 16 of `MAC_GPIO_Status` at EMAC1 offset 0x27c drives GPO0.
The [hub logic][logic] (§5.1.5.4, figure 50) sends a trigger to the MAC
and supplies its own snapshots to MDIO. The [hub overview][overview]
(§5.1.6.11.1) describes the same pulse sampling all three clocks.
Steps 2 and 3 of the programming sequence retrieve the MAC's own time.
In the [register map][registers], `MAC_Timestamp_Status.AUXTSTRIG`
indicates a write to the MAC auxiliary FIFO. The [driver](../../../kernel/driver/mctc_smtg.c)
leaves `MAC_Auxiliary_Control.ATSEN0` at its reset value of zero and
assumes the hub counters capture independently of that FIFO.
Table 106 calls the signal `gpo1`. The driver follows figure 80 and
steps 1 and 7 of §5.1.7.15, holding GPO0 high through both counters'
readout and lowering it to rearm.

The [register map][registers] gives the EMAC1 offsets under `DWCXG_CORE`.
The base loops back MDIO with idle high and no competing PHY.
Bit 21 of `MDIO_Clause_22_Port` at 0x220 selects Clause 22 for port 0x15.
At 0x200 the port occupies bits 20–16 and the register number bits 4–0.
At 0x204 bit 22 starts the transfer and stays set while busy. Bits 17–16
select read with value 3. Software must leave both registers unchanged
until busy clears, when bits 15–0 contain the reply.

With `CRS` clear the driver relies on `snps,clk-csr` to supply a valid
divider code in bits 21–19. Codes 6 and 7 are reserved. The base uses
code 0, dividing the 100 MHz CSR clock by 62 for about 1.61 MHz on MDC,
within the [2.5 MHz limit][clock] (§5.1.6.12.1, table 156).

Steps 5 and 6 specify descending reads from 0x0f to 0x0c for counter 0
and from 0x13 to 0x10 for counter 1, most significant 16 bits first.
The driver treats counter 0 as the system timer and counter 1 as the
fabric counter.

The driver takes a reading of each counter before the trigger and
another after a 1 µs delay. The delay allows time for sampling. The TRM
gives no deadline for the two snapshots to become visible through MDIO.
We assume each bank changes at most once during readout, from a
snapshot older than the first reading to the sample from this trigger.
The two banks can change at different times. This assumption also
applies after an MDIO timeout. Lowering GPO0 must rearm the hub even
when software abandoned the read. An earlier trigger may supply the
old snapshot, but must cause no further change during the next readout.
If a read spans the change and the two readings are
less than 65,536 ticks apart, the sample must fall within the 65,536
ticks starting at the first reading. This bound is an assumption about
sampling, independent of how long the MDIO transfers take.

[firewall]: https://docs.altera.com/r/docs/814346/26.1.1/hard-processor-system-technical-reference-manual-agilex-5-socs/target-firewall-and-security?contentId=q7gA4rvcjP8ItYsnRqfrxg
[reset]: https://docs.altera.com/r/docs/814346/26.1.1/hard-processor-system-technical-reference-manual-agilex-5-socs/lwh2f-bridge-reset-sequence?contentId=igckT_tPpoYSHorht48EIw
[bridge]: https://docs.altera.com/r/docs/814346/26.1.1/hard-processor-system-technical-reference-manual-agilex-5-socs/lightweight-hps-to-fpga-bridge?contentId=LnkYHWIhZJF1WUdKVQ1l_w
[settings]: https://docs.altera.com/r/docs/814346/26.1.1/hard-processor-system-technical-reference-manual-agilex-5-socs/system-manager-configurable-registers?contentId=eq6KypQuEbC__pP3bDdeHw
[timer]: https://docs.altera.com/r/docs/814346/26.1.1/hard-processor-system-technical-reference-manual-agilex-5-socs/timestamp?contentId=940xkW6NFn4oD6vLFbLL6Q
[irqguide]: https://docs.altera.com/r/docs/814346/26.1.1/hard-processor-system-technical-reference-manual-agilex-5-socs/guidelines-for-interrupt-request-from-fpga2hps-and-gpios?contentId=AjVXkYT8ybvxiylQ0s27BQ
[mpfe]: https://docs.altera.com/r/docs/814346/26.1.1/hard-processor-system-technical-reference-manual-agilex-5-socs/mpfe-csr-axi-target-port?contentId=_05ZsYY78KliRE5_L1enLQ
[config]: https://docs.altera.com/r/docs/814346/26.1.1/hard-processor-system-technical-reference-manual-agilex-5-socs/information-on-how-to-configure-and-use-the-bridges?contentId=EvTnzevmuh3Umb6oB3Iq6Q
[logic]: https://docs.altera.com/r/docs/814346/26.1.1/hard-processor-system-technical-reference-manual-agilex-5-socs/smtg-hub-signals-and-interface?contentId=V5E2goqKgsaGyxEQmwyOww
[overview]: https://docs.altera.com/r/docs/814346/26.1.1/hard-processor-system-technical-reference-manual-agilex-5-socs/smtg-hub-overview?contentId=i4yQ3y95EX_qZSX1JUi0Rg
[program]: https://docs.altera.com/r/docs/814346/26.1.1/hard-processor-system-technical-reference-manual-agilex-5-socs/programming-the-smtg-hub?contentId=6Nii75tGyEbIYKJJjJjtTQ
[irq]: https://docs.altera.com/r/docs/814346/26.1.1/hard-processor-system-technical-reference-manual-agilex-5-socs/gic-shared-peripheral-interrupts-map-for-the-soc-hps?contentId=wtoKrLToHOr7cnlkdErHlQ
[light]: https://docs.altera.com/r/docs/814346/26.1.1/hard-processor-system-technical-reference-manual-agilex-5-socs/lightweight-hps-to-fpga?contentId=oLYkiHzr0P66YyTOZ7rgVA
[map]: https://docs.altera.com/r/docs/814346/26.1.1/hard-processor-system-technical-reference-manual-agilex-5-socs/total-address-map-tabular?contentId=hmoBygBowcGaidQkdM1NhA
[hub]: https://docs.altera.com/r/docs/814346/26.1.1/hard-processor-system-technical-reference-manual-agilex-5-socs/smtg-hub-integration-with-the-hps-and-fpga?contentId=eipArI7n8S3EfmermFJcBw
[clock]: https://docs.altera.com/r/docs/814346/26.1.1/hard-processor-system-technical-reference-manual-agilex-5-socs/clock-domain?contentId=JQ2NkfOl~dyXfpxXTi_uPw
[init]: https://docs.altera.com/r/docs/814346/26.1.1/hard-processor-system-technical-reference-manual-agilex-5-socs/emac-fpga-interface-initialization?contentId=cXkcOu_TYEiNWsPKdsPB0g
[signals]: https://docs.altera.com/r/docs/814346/26.1.1/hard-processor-system-technical-reference-manual-agilex-5-socs/timestamp-interface-signals
[registers]: https://docs.altera.com/api/khub/documents/Z5suNak8Ubz6FMY3WjgxBQ/content
