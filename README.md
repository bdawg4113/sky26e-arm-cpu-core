![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg) ![](../../workflows/fpga/badge.svg)

# ARMv6-M style multicycle CPU for Tiny Tapeout

A multicycle CPU running a subset of the ARMv6-M Thumb instruction set in a 4x2 sky130 tile, with MUL,
exceptions, three interrupts and SysTick. Its memory and peripherals live in an FPGA, reached over a byte-wide
bus on the Tiny Tapeout pins.

- [How it works, the instructions, the pinout and the pin bus protocol](docs/info.md)
- `src/`: the chip. `project.v` is the top level and `mc_core.sv` the CPU, with `mc_regfile.sv`,
  `mc_clock_gate.sv`, `mc_pin_bus.sv`, `alu.sv`, `decoder.sv`, `special_regs.sv`, `exception_controller.sv`,
  `systick.sv` and `cpu_pkg.sv`. `info.yaml` lists the files that are built; the others in `src/` belong to the
  earlier 5-stage pipeline, which does not fit this tile.
- `test/`: cocotb tests (`make`, `make unit`; see [test/README.md](test/README.md)).
- `test/host/`: the off-chip side, a start on the FPGA design.

## Hardening note

Routing limited this design on 2x2, and `src/config.json` keeps the settings that made it finish there. After
changing the RTL or the config, check the GDS action: the clock tree step has been seen to disconnect a register's clock gate, which
the flow reports as a critical disconnected pin.

## What is Tiny Tapeout?

Tiny Tapeout is an educational project that aims to make it easier and cheaper than ever to get your digital and analog designs manufactured on a real chip.

To learn more and get started, visit https://tinytapeout.com.

## Set up your Verilog project

1. Add your Verilog files to the `src` folder.
2. Edit the [info.yaml](info.yaml) and update information about your project, paying special attention to the `source_files` and `top_module` properties. If you are upgrading an existing Tiny Tapeout project, check out our [online info.yaml migration tool](https://tinytapeout.github.io/tt-yaml-upgrade-tool/).
3. Edit [docs/info.md](docs/info.md) and add a description of your project.
4. Adapt the testbench to your design. See [test/README.md](test/README.md) for more information.

The GitHub action will automatically build the ASIC files using [LibreLane](https://www.zerotoasiccourse.com/terminology/librelane/).

## Enable GitHub actions to build the results page

- [Enabling GitHub Pages](https://tinytapeout.com/faq/#my-github-action-is-failing-on-the-pages-part)

## Resources

- [FAQ](https://tinytapeout.com/faq/)
- [Digital design lessons](https://tinytapeout.com/digital_design/)
- [Learn how semiconductors work](https://tinytapeout.com/siliwiz/)
- [Join the community](https://tinytapeout.com/discord)
- [Build your design locally](https://www.tinytapeout.com/guides/local-hardening/)

## What next?

- [Submit your design to the next shuttle](https://app.tinytapeout.com/).
- Edit [this README](README.md) and explain your design, how it works, and how to test it.
- Share your project on your social network of choice:
  - LinkedIn [#tinytapeout](https://www.linkedin.com/search/results/content/?keywords=%23tinytapeout) [@TinyTapeout](https://www.linkedin.com/company/100708654/)
  - Mastodon [#tinytapeout](https://chaos.social/tags/tinytapeout) [@matthewvenn](https://chaos.social/@matthewvenn)
  - X (formerly Twitter) [#tinytapeout](https://twitter.com/hashtag/tinytapeout) [@tinytapeout](https://twitter.com/tinytapeout)
  - Bluesky [@tinytapeout.com](https://bsky.app/profile/tinytapeout.com)
