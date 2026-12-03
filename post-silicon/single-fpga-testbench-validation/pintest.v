// Cable check top level (role "pintest"): JTAG-AXI + pintest_core, with every
// link pin (tcl/link_pins.tcl order) on an IOBUF. Pins idle hi-Z (pull-down)
// and are only driven on command from tcl/pintest_access.tcl.
module pintest #(
    parameter N = 25
) (
    input  wire         refclk_125,
    input  wire [1:0]   sw,
    input  wire [3:0]   btn,
    output wire [3:0]   led,

    inout  wire [N-1:0] link_io
);

    wire clk = refclk_125;

    // sw[0] up holds reset (all pins hi-Z)
    reg [2:0] rst_sync = 3'b000;
    always @(posedge clk or posedge sw[0]) begin
        if (sw[0]) rst_sync <= 3'b000;
        else       rst_sync <= {rst_sync[1:0], 1'b1};
    end
    wire aresetn = rst_sync[2];

    wire [0:0]  awid, bid, arid, rid;
    wire [31:0] awaddr, araddr, wdata, rdata;
    wire [7:0]  awlen, arlen;
    wire [2:0]  awsize, arsize;
    wire [1:0]  awburst, arburst, bresp, rresp;
    wire [3:0]  wstrb;
    wire        awvalid, awready, wlast, wvalid, wready, bvalid, bready;
    wire        arvalid, arready, rlast, rvalid, rready;

    jtag_axi_0 jtag_axi (
        .aclk(clk), .aresetn(aresetn),
        .m_axi_awid(awid), .m_axi_awaddr(awaddr), .m_axi_awlen(awlen), .m_axi_awsize(awsize),
        .m_axi_awburst(awburst), .m_axi_awlock(), .m_axi_awcache(), .m_axi_awprot(),
        .m_axi_awqos(), .m_axi_awvalid(awvalid), .m_axi_awready(awready),
        .m_axi_wdata(wdata), .m_axi_wstrb(wstrb), .m_axi_wlast(wlast),
        .m_axi_wvalid(wvalid), .m_axi_wready(wready),
        .m_axi_bid(bid), .m_axi_bresp(bresp), .m_axi_bvalid(bvalid), .m_axi_bready(bready),
        .m_axi_arid(arid), .m_axi_araddr(araddr), .m_axi_arlen(arlen), .m_axi_arsize(arsize),
        .m_axi_arburst(arburst), .m_axi_arlock(), .m_axi_arcache(), .m_axi_arprot(),
        .m_axi_arqos(), .m_axi_arvalid(arvalid), .m_axi_arready(arready),
        .m_axi_rid(rid), .m_axi_rdata(rdata), .m_axi_rresp(rresp), .m_axi_rlast(rlast),
        .m_axi_rvalid(rvalid), .m_axi_rready(rready)
    );

    wire [N-1:0] pin_oe, pin_out, pin_in;
    wire         any_driven, mismatch, blink_phase;

    pintest_core #(.N(N), .CLK_HZ(125000000)) core (
        .clk(clk), .aresetn(aresetn),
        .s_axi_awid(awid), .s_axi_awaddr(awaddr), .s_axi_awlen(awlen), .s_axi_awsize(awsize),
        .s_axi_awburst(awburst), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(wdata), .s_axi_wstrb(wstrb), .s_axi_wlast(wlast),
        .s_axi_wvalid(wvalid), .s_axi_wready(wready),
        .s_axi_bid(bid), .s_axi_bresp(bresp), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
        .s_axi_arid(arid), .s_axi_araddr(araddr), .s_axi_arlen(arlen), .s_axi_arsize(arsize),
        .s_axi_arburst(arburst), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rid(rid), .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rlast(rlast),
        .s_axi_rvalid(rvalid), .s_axi_rready(rready),
        .pin_oe(pin_oe), .pin_out(pin_out), .pin_in(pin_in),
        .any_driven(any_driven), .mismatch(mismatch), .blink_phase(blink_phase)
    );

    genvar i;
    generate
        for (i = 0; i < N; i = i + 1) begin : pin
            IOBUF iobuf (.IO(link_io[i]), .I(pin_out[i]), .T(~pin_oe[i]), .O(pin_in[i]));
        end
    endgenerate

    // led0: heartbeat, led1: a pin is driven, led2: blink phase,
    // led3: a driven pin doesn't read back its level (shorted)
    reg [26:0] hb = 27'd0;
    always @(posedge clk) hb <= hb + 27'd1;
    assign led = {mismatch, blink_phase, any_driven, hb[26]};

endmodule
