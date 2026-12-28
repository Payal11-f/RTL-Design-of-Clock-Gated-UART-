// Self-checking testbench: gated (_g) and baseline (_b) UARTs run
// side by side on the same inputs and must match on every clock.
`timescale 1ns/1ps

module tb;
    logic       clk = 0, rst_n = 1, test_en = 0, wr_en = 0, rd_en = 0, rxd = 1;
    logic [2:0] addr = 0;
    logic [7:0] wdata = 0, rdata_g, rdata_b, b, seen;
    logic       irq_g, irq_b, txd_g, txd_b;
    int         errors = 0, checks = 0, n, start;
    int         clk_edges = 0, tx_edges = 0, rx_edges = 0, cfg_edges = 0;
    int         expected = 0;      // gated clock edges there should be

    uart_top #(.CLOCK_GATING(1)) u_gated (.clk(clk), .rst_n(rst_n), .test_en(test_en),
        .addr(addr), .wr_en(wr_en), .rd_en(rd_en), .wdata(wdata), .rdata(rdata_g),
        .irq(irq_g), .uart_rxd(rxd), .uart_txd(txd_g));
    uart_top #(.CLOCK_GATING(0)) u_base (.clk(clk), .rst_n(rst_n), .test_en(test_en),
        .addr(addr), .wr_en(wr_en), .rd_en(rd_en), .wdata(wdata), .rdata(rdata_b),
        .irq(irq_b), .uart_rxd(rxd), .uart_txd(txd_b));

    always #10 clk = ~clk;         // 50 MHz

    // ---------- checked on every clock ----------
    always @(posedge u_gated.gclk_tx)  tx_edges  = tx_edges + 1;
    always @(posedge u_gated.gclk_rx)  rx_edges  = rx_edges + 1;
    always @(posedge u_gated.gclk_cfg) cfg_edges = cfg_edges + 1;
    always @(posedge clk) begin
        clk_edges = clk_edges + 1;
        expected  = expected + (u_gated.tx_clk_en | test_en)
                  + (u_gated.rx_clk_en | test_en) + (u_gated.cfg_write | test_en);
        if (rst_n && {rdata_g, irq_g, txd_g} !== {rdata_b, irq_b, txd_b})
            errors = errors + 1;
    end

    // ---------- helper tasks ----------
    task check(input logic [31:0] got, input logic [31:0] want);
        checks = checks + 1;
        if (got !== want) begin
            errors = errors + 1;
            $display("  FAIL at %0t: got %0h, expected %0h", $time, got, want);
        end
    endtask

    task wait_clks(input int count);
        repeat (count) @(negedge clk);
    endtask

    task write_reg(input logic [2:0] a, input logic [7:0] d);
        addr = a; wdata = d; wr_en = 1; wait_clks(1); wr_en = 0;
    endtask

    task read_check(input logic [2:0] a, input logic [7:0] want);
        addr = a; rd_en = 1;
        @(posedge clk) check(rdata_g, want);
        @(negedge clk) rd_en = 0;
    endtask

    task wait_idle;
        wait_clks(4);
        while (u_base.tx_busy | u_base.rx_busy) wait_clks(1);
        wait_clks(4);
    endtask

    // Drive one frame into rxd (stop = 0 makes a bad stop bit)
    task drive_rx(input logic [7:0] d, input int clks, input logic stop);
        rxd = 0; wait_clks(clks);
        for (int i = 0; i < 8; i++) begin rxd = d[i]; wait_clks(clks); end
        rxd = stop; wait_clks(clks);
        rxd = 1; wait_idle;
    endtask

    // Send one byte at 16 clocks per bit and decode the txd pin
    task send_check(input logic [7:0] d);
        write_reg(4, d);
        wait_clks(8); check(txd_g, 0);
        for (int i = 0; i < 8; i++) begin wait_clks(16); seen[i] = txd_g; end
        wait_clks(16); check(txd_g, 1); check(seen, d);
        wait_clks(16);
    endtask

    // Send bytes for 1 ms, then report how many clock edges were saved.
    // Flip-flops: TX 30, RX 37, config 18, always on 8, total 93
    task activity(input int bytes);
        start = clk_edges;
        tx_edges = 0; rx_edges = 0; cfg_edges = 0; expected = 0;
        repeat (bytes) begin
            write_reg(4, 8'h55);
            while (u_base.tx_busy) wait_clks(1);
        end
        wait_clks(50000 - (clk_edges - start));
        check(tx_edges + rx_edges + cfg_edges, expected);
        $display("  %0d bytes in 1 ms: %0.1f%% fewer flip-flop clock edges", bytes,
            100.0 - (30.0*tx_edges + 37.0*rx_edges + 18.0*cfg_edges + 8.0*50000) / (93.0*500));
    endtask

    // ---------- the tests ----------
    initial begin
        $dumpfile("dump.vcd"); $dumpvars(0, tb);

        $display("T1  Reset values");
        #1 rst_n = 0; wait_clks(3); rst_n = 1; wait_clks(4);
        read_check(0, 0); read_check(1, 0); read_check(2, 8'hB2);
        read_check(3, 1); read_check(4, 0); read_check(5, 0); check(txd_g, 1);

        $display("T2  Register write and read");
        write_reg(2, 8'h5A); read_check(2, 8'h5A);
        write_reg(3, 8'hA5); read_check(3, 8'hA5);
        write_reg(0, 8'hFE); read_check(0, 8'h02);

        $display("T3  Write ignored while disabled");
        write_reg(0, 0); write_reg(4, 8'h55); read_check(1, 0);

        $display("T4  Transmit");
        write_reg(0, 1); write_reg(2, 16); write_reg(3, 0);
        send_check(8'h00); send_check(8'hFF); send_check(8'h55); send_check(8'hA5);

        $display("T5  Frame length, write ignored while busy");
        write_reg(4, 8'h3C);
        n = clk_edges; wait_clks(40); write_reg(4, 8'hFF);
        while (u_gated.tx_busy) wait_clks(1);
        check(clk_edges - n, 160);                 // 10 bits x 16 clocks
        wait_clks(20); check(u_gated.tx_busy, 0);

        $display("T6  Receive");
        for (int k = 0; k < 4; k++) begin
            b = 8'h33 * k + 8'h0F;
            drive_rx(b, 16, 1); check(irq_g, 1);
            read_check(4, b); read_check(1, 0);
        end

        $display("T7  Glitch ignored");
        rxd = 0; wait_clks(3); rxd = 1; wait_idle; read_check(1, 0);

        $display("T8  Bad stop bit, line stuck low");
        drive_rx(8'h77, 16, 0); read_check(1, 4);  // frame_err
        write_reg(1, 4);
        rxd = 0; wait_clks(400); read_check(1, 4);
        read_check(5, 0);                          // clocks have stopped
        rxd = 1; wait_clks(10); write_reg(1, 4); read_check(1, 0);

        $display("T9  Overrun");
        drive_rx(8'h11, 16, 1); drive_rx(8'h22, 16, 1);
        read_check(1, 8'h0A); read_check(4, 8'h22);
        write_reg(1, 8); read_check(1, 0);

        $display("T10 40 random bytes in loopback");
        write_reg(0, 3);
        repeat (40) begin
            b = $urandom; write_reg(4, b);
            while (u_base.tx_busy) wait_clks(1);
            read_check(4, b);
        end
        read_check(1, 0);

        $display("T11 115200 baud, sender exact, 2%% fast, 2%% slow");
        write_reg(0, 1); write_reg(2, 8'hB2); write_reg(3, 1);
        drive_rx(8'hC5, 434, 1); read_check(4, 8'hC5);
        drive_rx(8'h9A, 425, 1); read_check(4, 8'h9A);
        drive_rx(8'h65, 443, 1); read_check(4, 8'h65);

        $display("T12 test_en keeps all clocks on");
        n = tx_edges + rx_edges + cfg_edges;
        test_en = 1; wait_clks(50); test_en = 0; wait_clks(5);
        check(tx_edges + rx_edges + cfg_edges - n, 150);
        check(tx_edges + rx_edges + cfg_edges, expected);

        $display("Clock activity at 115200 baud");
        activity(0); activity(1);
        write_reg(0, 3); activity(11);

        if (errors == 0) $display("ALL TESTS PASSED (%0d checks)", checks);
        else             $display("FAILED: %0d errors", errors);
        $finish;
    end
endmodule
