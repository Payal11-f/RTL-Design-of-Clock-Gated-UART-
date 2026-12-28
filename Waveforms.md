
# waveform of testbench
<img width="1497" height="672" alt="image" src="https://github.com/user-attachments/assets/4c0719cb-a782-46da-b461-53ccb9405534" />
# Waveforms: gated and non-gated clocks

These waveforms come from running `testbench.sv` in Icarus Verilog on EDA Playground. The time scale is in picoseconds, so 5,000,000 is 5 µs.

To keep the simulation short, these tests use 16 clocks per bit instead of the 434 needed for 115200 baud.

## 1. Non-gated UART: the clock never stops

![Non-gated UART](waveform_non_gated.png)
<img width="1531" height="182" alt="nongated" src="https://github.com/user-attachments/assets/703a56e3-1ba2-4209-a06e-546208a06809" />


*Signals from `u_base`, the version without clock gating.*

- `tx_busy` is low until about 0.5 µs, so the transmitter has nothing to do.
- `gclk_tx` still runs the whole time, exactly like `clk`. In this version it is just a wire connected to `clk`.
- At about 0.5 µs a byte is written. `tx_busy` goes high and `uart_txd` goes low for the start bit.

**Theory:** a flip-flop uses power on every clock edge, even if its data does not change. Every edge before `tx_busy` goes high is wasted. This is why the idle non-gated UART still used 191.5 µW.

## 2. Gated UART: each clock runs only when needed

![Gated UART](waveform_gated.png)
<img width="1582" height="851" alt="clock_gating" src="https://github.com/user-attachments/assets/e4bd8b67-0166-406b-9eff-26f099d58a8a" />

*Signals from `u_gated`, the version with clock gating.*

Compare `clk`, which never stops, with the three gated clocks:

| Clock | What the waveform shows |
| --- | --- |
| `gclk_cfg` | A few pulses at the start, when the settings are written, then nothing |
| `gclk_tx` | Five bursts, one for each byte sent, then flat |
| `gclk_rx` | Flat while transmitting, then one burst for each frame received |

Each burst lines up with `tx_busy` or `rx_busy`. The transmitter and receiver have separate clocks, so one can sleep while the other works.

**Theory:** the clock enable is `start | busy`. The start request lets the first clock edge through, and `busy` keeps the clock running until the frame ends. The latch inside the clock gate changes only while `clk` is low, so every pulse is a full pulse.

### Events to look for

| Time | Event | What it shows |
| --- | --- | --- |
| 0.5 to 14 µs | Bytes 0, 255, 85 and 165 are sent | Normal transmission |
| About 15 µs | 255 is written while 60 is being sent | The write is ignored, and there is no extra burst on `gclk_tx` |
| 18 to 31 µs | Bytes 15, 66, 117 and 168 are received | `rx_data` updates and `irq` goes high for each byte |
| About 31 µs | A very short burst on `gclk_rx` | A glitch on the line. The receiver wakes, rejects it and sleeps again |
| About 35 µs | `frame_err` goes high | The stop bit was low, so the byte was rejected |
| 38 to 43 µs | The line is stuck low, but `gclk_rx` is flat | The receiver starts on a falling edge, not a low level, so a broken line cannot keep its clock running |

## 3. Testbench: proof that both versions match

![Testbench](waveform_testbench.png)
<img width="1497" height="672" alt="tb_png" src="https://github.com/user-attachments/assets/cb264270-554a-4d3b-948e-c889f53086df" />


*Signals from `tb`. Names ending in `_g` are gated and names ending in `_b` are the non-gated baseline.*

- `txd_g` and `txd_b` are the same, and so are `rdata_g` and `rdata_b`, and `irq_g` and `irq_b`. Gating does not change what the UART does.
- `errors` stays at 0 while `checks` keeps counting up.

### Checking the clock pulses by hand

The testbench counts every gated clock edge. During the stuck-low test (about 38 to 43 µs), all the gated clocks are stopped, so the counters can be read:

| Counter | Value | Why |
| --- | --- | --- |
| `tx_edges` | 805 | 5 frames × (1 start edge + 10 bits × 16 clocks) |
| `rx_edges` | 927 | 6 frames × 153 clocks, plus 9 for the glitch |
| `cfg_edges` | 7 | 7 writes to the settings |
| **Total** | **1739** | Matches `expected`, which is also 1739 |

A receive frame takes 153 clocks: 1 start edge, 8 to reach the middle of the start bit, 128 for the data and 16 for the stop bit.

**Theory:** comparing outputs alone could miss an extra clock pulse that happened to do no harm. Counting the edges proves that no pulse was added or lost.

## Summary

| | Non-gated | Gated |
| --- | --- | --- |
| Clock when idle | Keeps running | Stops |
| Serial output | Same | Same |
| Idle dynamic power | 191.5 µW | 20.4 µW |

For the full explanation, see [THEORY.md](THEORY.md).



