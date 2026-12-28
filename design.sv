// ============================================================
// Clock-gated UART in SystemVerilog
// Frame: 1 start bit, 8 data bits (LSB first), 1 stop bit
//
// CLOCK_GATING = 0 : baseline, every flip-flop gets clk all the time
// CLOCK_GATING = 1 : each block gets a clock only when it has work
//
// Both versions use exactly the same UART code. Only the clock_gate
// module behaves differently, so the power comparison is fair.
// ============================================================


// ------------------------------------------------------------
// Clock gate: a latch followed by an AND gate.
// The latch is open only while clk is low, so the enable cannot
// change while clk is high. That prevents glitches on gclk.
// ------------------------------------------------------------
module clock_gate #(parameter CLOCK_GATING = 1) (
    input  logic clk,
    input  logic enable,
    input  logic test_en,      // 1 = keep the clock on (test mode)
    output logic gclk
);
    generate
        if (CLOCK_GATING) begin : gated
`ifdef SKY130
            // Real chip: use the clock-gating cell from the library
            sky130_fd_sc_hd__dlclkp_1 u_icg (
                .CLK  (clk),
                .GATE (enable | test_en),
                .GCLK (gclk)
            );
`else
            // Simulation: the same behaviour written by hand
            logic latch_out;

            always_latch
                if (!clk) latch_out <= enable | test_en;

            assign gclk = clk & latch_out;
