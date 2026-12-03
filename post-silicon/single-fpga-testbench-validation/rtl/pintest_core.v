// Cable check core (role "pintest"): every link pin is a JTAG-controlled GPIO.
// See tcl/pintest_access.tcl for the commands and tcl/link_pins.tcl for the
// pin order (pin i = i-th entry of $link_pins).
//
// Registers (byte address):
//   0x00 ID     C0F1CAB1
//   0x04 OE     [N-1:0] 1 = drive the pin (reset: all hi-Z, pins have pull-downs)
//   0x08 OUT    [N-1:0] drive level
//   0x0C BLINK  [N-1:0] 1 = toggle the drive level at ~0.5 Hz (for a multimeter)
//   0x10 IN     [N-1:0] pad level, synchronized (read only)
//   0x14 INFO   [7:0] N, [8] blink phase
module pintest_core #(
    parameter N = 25,
    parameter CLK_HZ = 125000000
) (
    input  wire        clk,
    input  wire        aresetn,

    // AXI4 slave
    input  wire [0:0]  s_axi_awid,
    input  wire [31:0] s_axi_awaddr,
    input  wire [7:0]  s_axi_awlen,
    input  wire [2:0]  s_axi_awsize,
    input  wire [1:0]  s_axi_awburst,
    input  wire        s_axi_awvalid,
    output wire        s_axi_awready,
    input  wire [31:0] s_axi_wdata,
    input  wire [3:0]  s_axi_wstrb,
    input  wire        s_axi_wlast,
    input  wire        s_axi_wvalid,
    output wire        s_axi_wready,
    output wire [0:0]  s_axi_bid,
    output wire [1:0]  s_axi_bresp,
    output wire        s_axi_bvalid,
    input  wire        s_axi_bready,
    input  wire [0:0]  s_axi_arid,
    input  wire [31:0] s_axi_araddr,
    input  wire [7:0]  s_axi_arlen,
    input  wire [2:0]  s_axi_arsize,
    input  wire [1:0]  s_axi_arburst,
    input  wire        s_axi_arvalid,
    output wire        s_axi_arready,
    output wire [0:0]  s_axi_rid,
    output wire [31:0] s_axi_rdata,
    output wire [1:0]  s_axi_rresp,
    output wire        s_axi_rlast,
    output wire        s_axi_rvalid,
    input  wire        s_axi_rready,

    // Pins (to IOBUFs: T = ~pin_oe)
    output wire [N-1:0] pin_oe,
    output wire [N-1:0] pin_out,
    input  wire [N-1:0] pin_in,

    output wire        any_driven,
    output wire        mismatch,      // a driven pin doesn't read back its level
    output wire        blink_phase
);

    localparam [31:0] ID_VALUE = 32'hC0F1CAB1;

    wire        m_en;
    wire [3:0]  m_we;
    wire [7:0]  m_addr;
    wire [31:0] m_wdata;
    reg  [31:0] m_rdata;
    reg         m_rvalid;

    axi4_slave_native #(
        .ADDR_WIDTH(8),
        .ID_WIDTH(1)
    ) axi_slave (
        .aclk(clk), .aresetn(aresetn),
        .s_axi_awid(s_axi_awid), .s_axi_awaddr(s_axi_awaddr), .s_axi_awlen(s_axi_awlen),
        .s_axi_awsize(s_axi_awsize), .s_axi_awburst(s_axi_awburst),
        .s_axi_awvalid(s_axi_awvalid), .s_axi_awready(s_axi_awready),
        .s_axi_wdata(s_axi_wdata), .s_axi_wstrb(s_axi_wstrb), .s_axi_wlast(s_axi_wlast),
        .s_axi_wvalid(s_axi_wvalid), .s_axi_wready(s_axi_wready),
        .s_axi_bid(s_axi_bid), .s_axi_bresp(s_axi_bresp), .s_axi_bvalid(s_axi_bvalid),
        .s_axi_bready(s_axi_bready),
        .s_axi_arid(s_axi_arid), .s_axi_araddr(s_axi_araddr), .s_axi_arlen(s_axi_arlen),
        .s_axi_arsize(s_axi_arsize), .s_axi_arburst(s_axi_arburst),
        .s_axi_arvalid(s_axi_arvalid), .s_axi_arready(s_axi_arready),
        .s_axi_rid(s_axi_rid), .s_axi_rdata(s_axi_rdata), .s_axi_rresp(s_axi_rresp),
        .s_axi_rlast(s_axi_rlast), .s_axi_rvalid(s_axi_rvalid), .s_axi_rready(s_axi_rready),
        .m_en(m_en), .m_we(m_we), .m_addr(m_addr), .m_wdata(m_wdata),
        .m_rdata(m_rdata), .m_rvalid(m_rvalid)
    );

    localparam R_ID = 4'd0, R_OE = 4'd1, R_OUT = 4'd2, R_BLINK = 4'd3, R_IN = 4'd4, R_INFO = 4'd5;

    wire [3:0] reg_idx = m_addr[5:2];
    wire       reg_wr  = m_en && (m_we != 4'b0000);
    wire       reg_rd  = m_en && (m_we == 4'b0000);

    reg [N-1:0] oe, out, blink;

    always @(posedge clk) begin
        if (!aresetn) begin
            oe <= {N{1'b0}}; out <= {N{1'b0}}; blink <= {N{1'b0}};
        end else if (reg_wr) begin
            case (reg_idx)
                R_OE:    oe    <= m_wdata[N-1:0];
                R_OUT:   out   <= m_wdata[N-1:0];
                R_BLINK: blink <= m_wdata[N-1:0];
                default: ;
            endcase
        end
    end

    // ~0.5 Hz blink: 1 s high, 1 s low
    localparam HALF = CLK_HZ - 1;
    reg [31:0] tick_cnt;
    reg        phase;
    always @(posedge clk) begin
        if (!aresetn) begin
            tick_cnt <= 32'd0; phase <= 1'b0;
        end else if (tick_cnt == HALF) begin
            tick_cnt <= 32'd0; phase <= ~phase;
        end else begin
            tick_cnt <= tick_cnt + 32'd1;
        end
    end

    wire [N-1:0] level = out ^ (blink & {N{phase}});
    assign pin_oe  = oe;
    assign pin_out = level;

    (* ASYNC_REG = "TRUE" *) reg [N-1:0] in_meta, in_sync;
    always @(posedge clk) begin
        in_meta <= pin_in;
        in_sync <= in_meta;
    end

    assign any_driven  = |oe;
    assign mismatch    = |((in_sync ^ level) & oe);
    assign blink_phase = phase;

    always @(posedge clk) begin
        m_rvalid <= reg_rd;
        case (reg_idx)
            R_ID:    m_rdata <= ID_VALUE;
            R_OE:    m_rdata <= {{(32-N){1'b0}}, oe};
            R_OUT:   m_rdata <= {{(32-N){1'b0}}, out};
            R_BLINK: m_rdata <= {{(32-N){1'b0}}, blink};
            R_IN:    m_rdata <= {{(32-N){1'b0}}, in_sync};
            R_INFO:  m_rdata <= {23'd0, phase, N[7:0]};
            default: m_rdata <= 32'd0;
        endcase
    end

endmodule
