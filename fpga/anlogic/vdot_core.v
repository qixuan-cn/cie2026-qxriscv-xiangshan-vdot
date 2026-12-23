//=============================================================================
// vdot_core.v —— Phase B：能真正「取指 → 译码 → 执行」vdot 的迷你 RISC-V 核
//
// 最小实现：
//   * RV32I 子集：LUI / AUIPC / JAL / JALR / BEQ,BNE,BLT,BGE,BLTU,BGEU /
//                 LB,LBU,LW / SB,SW / ADDI,ANDI,ORI,XORI,SLLI,SRLI,SRAI,SLTI,SLTIU /
//                 ADD,SUB,AND,OR,XOR,SLL,SRL,SRA,SLT,SLTU / EBREAK
//   * RVV 子集（真指令编码）：vdot.vv / vdot4x2.vv / vtdot.vv（OP-V 0x57，funct3=000，vm=1，
//     funct6 = 111111 / 111110 / 111101）；vle8.v（0x07）/ vse8.v（0x27）
//   * 向量寄存器 v0..v7（128 bit），标量寄存器 x0..x31
//   * 存储器映射：0x0000_0000+ 程序 ROM；0x0000_1000+ 数据 RAM（64 B）；
//                 0x1000_0000 UART TX（写低 8 位发一个字节）；0x1000_0004 halt
//
// 上板修复（2026-12-23）：DATA_WORDS 256→16。TD 5.6.4 把带字节使能的异步读
//   RAM 展开成 FF 阵列（8192 FF + 每比特写使能译码 → 全片 47K LUT，超 9800
//   slice 上限）。测试程序只用 0x1000/0x1010/0x1020 共 12 字，16 字足够；
//   地址窗口仍为 0x1000..0x1FFF，超出 64 B 的地址按 64 B 回卷（别名）。
//
// 微架构：多周期（FETCH → EXEC → {LOAD, STORE, VISSUE, VWAIT, VLD, VST} → FETCH）。
//=============================================================================
`default_nettype none

module vdot_core #(
    parameter integer PROG_WORDS = 256,
    parameter integer DATA_WORDS = 16     // 64 B；改大时同步改 RAM_AW（见上板修复注）
) (
    input  wire        clk,
    input  wire        reset,
    output reg         uart_start,
    output reg  [7:0]  uart_data,
    input  wire        uart_busy,
    output reg         halted,
    output wire [31:0] dbg_pc,
    // ---- 指令退休 trace（可视化自检用；顶层打印每条指令）----
    input  wire        trace_stall,   // 顶层打印期间 hold 在 FETCH
    output wire        tr_valid,      // 一条指令退休（单拍脉冲）
    output wire [31:0] tr_pc,
    output wire [31:0] tr_ir,
    output wire [4:0]  tr_tag,        // 助记符类别（见顶层 tagstr）
    output wire [2:0]  tr_kind,       // 附加信息类型
    output wire [4:0]  tr_rd,
    output wire [31:0] tr_wb,         // 标量写回值
    output wire [2:0]  tr_vd,
    output wire [63:0] tr_vval,       // 向量结果/加载值低 64 位
    output wire [31:0] tr_addr,
    output wire [31:0] tr_wdata,
    output wire        tr_taken       // 分支是否跳转
);

  // ---------------------------------------------------------------- 状态
  localparam [3:0] S_FETCH = 4'd0, S_EXEC = 4'd1, S_LOAD = 4'd2, S_STORE = 4'd3,
                   S_VISSUE = 4'd4, S_VWAIT = 4'd5, S_VLD = 4'd6, S_VST = 4'd7,
                   S_HALT = 4'd8;

  reg [3:0]  state;
  reg [31:0] pc;
  reg [31:0] ir;
  reg [2:0]  wcnt;
  reg [31:0] addr;
  reg [31:0] wdata;
  reg [1:0]  wsize;      // 0 = byte, 1 = word
  reg        wsign;      // load 符号扩展
  reg [31:0] vbase;      // vle8/vse8 基址（trace 显示用）

  // ---------------------------------------------------------------- 寄存器堆
  reg [31:0]  x [0:31];
  reg [127:0] v [0:7];

  // ---------------------------------------------------------------- 字段
  wire [6:0]  opcode = ir[6:0];
  wire [4:0]  rd     = ir[11:7];
  wire [2:0]  funct3 = ir[14:12];
  wire [4:0]  rs1    = ir[19:15];
  wire [4:0]  rs2    = ir[24:20];
  wire [6:0]  funct7 = ir[31:25];
  wire [5:0]  funct6 = ir[31:26];

  wire [31:0] imm_i = {{20{ir[31]}}, ir[31:20]};
  wire [31:0] imm_s = {{20{ir[31]}}, ir[31:25], ir[11:7]};
  wire [31:0] imm_b = {{19{ir[31]}}, ir[31], ir[7], ir[30:25], ir[11:8], 1'b0};
  wire [31:0] imm_u = {ir[31:12], 12'b0};
  wire [31:0] imm_j = {{11{ir[31]}}, ir[31], ir[19:12], ir[20], ir[30:21], 1'b0};

  wire [31:0] a_val = x[rs1];
  wire [31:0] b_val = x[rs2];

  // ---------------------------------------------------------------- 存储器
  reg  [31:0] ram [0:DATA_WORDS-1];
  wire [31:0] rom_word;

  // 取指时用 pc 读 ROM；其余访存用 addr
  wire [31:0] maddr = (state == S_FETCH) ? pc : addr;
  wire is_io  = (maddr[31:24] == 8'h10);
  wire is_ram = !is_io && (maddr[15:12] == 4'h1);

  localparam integer RAM_AW = 4;                 // log2(DATA_WORDS)
  wire [RAM_AW-1:0] ram_idx = maddr[RAM_AW+1:2]; // 字索引（64 B 窗口内回卷）

  vdot_prog_rom u_rom (.addr(maddr[9:2]), .data(rom_word));

  wire [31:0] ram_rdata = ram[ram_idx];
  wire [31:0] mem_rdata = is_ram ? ram_rdata : rom_word;

  // ---------------------------------------------------------------- ALU
  wire [31:0] alu_a = a_val;
  wire [31:0] alu_b = (opcode == 7'h13) ? imm_i : b_val;
  wire        alu_sub = (opcode == 7'h33) && funct7[5];
  wire [31:0] alu_res = (opcode == 7'h13) ?
                          ((funct3 == 3'b000) ? alu_a + alu_b :
                           (funct3 == 3'b111) ? alu_a & alu_b :
                           (funct3 == 3'b110) ? alu_a | alu_b :
                           (funct3 == 3'b100) ? alu_a ^ alu_b :
                           (funct3 == 3'b001) ? alu_a << alu_b[4:0] :
                           (funct3 == 3'b101) ? (ir[30] ? $signed(alu_a) >>> alu_b[4:0] : alu_a >> alu_b[4:0]) :
                           (funct3 == 3'b010) ? ($signed(alu_a) < $signed(alu_b) ? 32'd1 : 32'd0) :
                           (funct3 == 3'b011) ? (alu_a < alu_b ? 32'd1 : 32'd0) : 32'd0)
                        : ((funct3 == 3'b000) ? (alu_sub ? alu_a - alu_b : alu_a + alu_b) :
                           (funct3 == 3'b111) ? alu_a & alu_b :
                           (funct3 == 3'b110) ? alu_a | alu_b :
                           (funct3 == 3'b100) ? alu_a ^ alu_b :
                           (funct3 == 3'b001) ? (alu_a << alu_b[4:0]) :
                           (funct3 == 3'b101) ? (funct7[5] ? ($signed(alu_a) >>> alu_b[4:0]) : alu_a >> alu_b[4:0]) :
                           (funct3 == 3'b010) ? ($signed(alu_a) < $signed(alu_b) ? 32'd1 : 32'd0) :
                           (funct3 == 3'b011) ? (alu_a < alu_b ? 32'd1 : 32'd0) : 32'd0);

  // 分支条件
  wire br_eq  = (a_val == b_val);
  wire br_lt  = ($signed(a_val) < $signed(b_val));
  wire br_ltu = (a_val < b_val);
  wire br_take = (funct3 == 3'b000) ? br_eq :
                 (funct3 == 3'b001) ? !br_eq :
                 (funct3 == 3'b100) ? br_lt :
                 (funct3 == 3'b101) ? !br_lt :
                 (funct3 == 3'b110) ? br_ltu :
                 (funct3 == 3'b111) ? !br_ltu : 1'b0;

  // ---------------------------------------------------------------- VDot
  wire         vdot_issue = (state == S_VISSUE);
  wire [1:0]   vmode = (funct6 == 6'b111111) ? 2'd0 :
                       (funct6 == 6'b111110) ? 2'd1 : 2'd2;
  wire [2:0]   vs1_i = ir[17:15];     // vs1 = ir[19:15]，取低 3 位（8 个向量寄存器）
  wire [2:0]   vs2_i = ir[22:20];
  wire [2:0]   vd_i  = ir[9:7];
  wire [127:0] out_vd;
  wire         out_valid, out_illegal, out_dirty;

  VDot u_dut (
      .clk(clk), .reset(reset),
      .in_valid(vdot_issue), .in_vs1(v[vs1_i]), .in_vs2(v[vs2_i]),
      .in_vl_zero(1'b0), .in_vm(1'b1), .in_sew(3'd0), .in_lmul(3'd0),
      .in_mode(vmode),
      .out_vd(out_vd), .out_valid(out_valid),
      .out_illegal(out_illegal), .out_dirty(out_dirty)
  );

  assign dbg_pc = pc;

  // ---------------------------------------------------------------- 写回辅助
  task automatic wb_x(input [4:0] r, input [31:0] val);
    begin
      if (r != 5'd0) x[r] <= val;
    end
  endtask

  integer i;
  always @(posedge clk) begin
    if (reset) begin
      state      <= S_FETCH;
      pc         <= 32'd0;
      ir         <= 32'd0;
      wcnt       <= 3'd0;
      addr       <= 32'd0;
      wdata      <= 32'd0;
      wsize      <= 2'd0;
      wsign      <= 1'b0;
      vbase      <= 32'd0;
      uart_start <= 1'b0;
      uart_data  <= 8'd0;
      halted     <= 1'b0;
      for (i = 0; i < 32; i = i + 1) x[i] <= 32'd0;
      for (i = 0; i < 8; i = i + 1)  v[i] <= 128'd0;
    end else begin
      uart_start <= 1'b0;
      case (state)
        // ------------------------------------------------------ 取指
        S_FETCH: begin
          if (!trace_stall) begin
            ir    <= rom_word;
            state <= S_EXEC;
          end
        end
        // ------------------------------------------------------ 译码/执行
        S_EXEC: begin
          case (opcode)
            7'h37: begin                                   // LUI
              wb_x(rd, imm_u);
              pc <= pc + 32'd4; state <= S_FETCH;
            end
            7'h17: begin                                   // AUIPC
              wb_x(rd, pc + imm_u);
              pc <= pc + 32'd4; state <= S_FETCH;
            end
            7'h6F: begin                                   // JAL
              wb_x(rd, pc + 32'd4);
              pc <= pc + imm_j; state <= S_FETCH;
            end
            7'h67: begin                                   // JALR
              wb_x(rd, pc + 32'd4);
              pc <= (a_val + imm_i) & 32'hFFFF_FFFE; state <= S_FETCH;
            end
            7'h63: begin                                   // BRANCH
              pc <= br_take ? (pc + imm_b) : (pc + 32'd4);
              state <= S_FETCH;
            end
            7'h13, 7'h33: begin                            // OP-IMM / OP
              wb_x(rd, alu_res);
              pc <= pc + 32'd4; state <= S_FETCH;
            end
            7'h03: begin                                   // LOAD
              addr  <= a_val + imm_i;
              wsize <= (funct3 == 3'b010) ? 2'd1 : 2'd0;
              wsign <= (funct3 == 3'b000);
              state <= S_LOAD;
            end
            7'h23: begin                                   // STORE
              addr  <= a_val + imm_s;
              wdata <= b_val;
              wsize <= (funct3 == 3'b010) ? 2'd1 : 2'd0;
              state <= S_STORE;
            end
            7'h57: begin                                   // OP-V：vdot 家族
              wcnt  <= 3'd0;
              state <= S_VISSUE;
            end
            7'h07: begin                                   // vle8.v
              addr  <= a_val;
              vbase <= a_val;
              wcnt  <= 3'd0;
              state <= S_VLD;
            end
            7'h27: begin                                   // vse8.v
              addr  <= a_val;
              vbase <= a_val;
              wcnt  <= 3'd0;
              state <= S_VST;
            end
            7'h73: begin                                   // EBREAK → halt
              halted <= 1'b1;
              state  <= S_HALT;
            end
            default: begin
              pc <= pc + 32'd4; state <= S_FETCH;
            end
          endcase
        end
        // ------------------------------------------------------ 读内存
        S_LOAD: begin
          if (wsize == 2'd1) begin
            wb_x(rd, mem_rdata);
          end else begin
            wb_x(rd, wsign ? {{24{mem_rdata[7]}}, mem_rdata[7:0]}
                           : {24'd0, mem_rdata[7:0]});
          end
          pc <= pc + 32'd4; state <= S_FETCH;
        end
        // ------------------------------------------------------ 写内存 / MMIO
        S_STORE: begin
          if (is_io) begin
            if (maddr[7:2] == 6'd0) begin            // 0x1000_0000 = UART TX
              if (uart_busy) begin
                state <= S_STORE;                     // 等发送完
              end else begin
                uart_data  <= wdata[7:0];
                uart_start <= 1'b1;
                pc <= pc + 32'd4; state <= S_FETCH;
              end
            end else begin                            // 0x1000_0004 = halt
              halted <= 1'b1;
              state  <= S_HALT;
            end
          end else if (is_ram) begin
            if (wsize == 2'd1) begin
              ram[ram_idx] <= wdata;
            end else begin
              case (maddr[1:0])
                2'd0: ram[ram_idx][7:0]   <= wdata[7:0];
                2'd1: ram[ram_idx][15:8]  <= wdata[7:0];
                2'd2: ram[ram_idx][23:16] <= wdata[7:0];
                default: ram[ram_idx][31:24] <= wdata[7:0];
              endcase
            end
            pc <= pc + 32'd4; state <= S_FETCH;
          end else begin
            pc <= pc + 32'd4; state <= S_FETCH;
          end
        end
        // ------------------------------------------------------ 发 vdot
        S_VISSUE: begin
          wcnt  <= 3'd0;
          state <= S_VWAIT;
        end
        // ------------------------------------------------------ 等 3 拍
        S_VWAIT: begin
          if (wcnt == 3'd2) begin
            v[vd_i] <= out_vd;
            pc      <= pc + 32'd4;
            state   <= S_FETCH;
          end else begin
            wcnt <= wcnt + 3'd1;
          end
        end
        // ------------------------------------------------------ vle8.v（4 个字）
        S_VLD: begin
          case (wcnt)
            3'd0: v[vd_i][31:0]    <= mem_rdata;
            3'd1: v[vd_i][63:32]   <= mem_rdata;
            3'd2: v[vd_i][95:64]   <= mem_rdata;
            default: v[vd_i][127:96] <= mem_rdata;
          endcase
          if (wcnt == 3'd3) begin
            pc <= pc + 32'd4; state <= S_FETCH;
          end else begin
            addr <= addr + 32'd4;
            wcnt <= wcnt + 3'd1;
          end
        end
        // ------------------------------------------------------ vse8.v（4 个字）
        S_VST: begin
          case (wcnt)
            3'd0: ram[ram_idx] <= v[vd_i][31:0];
            3'd1: ram[ram_idx] <= v[vd_i][63:32];
            3'd2: ram[ram_idx] <= v[vd_i][95:64];
            default: ram[ram_idx] <= v[vd_i][127:96];
          endcase
          if (wcnt == 3'd3) begin
            pc <= pc + 32'd4; state <= S_FETCH;
          end else begin
            addr <= addr + 32'd4;
            wcnt <= wcnt + 3'd1;
          end
        end
        S_HALT: begin
          state <= S_HALT;
        end
        default: state <= S_FETCH;
      endcase
    end
  end

  // ---------------------------------------------------------------- 退休 trace
  // 退休 = 本拍之后回到 FETCH（或进 HALT）。STORE 到 UART 且 busy 时不算（还在等）。
  wire exec_simple = (state == S_EXEC) &&
                     (opcode != 7'h03) && (opcode != 7'h23) &&
                     (opcode != 7'h57) && (opcode != 7'h07) && (opcode != 7'h27);
  wire store_uart_wait = (state == S_STORE) && is_io && (maddr[7:2] == 6'd0) && uart_busy;

  assign tr_valid = exec_simple
                 || (state == S_LOAD)
                 || ((state == S_STORE) && !store_uart_wait)
                 || ((state == S_VWAIT) && (wcnt == 3'd2))
                 || (((state == S_VLD) || (state == S_VST)) && (wcnt == 3'd3));

  assign tr_pc = pc;
  assign tr_ir = ir;

  wire tr_halt = ((state == S_EXEC) && (opcode == 7'h73)) ||
                 ((state == S_STORE) && is_io && (maddr[7:2] != 6'd0));

  // tag: 0 LUI 1 AUIPC 2 JAL 3 JALR 4 BRANCH 5 OP-IMM 6 OP 7 LOAD 8 STORE
  //      9 VLE8 10 VSE8 11 VDOT 12 VDOT4 13 VTDOT 14 HALT 15 UNK
  assign tr_tag = tr_halt               ? 5'd14 :
                  (state == S_VLD)      ? 5'd9  :
                  (state == S_VST)      ? 5'd10 :
                  (state == S_VWAIT)    ? (5'd11 + {3'b0, vmode}) :
                  (state == S_LOAD)     ? 5'd7  :
                  (state == S_STORE)    ? 5'd8  :
                  (opcode == 7'h37)     ? 5'd0  :
                  (opcode == 7'h17)     ? 5'd1  :
                  (opcode == 7'h6F)     ? 5'd2  :
                  (opcode == 7'h67)     ? 5'd3  :
                  (opcode == 7'h63)     ? 5'd4  :
                  (opcode == 7'h13)     ? 5'd5  :
                  (opcode == 7'h33)     ? 5'd6  : 5'd15;

  // kind: 0 无附加 1 标量写回 xNN=val 2 向量结果 vN=16hex 3 向量访存 vN @addr
  //       4 分支 taken/next 5 存储 @addr=wdata 6 UART TX=HH
  wire scalar_wb = (tr_tag <= 5'd3) || (tr_tag == 5'd5) ||
                   (tr_tag == 5'd6) || (tr_tag == 5'd7);
  assign tr_kind = tr_halt                                ? 3'd0 :
                   (state == S_VWAIT)                     ? 3'd2 :
                   ((state == S_VLD) || (state == S_VST)) ? 3'd3 :
                   (state == S_STORE)                     ? (is_io ? 3'd6 : 3'd5) :
                   ((state == S_EXEC) && (opcode == 7'h63)) ? 3'd4 :
                   (scalar_wb && (rd != 5'd0))            ? 3'd1 : 3'd0;

  wire [31:0] load_val = (wsize == 2'd1) ? mem_rdata :
                         (wsign ? {{24{mem_rdata[7]}}, mem_rdata[7:0]}
                                : {24'd0, mem_rdata[7:0]});
  assign tr_wb = (opcode == 7'h37) ? imm_u :
                 (opcode == 7'h17) ? (pc + imm_u) :
                 ((opcode == 7'h6F) || (opcode == 7'h67)) ? (pc + 32'd4) :
                 (state == S_LOAD) ? load_val : alu_res;

  assign tr_rd    = rd;
  assign tr_vd    = vd_i;
  assign tr_vval  = (state == S_VWAIT) ? out_vd[63:0] : v[vd_i][63:0];
  assign tr_addr  = ((state == S_VLD) || (state == S_VST)) ? vbase : maddr;
  assign tr_wdata = wdata;
  assign tr_taken = br_take;
endmodule
`default_nettype wire
