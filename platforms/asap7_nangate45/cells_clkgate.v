module OPENROAD_CLKGATE (CK, E, GCK);
  input CK;
  input E;
  output GCK;

`ifdef OPENROAD_CLKGATE

CLKGATETST_X1 latch (.CK(CK), .E(E), .SE(1'b0), .GCK(GCK));

`else

assign GCK = CK;

`endif

endmodule