`endif
        end
        else begin : not_gated
            assign gclk = clk;
        end
    endgenerate
endmodule


// ------------------------------------------------------------
// Reset synchronizer: reset starts at once, ends on a clock edge
// ------------------------------------------------------------
module reset_sync (
    input  logic clk,
    input  logic rst_n,
    output logic rst_sync_n
);
    logic stage1;

    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            stage1     <= 1'b0;
            rst_sync_n <= 1'b0;
        end
        else begin
            stage1     <= 1'b1;
            rst_sync_n <= stage1;
        end
endmodule


// ------------------------------------------------------------
// Receive synchronizer and falling-edge detector (always on).
// The serial input can change at any time, so it passes through
// two flip-flops before the design uses it.
// ------------------------------------------------------------
module rx_sync (
    input  logic clk,
    input  logic rst_n,
    input  logic rx_pin,
    output logic rx_in,
    output logic falling_edge
);
    logic stage1, previous;

    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            stage1   <= 1'b1;      // the line idles high
            rx_in    <= 1'b1;
            previous <= 1'b1;
        end
        else begin
            stage1   <= rx_pin;
            rx_in    <= stage1;
            previous <= rx_in;
        end

    assign falling_edge = previous & ~rx_in;
endmodule


// ------------------------------------------------------------
// UART transmitter. clk here is the gated clock.
// ------------------------------------------------------------
module uart_tx (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        start,
    input  logic [7:0]  data,
    input  logic [15:0] clks_per_bit,
    output logic        txd,
    output logic        busy
);
    typedef enum logic [1:0] {IDLE, START, DATA, STOP} state_t;
    state_t state;

    logic [15:0] clk_count;
    logic [2:0]  bit_count;
    logic [7:0]  shift_reg;
    logic        bit_done;

    assign busy     = (state != IDLE);
    assign bit_done = (clk_count == clks_per_bit - 16'd1);

    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            state     <= IDLE;
            clk_count <= 16'd0;
            bit_count <= 3'd0;
            shift_reg <= 8'd0;
            txd       <= 1'b1;
        end
        else begin
            case (state)
                IDLE:
                    if (start) begin
                        shift_reg <= data;
                        clk_count <= 16'd0;
                        bit_count <= 3'd0;
                        txd       <= 1'b0;             // start bit
                        state     <= START;
                    end

                START:
                    if (bit_done) begin
                        clk_count <= 16'd0;
                        txd       <= shift_reg[0];     // first data bit
                        state     <= DATA;
                    end
                    else clk_count <= clk_count + 16'd1;

                DATA:
                    if (bit_done) begin
                        clk_count <= 16'd0;
                        if (bit_count == 3'd7) begin
                            txd   <= 1'b1;             // stop bit
                            state <= STOP;
                        end
                        else begin
                            txd       <= shift_reg[1]; // next data bit
                            shift_reg <= shift_reg >> 1;
                            bit_count <= bit_count + 3'd1;
                        end
                    end
                    else clk_count <= clk_count + 16'd1;

                STOP:
                    if (bit_done) begin
                        clk_count <= 16'd0;
                        state     <= IDLE;
                    end
                    else clk_count <= clk_count + 16'd1;

                default: state <= IDLE;
            endcase
        end
endmodule


// ------------------------------------------------------------
// UART receiver. clk here is the gated clock.
//
// done and frame_error are NOT flip-flops. They are decoded from
// the state in the last busy cycle. A registered pulse would get
// stuck at 1, because the clock stops right after that cycle.
// ------------------------------------------------------------
module uart_rx (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        start,         // falling edge seen
    input  logic        rx_in,         // synchronized serial input
    input  logic [15:0] clks_per_bit,
    output logic [7:0]  data,
    output logic        busy,
    output logic        done,          // good byte received
    output logic        frame_error    // stop bit was low
);
    typedef enum logic [1:0] {IDLE, START, DATA, STOP} state_t;
    state_t state;

    logic [15:0] clk_count;
    logic [2:0]  bit_count;
    logic [7:0]  shift_reg;
    logic        bit_done, half_done;

    assign busy        = (state != IDLE);
    assign bit_done    = (clk_count == clks_per_bit - 16'd1);
    assign half_done   = (clk_count == (clks_per_bit >> 1) - 16'd1);
    assign done        = (state == STOP) & bit_done &  rx_in;
    assign frame_error = (state == STOP) & bit_done & ~rx_in;

    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            state     <= IDLE;
            clk_count <= 16'd0;
            bit_count <= 3'd0;
            shift_reg <= 8'd0;
            data      <= 8'd0;
        end
        else begin
            case (state)
                IDLE:
                    if (start) begin
                        clk_count <= 16'd0;
                        bit_count <= 3'd0;
                        state     <= START;
                    end

                START:                                 // middle of start bit
                    if (half_done) begin
                        clk_count <= 16'd0;
                        if (rx_in) state <= IDLE;      // it was only a glitch
                        else       state <= DATA;
                    end
                    else clk_count <= clk_count + 16'd1;

                DATA:                                  // middle of each data bit
                    if (bit_done) begin
                        clk_count <= 16'd0;
                        shift_reg <= {rx_in, shift_reg[7:1]};
                        bit_count <= bit_count + 3'd1;
                        if (bit_count == 3'd7) state <= STOP;
                    end
                    else clk_count <= clk_count + 16'd1;

                STOP:                                  // middle of stop bit
                    if (bit_done) begin
                        clk_count <= 16'd0;
                        if (rx_in) data <= shift_reg;
                        state <= IDLE;
                    end
                    else clk_count <= clk_count + 16'd1;

                default: state <= IDLE;
            endcase
        end
endmodule


// ------------------------------------------------------------
// Top level: registers, status flags, clock enables
//
// addr 0 CTRL     [0] uart_en  [1] loopback
// addr 1 STATUS   [0] tx_busy  [1] rx_valid  [2] frame_err  [3] overrun
// addr 2 DIV_L    clocks per bit, low byte
// addr 3 DIV_H    clocks per bit, high byte
// addr 4 DATA     write = send a byte, read = received byte
// addr 5 CLK_STAT [0] TX clock enabled  [1] RX clock enabled
// ------------------------------------------------------------
module uart_top #(parameter CLOCK_GATING = 1) (
    input  logic       clk,
    input  logic       rst_n,
    input  logic       test_en,
    input  logic [2:0] addr,
    input  logic       wr_en,
    input  logic       rd_en,
    input  logic [7:0] wdata,
    output logic [7:0] rdata,
    output logic       irq,
    input  logic       uart_rxd,
    output logic       uart_txd
);
    logic        rst_sync_n;
    logic        uart_en, loopback;
    logic [15:0] clks_per_bit;
    logic        tx_busy, rx_busy, rx_done, rx_error;
    logic        rx_valid, frame_err, overrun;
    logic        rx_pin, rx_in, falling_edge;
    logic [7:0]  rx_data;

    reset_sync u_reset (.clk(clk), .rst_n(rst_n), .rst_sync_n(rst_sync_n));

    // ---------------- requests that start some work ----------------
    logic tx_start, rx_start, cfg_write, data_read, status_write;

    assign tx_start     = wr_en & (addr == 3'd4) & uart_en & ~tx_busy;
    assign rx_start     = falling_edge & uart_en & ~rx_busy;
    assign cfg_write    = wr_en & ((addr == 3'd0) | (addr == 3'd2) | (addr == 3'd3));
    assign data_read    = rd_en & (addr == 3'd4);
    assign status_write = wr_en & (addr == 3'd1);

    // ---------------- clock enables and gated clocks ----------------
    // Each enable includes the start request, so the first gated
    // clock edge arrives in time and no cycle is lost.
    logic tx_clk_en, rx_clk_en;
    logic gclk_tx, gclk_rx, gclk_cfg;

    assign tx_clk_en = tx_start | tx_busy;
    assign rx_clk_en = rx_start | rx_busy;

    clock_gate #(.CLOCK_GATING(CLOCK_GATING)) u_cg_tx
        (.clk(clk), .enable(tx_clk_en), .test_en(test_en), .gclk(gclk_tx));
    clock_gate #(.CLOCK_GATING(CLOCK_GATING)) u_cg_rx
        (.clk(clk), .enable(rx_clk_en), .test_en(test_en), .gclk(gclk_rx));
    clock_gate #(.CLOCK_GATING(CLOCK_GATING)) u_cg_cfg
        (.clk(clk), .enable(cfg_write), .test_en(test_en), .gclk(gclk_cfg));

    // ---------------- configuration registers (gated) ----------------
    always_ff @(posedge gclk_cfg or negedge rst_sync_n)
        if (!rst_sync_n) begin
            uart_en      <= 1'b0;
            loopback     <= 1'b0;
            clks_per_bit <= 16'd434;       // 50 MHz / 115200 baud
        end
        else if (cfg_write) begin
            case (addr)
                3'd0: begin
                    uart_en  <= wdata[0];
                    loopback <= wdata[1];
                end
                3'd2:    clks_per_bit[7:0]  <= wdata;
                3'd3:    clks_per_bit[15:8] <= wdata;
                default: ;
            endcase
        end

    // ---------------- transmitter and receiver ----------------
    uart_tx u_tx (
        .clk(gclk_tx), .rst_n(rst_sync_n),
        .start(tx_start), .data(wdata), .clks_per_bit(clks_per_bit),
        .txd(uart_txd), .busy(tx_busy)
    );

    assign rx_pin = loopback ? uart_txd : uart_rxd;

    rx_sync u_sync (
        .clk(clk), .rst_n(rst_sync_n), .rx_pin(rx_pin),
        .rx_in(rx_in), .falling_edge(falling_edge)
    );

    uart_rx u_rx (
        .clk(gclk_rx), .rst_n(rst_sync_n),
        .start(rx_start), .rx_in(rx_in), .clks_per_bit(clks_per_bit),
        .data(rx_data), .busy(rx_busy), .done(rx_done), .frame_error(rx_error)
    );

    // ---------------- status flags (always on) ----------------
    // If a flag is set and cleared in the same cycle, set wins.
    always_ff @(posedge clk or negedge rst_sync_n)
        if (!rst_sync_n) begin
            rx_valid  <= 1'b0;
            frame_err <= 1'b0;
            overrun   <= 1'b0;
        end
        else begin
            if (rx_done)        rx_valid <= 1'b1;
            else if (data_read) rx_valid <= 1'b0;

            if (rx_error)                     frame_err <= 1'b1;
            else if (status_write & wdata[2]) frame_err <= 1'b0;

            if (rx_done & rx_valid & ~data_read) overrun <= 1'b1;
            else if (status_write & wdata[3])    overrun <= 1'b0;
        end

    assign irq = rx_valid;

    // ---------------- read data ----------------
    logic [7:0] div_low, div_high;

    assign div_low  = clks_per_bit[7:0];
    assign div_high = clks_per_bit[15:8];

    always_comb
        case (addr)
            3'd0:    rdata = {6'b0, loopback, uart_en};
            3'd1:    rdata = {4'b0, overrun, frame_err, rx_valid, tx_busy};
            3'd2:    rdata = div_low;
            3'd3:    rdata = div_high;
            3'd4:    rdata = rx_data;
            3'd5:    rdata = {6'b0, rx_clk_en, tx_clk_en};
            default: rdata = 8'd0;
        endcase
endmodule
