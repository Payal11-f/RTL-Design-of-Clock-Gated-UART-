# Gated and non-gated clocks: theory and what this project found

## 1. Where the power goes

A CMOS chip uses two kinds of power:

- **Dynamic power** is used when signals switch.
- **Leakage power** is used all the time, even when nothing switches.

Switching power is:

**P = ½ × α × C × V² × f**

| Symbol | Meaning | Can this project change it? |
| --- | --- | --- |
| α | How often a signal changes per clock cycle | **Yes, this is what clock gating reduces** |
| C | Capacitance being charged and discharged | No |
| V | Supply voltage (1.8 V) | No |
| f | Clock frequency (50 MHz) | No |

A normal data signal changes only now and then. The clock changes twice in every cycle, so it has the highest activity in the chip, and it goes to every flip-flop.

A flip-flop also uses **internal power** on each clock edge, because its internal clock circuitry switches even when the stored data stays the same. In this design, that is where nearly all the idle power goes.

## 2. Non-gated clock

Every flip-flop receives the clock all the time.

**The problem:** a UART is idle most of the time, but its flip-flops keep being clocked. The measurements show how wasteful this is:

| Non-gated UART | Dynamic power |
| --- | --- |
| Doing nothing | 191.5 µW |
| Sending and receiving non-stop | 212.1 µW |

The idle UART uses about 90% as much power as the busy one.

## 3. Gated clock

The clock to a block is stopped when the block has no work. The flip-flops keep their values, because a flip-flop changes only on a clock edge.

| | Non-gated | Gated |
| --- | --- | --- |
| Function and speed of the UART | Same | Same |
| Flip-flops clocked when idle | 93 | 8 |
| Extra cells for gating | None | 3 clock-gating cells |
| Design risk | Low | Glitches or lost cycles if done badly |

Clock gating does **not** remove gates. It is like adding switches to a house: there are slightly more parts, but less is turned on.

## 4. Why an AND gate is not enough

The simplest clock gate is `gclk = clk & enable`. It is unsafe. If `enable` changes while `clk` is high, the AND gate lets through a cut or extra pulse, and flip-flops may respond to it.

```
clk       ▁▁▁▁▁▁▁███████▁▁▁▁▁▁▁███████▁▁▁▁▁▁▁███████▁▁▁▁▁▁▁
enable    ▁▁▁▁▁▁▁▁▁▁████████████████████████████▁▁▁▁▁▁▁▁▁▁▁   changes while clk is high
AND only  ▁▁▁▁▁▁▁▁▁▁████▁▁▁▁▁▁▁███████▁▁▁▁▁▁▁███▁▁▁▁▁▁▁▁▁▁▁   first and last pulses are cut short: unsafe
```

The fix is a latch that is open only while `clk` is low. The enable can then reach the AND gate only when `clk` is low and the output is already 0.

```
clk       ▁▁▁▁▁▁▁███████▁▁▁▁▁▁▁███████▁▁▁▁▁▁▁███████▁▁▁▁▁▁▁
enable    ▁▁▁▁▁▁▁▁▁▁████████████████████████████▁▁▁▁▁▁▁▁▁▁▁
latch     ▁▁▁▁▁▁▁▁▁▁▁▁▁▁████████████████████████████▁▁▁▁▁▁▁   changes only while clk is low
gclk      ▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁███████▁▁▁▁▁▁▁███████▁▁▁▁▁▁▁   whole pulses only
```

A latch plus an AND gate is called an **integrated clock-gating (ICG) cell**. SKY130 provides one ready-made, called `dlclkp`, which this design uses in synthesis.

## 5. How the gating was designed

The UART has three gated clocks. Each one runs only when its block needs it:

| Clock | Runs when | Flip-flops |
| --- | --- | --- |
| Transmitter | A byte is written, or it is sending | 30 |
| Receiver | A start edge is seen, or it is receiving | 37 |
| Configuration | A setting is written | 18 |
| Always on | Always | 8 |

