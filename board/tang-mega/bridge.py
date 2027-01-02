"""Emit the CPU-only completer. Requires Migen, LiteX and LitePCIe."""
from types import SimpleNamespace
from migen import Cat, ClockDomain, Constant, Module, Replicate, Signal
from migen.fhdl.verilog import convert
from litex.soc.interconnect import axi, stream
from litepcie.common import phy_layout
from litepcie.core.endpoint import LitePCIeEndpoint
from litepcie.frontend.wishbone import LitePCIeWishboneMaster


def generate():
    m = Module()
    m.clock_domains.cd_sys = ClockDomain('sys')
    pins = {m.cd_sys.clk, m.cd_sys.rst}

    def expose(name, width=1):
        signal = Signal(width, name_override=name)
        pins.add(signal)
        return signal

    source, sink = (stream.Endpoint(phy_layout(256)) for _ in range(2))
    phy = SimpleNamespace(source=source, sink=sink, data_width=256,
                          id=Cat(Constant(0, 3), expose('busdev', 13)))
    m.comb += [source.first.eq(1), source.last.eq(1),
               source.valid.eq(expose('rx_valid')), expose('rx_ready').eq(source.ready),
               source.dat.eq(expose('rx_data', 128)),
               source.be.eq(Cat(Constant(4095, 12), Replicate(source.dat[30], 4))),
               sink.ready.eq(expose('tx_ready')), expose('tx_valid').eq(sink.valid),
               expose('tx_data', 128).eq(sink.dat), expose('tx_be', 32).eq(sink.be),
               expose('tx_first').eq(sink.first), expose('tx_last').eq(sink.last)]
    # PcieRx has already decoded BAR0. Preserve bit 9 (the inert page)
    # with an explicit unsigned width for LitePCIe's bitwise complement.
    m.submodules.endpoint = LitePCIeEndpoint(phy, endianness='big',
                                             address_mask=Constant(0xfffffc00, 32))
    m.submodules.master = LitePCIeWishboneMaster(m.endpoint)
    bus = axi.AXILiteInterface(address_width=32, data_width=32)
    m.submodules.adapter = axi.Wishbone2AXILite(m.master.bus, bus)
    for channel, payload in [('ar', 'addr'), ('aw', 'addr'), ('w', 'strb data'),
                             ('r', 'data resp'), ('b', 'resp')]:
        for field in ('valid ready ' + payload).split():
            wire = getattr(getattr(bus, channel), field)
            pad = expose(channel + '_' + field, len(wire))
            inward = (channel in ('b', 'r')) != (field == 'ready')
            m.comb += wire.eq(pad) if inward else pad.eq(wire)
    return convert(m, ios=pins, name='litepcie_bridge').main_source


if __name__ == '__main__':
    print(generate())
