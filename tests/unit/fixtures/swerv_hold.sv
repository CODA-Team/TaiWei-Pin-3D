// Functional models only. Check the enable at the actual SweRV register,
// with no preprocessor defines that could conceal a clock bypass.
module CLKGATE_X1(input CK, E, output GCK);
  reg enabled;
  always @* if (!CK) enabled = E;
  assign GCK = CK & enabled;
endmodule

module CLKGATETST_X1(input CK, E, SE, output GCK);
  CLKGATE_X1 gate (.CK(CK), .E(E | SE), .GCK(GCK));
endmodule

module ICGx1_ASAP7_75t_R(input CLK, ENA, SE, output GCLK);
  CLKGATE_X1 gate (.CK(CLK), .E(ENA | SE), .GCK(GCLK));
endmodule

module swerv_hold(input clk, rst_l);
  reg [3:0] cycle;
  wire [31:0] data;
  rvdffe_WIDTH32 dut (
    .clk(clk), .rst_l(rst_l), .en(cycle == 1), .scan_mode(cycle == 4),
    .din({28'b0, cycle}), .dout(data)
  );

  // Change inputs while the clock is low and sample after the active edge.
  always @(negedge clk or negedge rst_l)
    if (!rst_l) cycle <= 0;
    else cycle <= cycle + 1;

  reg [31:0] sampled;
  always @(negedge clk) sampled <= data;
  always @* begin
    if (rst_l && cycle >= 2 && cycle < 5) assert(sampled == 1);
    if (rst_l && cycle >= 5) assert(sampled == 4);
  end
endmodule