Eight flip-flops are never gated: the reset synchronizer, the receive synchronizer and the status flags. The receive synchronizer has to keep watching the line, because it is what wakes the receiver up.

Two problems had to be solved:

**Losing the first clock cycle.** If the enable were only `busy`, the block could never start, because it needs a clock edge to become busy. The enable is therefore `start | busy`. The first gated edge arrives exactly when the non-gated design would use it, so gating adds no delay.

**Pulses that get stuck.** The receiver tells the status register that a byte is `done`. If `done` were stored in a flip-flop, the clock would stop before it could return to 0, and it would stay at 1. Here `done` is decoded from the last busy state, so it ends by itself.

## 6. What the measurements showed

### Clock activity and power are not the same

| Traffic | Fewer flip-flop clock edges | Dynamic power saved |
| --- | --- | --- |
| Idle | 91.4% | 89.4% |
| 1 byte per ms | 88.6% | 85.7% |
| Busy | 24.5% | 10.6% |

The power saving is always smaller. The idle case shows why:

| Part of the idle power | Power |
| --- | --- |
| Non-gated: 93 flip-flops × 2.06 µW | 191.5 µW |
| Gated: 8 always-on flip-flops | 16.4 µW |
| Gated: 3 clock-gating cells × 1.33 µW | 4.0 µW |
| **Gated total** | **20.4 µW** |

The always-on flip-flops and the gating cells themselves still use power, so the saving can never reach 100%.

### The saving depends on how busy the block is

When the UART is busy, most of its flip-flops are doing real work, so there is little waste to remove. Clock gating suits blocks that are idle most of the time.

### When is a clock gate worth it?

An idle gating cell uses 1.33 µW and each stopped flip-flop saves 2.06 µW. One gate can therefore stop many flip-flops for the cost of less than one. This is why designers gate groups of flip-flops, not single ones.

### Area went up slightly

The gated version is 42.5 µm² (0.8%) larger, mainly because of the three gating cells. Gating can reduce area in designs where it replaces the hold multiplexers in front of registers. That did not happen here, because both versions use the same UART code to keep the comparison fair.

### Results that could mislead

- **Speed:** the gated version reached 233 MHz and the non-gated one 211 MHz. This comes from how synthesis arranged the logic. It is not a benefit of clock gating.
- **Busy saving:** the power tool counts the power to drive the gated clock nets but not the main clock net, which comes from an input port. The non-gated version depends more on the main clock, so its power is understated more. The real busy saving is probably higher than 10.6%.

## 7. A bug found along the way

In an early run, the gated clock counters were one higher than expected. The UART was correct, but the testbench held reset low from time 0, so there was no falling edge to trigger it. The state was unknown (X) until the first clock edge, and the simulator counted the change from 0 to X as an extra clock edge.

Starting reset high and then pulling it low fixed the problem. It also showed why the testbench counts clock edges and does not only compare outputs: the outputs had matched all along.

## 8. How this compares with other low-power methods

| Method | What it does | Reduces dynamic power | Reduces leakage |
| --- | --- | --- | --- |
| **Clock gating** | Stops the clock to idle blocks | Yes | No |
| Power gating | Turns off the supply to idle blocks | Yes | Yes |
| Voltage and frequency scaling | Lowers V and f when less speed is needed | Yes | Partly |

Clock gating is usually the first choice because it is simple, blocks wake up at once and they keep their data. Leakage was only about 0.002 µW here, so there was no reason to use power gating.

Synthesis tools can also insert clock gates automatically. In this project they were placed by hand, one per block, to study the latch, the wake-up timing and the stuck-pulse problem directly.

## 9. Conclusion

Clock gating kept the UART's behavior the same, added 0.8% area and cut idle dynamic power from 191.5 µW to 20.4 µW. The benefit comes from the idle time, so it is large for a UART in normal use and small for one that never stops.
