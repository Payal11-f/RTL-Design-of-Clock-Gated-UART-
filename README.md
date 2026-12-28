# Clock-Gated UART in SystemVerilog

A UART built in two versions, with and without clock gating, to measure how much dynamic power clock gating saves on the open-source SKY130 process.

**Result: clock gating cut idle dynamic power by 89.4% (191.5 µW to 20.4 µW) for 0.8% more cell area.**

## Why clock gating?

Flip-flops use power on every clock edge, even when their data does not change. A UART is idle most of the time, so most of that clocking is wasted. Clock gating stops the clock to a block when it has no work to do.

## Results

Dynamic power over 1 ms at 115200 baud with a 50 MHz clock:

| Traffic | Non-gated | Gated | Saving |
| --- | --- | --- | --- |
| Idle | 191.5 µW | 20.4 µW | **89.4%** |
| 1 byte sent | 192.4 µW | 27.5 µW | **85.7%** |
| 11 bytes sent and received (busy) | 212.1 µW | 189.6 µW | **10.6%** |

| | Non-gated | Gated |
| --- | --- | --- |
| Cell area | 5348.9 µm² | 5391.4 µm² (+0.8%) |
| Cells | 494 | 500 |
| Flip-flops | 93 | 93 |
| Clock-gating cells | 0 | 3 |

Conditions: `sky130_fd_sc_hd` library, 25 °C, 1.80 V, after synthesis and before layout.

## Design

```mermaid
flowchart LR
    host[Host bus] <--> regs[Registers and status flags]
    regs -- enable --> cg1[Clock gate] -- gclk_tx --> tx[uart_tx]
    regs -- enable --> cg2[Clock gate] -- gclk_rx --> rx[uart_rx]
    regs -- config write --> cg3[Clock gate] -- gclk_cfg --> cfg[Configuration registers]
    tx --> txd([uart_txd])
    rxd([uart_rxd]) --> sync[rx_sync] --> rx
```

- 8 data bits, no parity, 1 stop bit, programmable baud rate
- Glitch rejection, framing error and overrun detection, loopback mode
- 3 gated clocks covering 85 of the 93 flip-flops
- The parameter `CLOCK_GATING` selects the version, so both use the same UART code

| Module | Role |
| --- | --- |
| `clock_gate` | Latch and AND gate in simulation, SKY130 `dlclkp` cell in synthesis, plain wire when gating is off |
| `uart_tx` | Transmitter |
| `uart_rx` | Receiver, samples each bit at its center |
| `rx_sync` | Two-flop synchronizer and falling-edge detector |
| `reset_sync` | Reset synchronizer |
| `uart_top` | Registers, status flags and clock enables |

### Design decisions

- **Latch in the clock gate:** the latch is open only while the clock is low, so a change in the enable cannot create a glitch on the gated clock.
- **No lost cycles:** each clock enable includes the start request, so the first gated clock edge arrives exactly when the non-gated version would use it.
- **No stored pulses:** a registered `done` pulse would stay high after its clock stopped, so `done` is decoded from the last busy state instead.

## Verification

`testbench.sv` runs both versions side by side and compares their outputs on every clock. It also counts gated clock edges to catch missing or extra pulses. All 94 checks pass in Icarus Verilog.

The 12 tests cover reset, registers, transmit, receive, frame length, glitches, a bad stop bit, a line stuck low, overrun, 40 random bytes in loopback, ±2% baud error and test mode.

Both synthesized netlists were also simulated, and sent every byte correctly.

## Files

| File | Contents |
| --- | --- |
| `design.sv` | The UART and clock-gating design |
| `testbench.sv` | Self-checking testbench |
| `theory.md` | Gated and non-gated clocks explained, with the findings from this project |
| `WAVEFORMS.md` | Simulation waveforms, with an explanation of each one |
| `uart_power.ipynb` | Google Colab notebook for synthesis, gate-level simulation, timing and power, with its output |
| `simulation_log.txt` | Icarus Verilog output: all 94 checks passed |
| `power_results.txt` | Colab output: area, speed and power of both versions |


## Tools

SystemVerilog, Icarus Verilog, Yosys, OpenSTA, SKY130 PDK

## Limitations

- Power is estimated before layout, so it leaves out wiring and the clock tree.
- The power to drive the main clock net is not counted. This understates the non-gated version more, so the busy saving is conservative.
- Gate-level simulation has no delays, so power from very short glitches is not included.
