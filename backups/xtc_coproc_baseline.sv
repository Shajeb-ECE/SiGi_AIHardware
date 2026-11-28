
module xtc_coproc (
  input  logic         clk,
  input  logic         rst_n,

  input  logic         pcpi_valid,
  input  logic [31:0]  pcpi_insn,
  input  logic [31:0]  pcpi_rs1,
  input  logic [31:0]  pcpi_rs2,

  output logic         pcpi_wr,
  output logic [31:0]  pcpi_rd,
  output logic         pcpi_wait,
  output logic         pcpi_ready,

  output logic         dtcm_b_req,
  output logic         dtcm_b_we,
  output logic [31:0]  dtcm_b_addr,
  output logic [127:0] dtcm_b_wdata,
  output logic [15:0]  dtcm_b_wmask,
  input  logic [127:0] dtcm_b_rdata,

  output logic         trace_vd_valid,
  output logic [3:0]   trace_vd_idx,
  output logic [127:0] trace_vd_data
);

  localparam logic [6:0] CUSTOM0 = 7'h0B;
  localparam logic [6:0] CUSTOM1 = 7'h2B;

  typedef enum logic [1:0] {
    XTC_IDLE,
    XTC_EXEC,
    XTC_MEM_WAIT,
    XTC_COMPLETE
  } xtc_state_t;

  xtc_state_t state;

  logic [127:0] vreg [0:15];

  
  logic [31:0] rs1_reg;
  logic [5:0] rs2_reg;

  logic [4:0] rd_reg;
  logic [3:0] rs1_idx_reg;
  logic [3:0] rs2_idx_reg;

  logic [2:0] funct3_reg;
  logic [6:0] funct7_reg;
  logic [6:0] opcode_reg;

  logic [31:0] mem_addr_reg;
  logic [127:0] store_data_reg;

  logic [31:0] result_reg;
  logic scalar_write;
  logic vector_write;

  logic [3:0] vector_dest;
  logic [127:0] vector_result;

  

  integer i;
  
  // ------------------------------------------------------------
  // Instruction encoding validation
  // ------------------------------------------------------------

  function automatic logic xtc_encoding_valid(
    input logic [31:0] insn
  );
    logic [6:0] opcode;
    logic [6:0] funct7;
    logic [2:0] funct3;
    logic [4:0] rd;
    logic [4:0] rs1;
    logic [4:0] rs2;

    begin
      opcode = insn[6:0];
      funct3 = insn[14:12];
      rd     = insn[11:7];
      rs1    = insn[19:15];
      rs2    = insn[24:20];
      funct7 = insn[31:25];

      xtc_encoding_valid = 1'b0;

      case (opcode)

        CUSTOM0: begin
          if (!rd[4]) begin
            case (funct3)

              3'b000:
                xtc_encoding_valid = (funct7 == 0);

              3'b001:
                xtc_encoding_valid =
                    (funct7 == 0) && (rs2 == 0);

              3'b010:
                xtc_encoding_valid =
                    (funct7 == 0) &&
                    !rs1[4] && !rs2[4] &&
                    (rs2[1:0] == 0);

              3'b011:
                xtc_encoding_valid =
                    (funct7 == 0) &&
                    !rs1[4] && !rs2[4];

              // XRQ uses every funct7 bit.
              3'b100:
                xtc_encoding_valid = 1'b1;

              3'b101:
                xtc_encoding_valid =
                    (funct7[6:4] == 0) && (rs2 == 0);

              default:
                xtc_encoding_valid = 1'b0;

            endcase
          end
        end

        CUSTOM1: begin
          case (funct3)

            // XST
            3'b000:
              xtc_encoding_valid =
                  (funct7[6:4] == 0) && (rd == 0);

            // XMV.X
            3'b001:
              xtc_encoding_valid =
                  !funct7[6] && (rs1 == 0) && (rs2 == 0);

            // XMAX
            3'b010:
              xtc_encoding_valid =
                  (funct7[6:4] == 0) && (rs2 == 0);

            // XSUM
            3'b011:
              xtc_encoding_valid =
                  (funct7[6:4] == 0) && (rs2 == 0);

            // XRCP
            3'b100:
              xtc_encoding_valid =
                  (funct7 == 0) && (rs2 == 0);

            // XISQRT
            3'b101:
              xtc_encoding_valid =
                  (funct7 == 0) && (rs2 == 0);

            default:
              xtc_encoding_valid = 1'b0;

          endcase
        end

        default:
          xtc_encoding_valid = 1'b0;

      endcase
    end
  endfunction

  // ------------------------------------------------------------
  // Saturating signed 8-bit value
  // ------------------------------------------------------------

  function automatic logic [7:0] sat8(
    input logic signed [64:0] value
  );
    begin
      if (value > 65'sd127)
        sat8 = 8'h7F;
      else if (value < -65'sd128)
        sat8 = 8'h80;
      else
        sat8 = value[7:0];
    end
  endfunction

  // ------------------------------------------------------------
  // Frozen EXP lookup table
  // ------------------------------------------------------------

  function automatic logic [7:0] exp_lut(
    input logic [7:0] index
  );
    begin
      case (index)

        8'd0:  exp_lut=255;
        8'd1:  exp_lut=240;
        8'd2:  exp_lut=225;
        8'd3:  exp_lut=211;
        8'd4:  exp_lut=199;
        8'd5:  exp_lut=187;
        8'd6:  exp_lut=175;
        8'd7:  exp_lut=165;
        8'd8:  exp_lut=155;
        8'd9:  exp_lut=145;
        8'd10: exp_lut=136;
        8'd11: exp_lut=128;
        8'd12: exp_lut=120;
        8'd13: exp_lut=113;
        8'd14: exp_lut=106;
        8'd15: exp_lut=100;

        8'd16: exp_lut=94;
        8'd17: exp_lut=88;
        8'd18: exp_lut=83;
        8'd19: exp_lut=78;
        8'd20: exp_lut=73;
        8'd21: exp_lut=69;
        8'd22: exp_lut=64;
        8'd23: exp_lut=61;
        8'd24: exp_lut=57;
        8'd25: exp_lut=53;
        8'd26: exp_lut=50;
        8'd27: exp_lut=47;
        8'd28: exp_lut=44;
        8'd29: exp_lut=42;
        8'd30: exp_lut=39;
        8'd31: exp_lut=37;

        8'd32: exp_lut=35;
        8'd33: exp_lut=32;
        8'd34: exp_lut=30;
        8'd35: exp_lut=29;
        8'd36: exp_lut=27;
        8'd37: exp_lut=25;
        8'd38: exp_lut=24;
        8'd39: exp_lut=22;
        8'd40: exp_lut=21;
        8'd41: exp_lut=20;
        8'd42: exp_lut=18;
        8'd43: exp_lut=17;
        8'd44: exp_lut=16;
        8'd45: exp_lut=15;
        8'd46: exp_lut=14;
        8'd47: exp_lut=14;

        8'd48: exp_lut=13;
        8'd49: exp_lut=12;
        8'd50: exp_lut=11;
        8'd51: exp_lut=11;
        8'd52: exp_lut=10;
        8'd53: exp_lut=9;
        8'd54: exp_lut=9;
        8'd55: exp_lut=8;
        8'd56: exp_lut=8;
        8'd57: exp_lut=7;
        8'd58: exp_lut=7;
        8'd59: exp_lut=6;
        8'd60: exp_lut=6;
        8'd61: exp_lut=6;
        8'd62: exp_lut=5;
        8'd63: exp_lut=5;

        8'd64: exp_lut=5;
        8'd65: exp_lut=4;
        8'd66: exp_lut=4;
        8'd67: exp_lut=4;
        8'd68: exp_lut=4;
        8'd69: exp_lut=3;
        8'd70: exp_lut=3;
        8'd71: exp_lut=3;
        8'd72: exp_lut=3;
        8'd73: exp_lut=3;
        8'd74: exp_lut=2;
        8'd75: exp_lut=2;
        8'd76: exp_lut=2;
        8'd77: exp_lut=2;
        8'd78: exp_lut=2;
        8'd79: exp_lut=2;

        8'd80: exp_lut=2;
        8'd81: exp_lut=2;
        8'd82: exp_lut=2;
        8'd83: exp_lut=1;
        8'd84: exp_lut=1;
        8'd85: exp_lut=1;
        8'd86: exp_lut=1;
        8'd87: exp_lut=1;
        8'd88: exp_lut=1;
        8'd89: exp_lut=1;
        8'd90: exp_lut=1;
        8'd91: exp_lut=1;
        8'd92: exp_lut=1;
        8'd93: exp_lut=1;
        8'd94: exp_lut=1;
        8'd95: exp_lut=1;

        8'd96: exp_lut=1;
        8'd97: exp_lut=1;
        8'd98: exp_lut=1;
        8'd99: exp_lut=1;

        default: exp_lut=0;

      endcase
    end
  endfunction

  // ------------------------------------------------------------
  // XISQRT: unsigned integer square root
  // ------------------------------------------------------------

  function automatic logic [31:0] integer_sqrt(
    input logic [31:0] value
  );
    logic [31:0] low;
    logic [31:0] high;
    logic [31:0] mid;
    logic [63:0] square;
    integer n;

    begin
      low  = 0;
      high = 65536;

      for (n = 0; n < 17; n = n + 1) begin
        mid = (low + high) >> 1;
        square = mid * mid;

        if (square <= {32'b0, value})
          low = mid;
        else
          high = mid;
      end

      integer_sqrt = low;
    end
  endfunction

  // ------------------------------------------------------------
  // XMAC4
  // ------------------------------------------------------------

 
function automatic logic [127:0] calc_xmac4(
    input logic [127:0] accumulator,
    input logic [127:0] input_vector,
    input logic [511:0] weights
);
    logic signed [31:0] acc;
    logic signed [31:0] dot;
    logic signed [7:0] a;
    logic signed [7:0] b;
    integer r;
    integer c;

    begin
        calc_xmac4 = accumulator;

        for (r = 0; r < 4; r = r + 1) begin
            acc = $signed(accumulator[32*r +: 32]);
            dot = 0;

            for (c = 0; c < 16; c = c + 1) begin
                a = $signed(input_vector[8*c +: 8]);
                b = $signed(weights[128*r + 8*c +: 8]);
                dot = dot + (a * b);
            end

            calc_xmac4[32*r +: 32] = acc + dot;
        end
    end
endfunction

  // ------------------------------------------------------------
  // XADD.B
  // ------------------------------------------------------------

  function automatic logic [127:0] calc_xaddb(
    input logic [127:0] a,
    input logic [127:0] b
  );
    logic signed [8:0] sum;
    integer n;

    begin
      calc_xaddb = 0;

      for (n = 0; n < 16; n = n + 1) begin
        sum = $signed(a[8*n +: 8]) +
              $signed(b[8*n +: 8]);

        if (sum > 127)
          calc_xaddb[8*n +: 8] = 8'h7F;
        else if (sum < -128)
          calc_xaddb[8*n +: 8] = 8'h80;
        else
          calc_xaddb[8*n +: 8] = sum[7:0];
      end
    end
  endfunction

  // ------------------------------------------------------------
  // XRQ / XRQ.R
  // ------------------------------------------------------------

  function automatic logic [127:0] calc_xrq(
    input logic [127:0] destination,
    input logic [127:0] source,
    input logic signed [31:0] multiplier,
    input logic [5:0] shift,
    input logic [1:0] lane,
    input logic relu
  );
    logic signed [31:0] x;
    logic signed [64:0] product;
    logic signed [64:0] rounding;
    logic signed [64:0] scaled;
    logic [7:0] output_byte;
    integer n;
    integer offset;

    begin
      calc_xrq = destination;

      rounding = 0;
      if (shift != 0)
        rounding = 65'sd1 <<< (shift - 1);

      offset = lane * 4;

      for (n = 0; n < 4; n = n + 1) begin
        x = $signed(source[32*n +: 32]);

        product = $signed(x) * $signed(multiplier);
        scaled = product + rounding;

        if (shift != 0)
          scaled = scaled >>> shift;

        output_byte = sat8(scaled);

        if (relu && $signed(output_byte) < 0)
          output_byte = 0;

        calc_xrq[8*(offset+n) +: 8] = output_byte;
      end
    end
  endfunction

  // ------------------------------------------------------------
  // XEXP
  // ------------------------------------------------------------

  function automatic logic [127:0] calc_xexp(
    input logic [127:0] source,
    input logic [31:0] maximum
  );
    logic signed [32:0] difference;
    logic [7:0] index;
    integer n;

    begin
      calc_xexp = 0;

      for (n = 0; n < 16; n = n + 1) begin
        difference =
            $signed({maximum[31], maximum}) -
            $signed({{25{source[8*n+7]}},
                     source[8*n +: 8]});

        if (difference < 0)
          index = 0;
        else if (difference > 255)
          index = 255;
        else
          index = difference[7:0];

        calc_xexp[8*n +: 8] = exp_lut(index);
      end
    end
  endfunction

  // ------------------------------------------------------------
  // XMAX
  // ------------------------------------------------------------

  function automatic logic [31:0] calc_xmax(
    input logic [127:0] source,
    input logic [31:0] scalar
  );
    logic signed [31:0] maximum;
    logic signed [7:0] lane_value;
    integer n;

    begin
      maximum = $signed(scalar);

      for (n = 0; n < 16; n = n + 1) begin
        lane_value = $signed(source[8*n +: 8]);

       if ($signed({{24{lane_value[7]}}, lane_value}) > $signed(maximum))
    maximum = $signed({{24{lane_value[7]}}, lane_value});
      end

      calc_xmax = maximum;
    end
  endfunction

  // ------------------------------------------------------------
  // XSUM
  // ------------------------------------------------------------

  function automatic logic [31:0] calc_xsum(
    input logic [127:0] source,
    input logic [31:0] scalar
  );
    logic [31:0] total;
    integer n;

    begin
      total = scalar;

      for (n = 0; n < 16; n = n + 1)
        total = total + {24'b0, source[8*n +: 8]};

      calc_xsum = total;
    end
  endfunction

  // ------------------------------------------------------------
  // XRCP
  // ------------------------------------------------------------
function automatic logic [31:0] calc_xrcp(
    input logic [31:0] value
);
    logic [31:0] numerator;
    logic [31:0] denominator;
    logic [31:0] quotient;

    begin
        if (value == 0) begin
            calc_xrcp = 32'hFFFFFFFF;
        end
        else begin
            numerator = 32'h80000000;
            denominator = value;
            quotient = numerator / denominator;
            calc_xrcp = quotient;
        end
    end
endfunction

  // ------------------------------------------------------------
  // Combinational interface outputs
  // ------------------------------------------------------------

  always_comb begin

    pcpi_wr = 1'b0;
    pcpi_rd = result_reg;
    pcpi_wait = 1'b0;
    pcpi_ready = 1'b0;

    dtcm_b_req = 1'b0;
    dtcm_b_we = 1'b0;
    dtcm_b_addr = mem_addr_reg;
    dtcm_b_wdata = 128'b0;
    dtcm_b_wmask = 16'b0;

    trace_vd_valid = 1'b0;
    trace_vd_idx = vector_dest;
    trace_vd_data = vector_result;

    if ((state != XTC_IDLE) && (state != XTC_COMPLETE))
      pcpi_wait = 1'b1;

    if (state == XTC_COMPLETE) begin
      pcpi_ready = 1'b1;

      if (scalar_write && (rd_reg != 0))
        pcpi_wr = 1'b1;

      if (vector_write) begin
        trace_vd_valid = 1'b1;
        trace_vd_idx = vector_dest;
        trace_vd_data = vector_result;
      end
    end

    if (state == XTC_EXEC) begin

      // XLD: synchronous DTCM read request
      if ((opcode_reg == CUSTOM0) && (funct3_reg == 3'b000)) begin
        dtcm_b_req = 1'b1;
      end

      // XST: synchronous DTCM write request
      if ((opcode_reg == CUSTOM1) && (funct3_reg == 3'b000)) begin
        dtcm_b_req = 1'b1;
        dtcm_b_we = 1'b1;
        dtcm_b_wdata = store_data_reg;
        dtcm_b_wmask = 16'hFFFF;
      end

    end

  end

  // ------------------------------------------------------------
  // Sequential controller and architectural state
  // ------------------------------------------------------------

  always_ff @(posedge clk) begin

    if (!rst_n) begin

      state <= XTC_IDLE;

      rs1_reg <= 0;
      rs2_reg <= 0;

      rd_reg <= 0;
      rs1_idx_reg <= 0;
      rs2_idx_reg <= 0;

      funct3_reg <= 0;
      funct7_reg <= 0;
      opcode_reg <= 0;

      mem_addr_reg <= 0;
      store_data_reg <= 0;

      result_reg <= 0;
      scalar_write <= 0;
      vector_write <= 0;

      vector_dest <= 0;
      vector_result <= 0;

      for (i = 0; i < 16; i = i + 1)
        vreg[i] <= 128'b0;

    end else begin

      case (state)

        // ----------------------------------------------------
        // IDLE: accept a valid Xtc instruction
        // ----------------------------------------------------

      XTC_IDLE: begin

    scalar_write <= 1'b0;
    vector_write <= 1'b0;

    if (pcpi_valid &&
        ((pcpi_insn[6:0] == CUSTOM0) ||
         (pcpi_insn[6:0] == CUSTOM1)) &&
        xtc_encoding_valid(pcpi_insn)) begin

        rs1_reg <= pcpi_rs1;
        rs2_reg <= pcpi_rs2[5:0];

        rd_reg <= pcpi_insn[11:7];
        rs1_idx_reg <= pcpi_insn[18:15];
        rs2_idx_reg <= pcpi_insn[23:20];

        funct3_reg <= pcpi_insn[14:12];
        funct7_reg <= pcpi_insn[31:25];
        opcode_reg <= pcpi_insn[6:0];

        mem_addr_reg <=
            (pcpi_rs1 + pcpi_rs2) & 32'hFFFFFFF0;

        store_data_reg <= vreg[pcpi_insn[28:25]];

        state <= XTC_EXEC;
    end

end
        // ----------------------------------------------------
        // EXEC: execute the accepted instruction
        // ----------------------------------------------------

        XTC_EXEC: begin

          case (opcode_reg)

            // ================================================
            // CUSTOM-0: vector destination instructions
            // ================================================

            CUSTOM0: begin

              case (funct3_reg)

                // --------------------------------------------
                // XLD
                // --------------------------------------------

                3'b000: begin
                  vector_dest <= rd_reg[3:0];
                  state <= XTC_MEM_WAIT;
                end

                // --------------------------------------------
                // XBC.W
                // --------------------------------------------

                3'b001: begin

                  vector_result <= {
                    rs1_reg, rs1_reg,
                    rs1_reg, rs1_reg
                  };

                  vreg[rd_reg[3:0]] <= {
                    rs1_reg, rs1_reg,
                    rs1_reg, rs1_reg
                  };

                  vector_dest <= rd_reg[3:0];
                  vector_write <= 1'b1;

                  state <= XTC_COMPLETE;

                end

                // --------------------------------------------
                // XMAC4
                // --------------------------------------------
3'b010: begin

    vector_result <= calc_xmac4(
        vreg[rd_reg[3:0]],
        vreg[rs1_idx_reg[3:0]],
        {
            vreg[rs2_idx_reg + 4'd3],
            vreg[rs2_idx_reg + 4'd2],
            vreg[rs2_idx_reg + 4'd1],
            vreg[rs2_idx_reg]
        }
    );

    vreg[rd_reg[3:0]] <= calc_xmac4(
        vreg[rd_reg[3:0]],
        vreg[rs1_idx_reg[3:0]],
        {
            vreg[rs2_idx_reg + 4'd3],
            vreg[rs2_idx_reg + 4'd2],
            vreg[rs2_idx_reg + 4'd1],
            vreg[rs2_idx_reg]
        }
    );

    vector_dest <= rd_reg[3:0];
    vector_write <= 1'b1;

    state <= XTC_COMPLETE;

end
                // --------------------------------------------
                // XADD.B
                // --------------------------------------------

                3'b011: begin

                  vector_result <= calc_xaddb(
                    vreg[rs1_idx_reg[3:0]],
                    vreg[rs2_idx_reg[3:0]]
                  );

                  vreg[rd_reg[3:0]] <= calc_xaddb(
                    vreg[rs1_idx_reg[3:0]],
                    vreg[rs2_idx_reg[3:0]]
                  );

                  vector_dest <= rd_reg[3:0];
                  vector_write <= 1'b1;

                  state <= XTC_COMPLETE;

                end

                // --------------------------------------------
                // XRQ / XRQ.R
                // --------------------------------------------

                3'b100: begin

                  vector_result <= calc_xrq(
                    vreg[rd_reg[3:0]],
                    vreg[funct7_reg[3:0]],
                    $signed(rs1_reg),
                    rs2_reg[5:0],
                    funct7_reg[5:4],
                    funct7_reg[6]
                  );

                  vreg[rd_reg[3:0]] <= calc_xrq(
                    vreg[rd_reg[3:0]],
                    vreg[funct7_reg[3:0]],
                    $signed(rs1_reg),
                    rs2_reg[5:0],
                    funct7_reg[5:4],
                    funct7_reg[6]
                  );

                  vector_dest <= rd_reg[3:0];
                  vector_write <= 1'b1;

                  state <= XTC_COMPLETE;

                end

                // --------------------------------------------
                // XEXP
                // --------------------------------------------

                3'b101: begin

                  vector_result <= calc_xexp(
                    vreg[funct7_reg[3:0]],
                    rs1_reg
                  );

                  vreg[rd_reg[3:0]] <= calc_xexp(
                    vreg[funct7_reg[3:0]],
                    rs1_reg
                  );

                  vector_dest <= rd_reg[3:0];
                  vector_write <= 1'b1;

                  state <= XTC_COMPLETE;

                end

                default: state <= XTC_IDLE;

              endcase

            end

            // ================================================
            // CUSTOM-1: scalar destination / XST
            // ================================================

            CUSTOM1: begin

              case (funct3_reg)

                // --------------------------------------------
                // XST
                // --------------------------------------------

                3'b000: begin
                  state <= XTC_COMPLETE;
                end

                // --------------------------------------------
                // XMV.X
                // --------------------------------------------

                3'b001: begin

                  result_reg <=
                      vreg[funct7_reg[3:0]]
                          [32*funct7_reg[5:4] +: 32];

                  scalar_write <= 1'b1;
                  state <= XTC_COMPLETE;

                end

                // --------------------------------------------
                // XMAX
                // --------------------------------------------

                3'b010: begin

                  result_reg <= calc_xmax(
                    vreg[funct7_reg[3:0]],
                    rs1_reg
                  );

                  scalar_write <= 1'b1;
                  state <= XTC_COMPLETE;

                end

                // --------------------------------------------
                // XSUM
                // --------------------------------------------

                3'b011: begin

                  result_reg <= calc_xsum(
                    vreg[funct7_reg[3:0]],
                    rs1_reg
                  );

                  scalar_write <= 1'b1;
                  state <= XTC_COMPLETE;

                end

                // --------------------------------------------
                // XRCP
                // --------------------------------------------

                3'b100: begin

                  result_reg <= calc_xrcp(rs1_reg);

                  scalar_write <= 1'b1;
                  state <= XTC_COMPLETE;

                end

                // --------------------------------------------
                // XISQRT
                // --------------------------------------------

                3'b101: begin

                  result_reg <= integer_sqrt(rs1_reg);

                  scalar_write <= 1'b1;
                  state <= XTC_COMPLETE;

                end

                default: state <= XTC_IDLE;

              endcase

            end

            default: state <= XTC_IDLE;

          endcase

        end

        // ----------------------------------------------------
        // MEM_WAIT: capture synchronous DTCM read response
        // ----------------------------------------------------

        XTC_MEM_WAIT: begin

          vreg[vector_dest] <= dtcm_b_rdata;
          vector_result <= dtcm_b_rdata;

          vector_write <= 1'b1;

          state <= XTC_COMPLETE;

        end

        // ----------------------------------------------------
        // COMPLETE: retire the instruction
        // ----------------------------------------------------

        XTC_COMPLETE: begin

          state <= XTC_IDLE;

          scalar_write <= 1'b0;
          vector_write <= 1'b0;

        end

        default: state <= XTC_IDLE;

      endcase

    end

  end

endmodule
