// Code your design here
// ============================================================
//  RV32I 5-Stage Pipeline + LIF SNN Accelerator  v3 (FIXED)
//  EDA Playground compatible — SystemVerilog
//  Stages: IF -> ID -> EX -> MEM -> WB
//  SNN accelerator memory-mapped at 0x1000_0000
//  LIF neurons: Q8.8 fixed-point, threshold=1.0, leak=0.9
// ============================================================
`timescale 1ns/1ps

`define MEM_DEPTH 256
`define N_NEURONS 4
`define Q         8

// ============================================================
// Register File
// ============================================================
module reg_file (
    input  logic        clk, rst,
    input  logic [4:0]  rs1, rs2, rd,
    input  logic        we,
    input  logic [31:0] wd,
    output logic [31:0] rd1, rd2
);
    logic [31:0] regs [31:0];
    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin integer i; for (i=0;i<32;i++) regs[i]<='0; end
        else if (we && rd!=5'd0) regs[rd] <= wd;
    end
    assign rd1 = (rs1==5'd0) ? '0 : regs[rs1];
    assign rd2 = (rs2==5'd0) ? '0 : regs[rs2];
endmodule

// ============================================================
// ALU
// ============================================================
module alu (
    input  logic [31:0] a, b,
    input  logic [3:0]  op,
    output logic [31:0] result,
    output logic        zero
);
    always_comb begin
        case (op)
            4'b0000: result = a + b;
            4'b0001: result = a - b;
            4'b0010: result = a & b;
            4'b0011: result = a | b;
            4'b0100: result = a ^ b;
            4'b0101: result = a << b[4:0];
            4'b0110: result = a >> b[4:0];
            4'b0111: result = $signed(a) >>> b[4:0];
            4'b1000: result = ($signed(a) < $signed(b)) ? 32'd1 : 32'd0;
            4'b1001: result = (a < b)                   ? 32'd1 : 32'd0;
            4'b1010: result = b;
            default: result = 32'd0;
        endcase
        zero = (result == 32'd0);
    end
endmodule

// ============================================================
// LIF Neuron  (Q8.8 fixed-point)
//   V_thresh = 1.0  -> 256
//   Leak     = 0.9  -> 230/256
// ============================================================
module lif_neuron #(parameter ID=0) (
    input  logic        clk, rst,
    input  logic [15:0] i_current,
    input  logic        enable,
    output logic        spike,
    output logic [15:0] v_mem
);
    localparam logic [15:0] V_THRESH = 16'd256;
    localparam logic [15:0] LEAK     = 16'd230;

    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin v_mem<='0; spike<='0; end
        else if (enable) begin
            logic [23:0] v_leak;
            logic [16:0] v_new;
            v_leak = (LEAK * v_mem) >> `Q;
            v_new  = v_leak[15:0] + i_current;
            if (v_new >= V_THRESH) begin spike<=1'b1; v_mem<='0; end
            else                   begin spike<=1'b0; v_mem<=v_new[15:0]; end
        end else spike <= 1'b0;
    end
endmodule

// ============================================================
// SNN Accelerator  (memory-mapped)
//   Base  0x1000_0000
//   +0x00  ctrl   [0]=enable  [1]=rst_neurons
//   +0x04  i_current neuron0  (Q8.8 lower 16 bits)
//   +0x08  i_current neuron1
//   +0x0C  i_current neuron2
//   +0x10  i_current neuron3
//   +0x14  spike readback  (bit per neuron)
//   +0x18  vmem readback neuron0
//   +0x1C  vmem readback neuron1
// ============================================================
module snn_accel (
    input  logic        clk, rst,
    input  logic        valid,
    input  logic [31:0] addr,
    input  logic [31:0] wdata,
    input  logic        we,
    output logic [31:0] rdata
);
    logic [31:0] ctrl_reg;
    logic        snn_en, snn_rst;
    assign snn_en  = ctrl_reg[0];
    assign snn_rst = ctrl_reg[1];

    logic [15:0] i_current [`N_NEURONS];
    logic        spike     [`N_NEURONS];
    logic [15:0] v_mem     [`N_NEURONS];

    genvar g;
    generate
        for (g=0; g<`N_NEURONS; g++) begin : neurons
            lif_neuron #(.ID(g)) u_lif (
                .clk(clk), .rst(rst|snn_rst),
                .i_current(i_current[g]), .enable(snn_en),
                .spike(spike[g]), .v_mem(v_mem[g])
            );
        end
    endgenerate

    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            ctrl_reg <= '0;
            for (int i=0; i<`N_NEURONS; i++) i_current[i] <= '0;
        end else if (valid && we) begin
            case (addr[7:0])
                8'h00: ctrl_reg     <= wdata;
                8'h04: i_current[0] <= wdata[15:0];
                8'h08: i_current[1] <= wdata[15:0];
                8'h0C: i_current[2] <= wdata[15:0];
                8'h10: i_current[3] <= wdata[15:0];
                default: ;
            endcase
        end
    end

    always_comb begin
        rdata = 32'd0;
        if (valid && !we) begin
            case (addr[7:0])
                8'h00: rdata = ctrl_reg;
                8'h14: rdata = {{(32-`N_NEURONS){1'b0}},
                                {spike[3],spike[2],spike[1],spike[0]}};
                8'h18: rdata = {16'd0, v_mem[0]};
                8'h1C: rdata = {16'd0, v_mem[1]};
                default: rdata = 32'd0;
            endcase
        end
    end
endmodule

// ============================================================
// Data Memory
// ============================================================
module data_mem (
    input  logic        clk,
    input  logic [31:0] addr, wdata,
    input  logic        we, re,
    output logic [31:0] rdata
);
    logic [31:0] mem [`MEM_DEPTH];
    always_ff @(posedge clk)
        if (we && addr[31:16]==16'h0000) mem[addr[9:2]] <= wdata;
    assign rdata = (re && addr[31:16]==16'h0000) ? mem[addr[9:2]] : 32'd0;
endmodule

// ============================================================
// Instruction Memory
// ============================================================
module instr_mem (
    input  logic [31:0] pc,
    output logic [31:0] instr
);
    logic [31:0] imem [`MEM_DEPTH];

    // --------------------------------------------------------
    // Program: initialise SNN, inject current, poll spike
    //
    //  PC    imem   Instruction           Comment
    // 0x00  [ 0]  LUI  x1,0x10000     x1 = 0x1000_0000 (SNN base)
    // 0x04  [ 1]  NOP                  bubble: let LUI reach WB
    // 0x08  [ 2]  ADDI x2,x0,256      x2 = 0x100  (Q8.8 = 1.0 current)
    // 0x0C  [ 3]  ADDI x3,x0,1        x3 = 1      (enable flag)
    // 0x10  [ 4]  SW   x3, 0(x1)      SNN ctrl = 1  (enable neurons)
    // 0x14  [ 5]  SW   x2, 4(x1)      neuron0 i_current = 0x100
    // 0x18  [ 6]  NOP                  allow SNN to integrate
    // 0x1C  [ 7]  NOP
    // 0x20  [ 8]  LW   x5, 20(x1)     x5 = spike register (SNN+0x14)
    // 0x24  [ 9]  NOP                  load-use bubble for x5
    // 0x28  [10]  BEQ  x5,x0,-8       if x5==0 branch to 0x28-8=0x20 (LW)
    // 0x2C  [11]  SW   x5, 0(x0)      store spike result to dmem[0]
    // 0x30  [12]  JAL  x0, 0          done (self-loop)
    //
    // SW encoding verification (funct3=010):
    //   SW x3,0(x1): imm11_5=0000000 rs2=00011 rs1=00001 f3=010 imm4_0=00000
    //                = 0000_0000_0011_0000_1010_0000_0010_0011 = 0x0030_A023
    //   SW x2,4(x1): imm11_5=0000000 rs2=00010 rs1=00001 f3=010 imm4_0=00100
    //                = 0000_0000_0010_0000_1010_0010_0010_0011 = 0x0020_A223
    //   LW x5,20(x1): imm=20=0x14, rs1=x1, rd=x5, f3=010
    //                = 0000_0001_0100_0000_1010_0010_1000_0011 = 0x0140_A283
    //   BEQ x5,x0,-8: offset=-8, rs1=x5, rs2=x0, f3=000
    //                = 1111_1110_0000_0010_1000_1100_1110_0011 = 0xFE02_8CE3
    // --------------------------------------------------------
    initial begin
        imem[0]  = 32'h010000B7; // LUI  x1, 0x10000   => x1=0x1000_0000
        imem[1]  = 32'h00000013; // NOP
        imem[2]  = 32'h10000113; // ADDI x2, x0, 256   => x2=0x100
        imem[3]  = 32'h00100193; // ADDI x3, x0, 1     => x3=1
        imem[4]  = 32'h0030A023; // SW   x3, 0(x1)     ctrl=enable  [funct3=010]
        imem[5]  = 32'h0020A223; // SW   x2, 4(x1)     cur0=0x100   [funct3=010]
        imem[6]  = 32'h00000013; // NOP
        imem[7]  = 32'h00000013; // NOP
        imem[8]  = 32'h0140A283; // LW   x5, 20(x1)    x5=spike_reg
        imem[9]  = 32'h00000013; // NOP  (load-use bubble)
        imem[10] = 32'hFE028CE3; // BEQ  x5, x0, -8    loop if no spike
        imem[11] = 32'h00502023; // SW   x5, 0(x0)     store to dmem[0]
        imem[12] = 32'h0000006F; // JAL  x0, 0         done
        for (int i=13; i<`MEM_DEPTH; i++) imem[i] = 32'h00000013; // NOP
    end

    assign instr = imem[pc[9:2]];
endmodule

// ============================================================
// Control Unit
// ============================================================
module control_unit (
    input  logic [6:0] opcode,
    input  logic [2:0] funct3,
    input  logic [6:0] funct7,
    output logic       reg_write, mem_read, mem_write, branch, jump,
    output logic [1:0] alu_src,
    output logic [3:0] alu_op,
    output logic       mem_to_reg
);
    always_comb begin
        {reg_write,mem_read,mem_write,branch,jump} = '0;
        {alu_src,alu_op,mem_to_reg} = '0;
        case (opcode)
            7'b0110011: begin // R-type
                reg_write=1; alu_src=2'b00;
                case ({funct7[5],funct3})
                    4'b0000: alu_op=4'b0000; 4'b1000: alu_op=4'b0001;
                    4'b0111: alu_op=4'b0010; 4'b0110: alu_op=4'b0011;
                    4'b0100: alu_op=4'b0100; 4'b0001: alu_op=4'b0101;
                    4'b0101: alu_op=4'b0110; 4'b1101: alu_op=4'b0111;
                    4'b0010: alu_op=4'b1000; 4'b0011: alu_op=4'b1001;
                    default: alu_op=4'b0000;
                endcase
            end
            7'b0010011: begin // I-ALU
                reg_write=1; alu_src=2'b01;
                case (funct3)
                    3'b000: alu_op=4'b0000; 3'b111: alu_op=4'b0010;
                    3'b110: alu_op=4'b0011; 3'b100: alu_op=4'b0100;
                    3'b001: alu_op=4'b0101;
                    3'b101: alu_op=(funct7[5]) ? 4'b0111 : 4'b0110;
                    3'b010: alu_op=4'b1000; 3'b011: alu_op=4'b1001;
                    default: alu_op=4'b0000;
                endcase
            end
            7'b0000011: begin // LOAD
                reg_write=1; mem_read=1; alu_src=2'b01;
                alu_op=4'b0000; mem_to_reg=1;
            end
            7'b0100011: begin // STORE
                mem_write=1; alu_src=2'b01; alu_op=4'b0000;
            end
            7'b1100011: begin // BRANCH
                branch=1; alu_src=2'b00; alu_op=4'b0001;
            end
            7'b1101111: begin // JAL
                reg_write=1; jump=1; alu_src=2'b10; alu_op=4'b0000;
            end
            7'b0110111: begin // LUI
                reg_write=1; alu_src=2'b01; alu_op=4'b1010;
            end
            default: ;
        endcase
    end
endmodule

// ============================================================
// Immediate Generator
// ============================================================
module imm_gen (
    input  logic [31:0] instr,
    output logic [31:0] imm
);
    always_comb begin
        case (instr[6:0])
            7'b0010011, 7'b0000011:
                imm = {{20{instr[31]}}, instr[31:20]};
            7'b0100011:
                imm = {{20{instr[31]}}, instr[31:25], instr[11:7]};
            7'b1100011:
                imm = {{19{instr[31]}}, instr[31], instr[7],
                        instr[30:25], instr[11:8], 1'b0};
            7'b1101111:
                imm = {{11{instr[31]}}, instr[31], instr[19:12],
                        instr[20], instr[30:21], 1'b0};
            7'b0110111:
                imm = {instr[31:12], 12'b0};
            default: imm = '0;
        endcase
    end
endmodule

// ============================================================
// Hazard Detection Unit
// ============================================================
module hazard_unit (
    input  logic       id_ex_mem_read,
    input  logic [4:0] id_ex_rd,
    input  logic [4:0] if_id_rs1, if_id_rs2,
    output logic       stall
);
    assign stall = id_ex_mem_read &&
                   ((id_ex_rd==if_id_rs1) || (id_ex_rd==if_id_rs2));
endmodule

// ============================================================
// Forwarding Unit
// ============================================================
module forward_unit (
    input  logic [4:0] ex_mem_rd, mem_wb_rd,
    input  logic       ex_mem_rw, mem_wb_rw,
    input  logic [4:0] id_ex_rs1, id_ex_rs2,
    output logic [1:0] fwd_a, fwd_b
);
    always_comb begin
        fwd_a = 2'b00;
        if (ex_mem_rw && ex_mem_rd!=5'd0 && ex_mem_rd==id_ex_rs1) fwd_a=2'b10;
        else if (mem_wb_rw && mem_wb_rd!=5'd0 && mem_wb_rd==id_ex_rs1) fwd_a=2'b01;
    end
    always_comb begin
        fwd_b = 2'b00;
        if (ex_mem_rw && ex_mem_rd!=5'd0 && ex_mem_rd==id_ex_rs2) fwd_b=2'b10;
        else if (mem_wb_rw && mem_wb_rd!=5'd0 && mem_wb_rd==id_ex_rs2) fwd_b=2'b01;
    end
endmodule

// ============================================================
// Top-level: 5-Stage Pipeline
// ============================================================
module rv32i_snn_top (
    input logic clk, rst
);
    // ---------- Pipeline Registers ----------
    // IF/ID
    logic [31:0] if_id_pc, if_id_instr;
    // ID/EX
    logic [31:0] id_ex_pc, id_ex_rs1_data, id_ex_rs2_data, id_ex_imm;
    logic [4:0]  id_ex_rs1, id_ex_rs2, id_ex_rd;
    logic [3:0]  id_ex_alu_op;
    logic [1:0]  id_ex_alu_src;
    logic        id_ex_reg_write, id_ex_mem_read, id_ex_mem_write;
    logic        id_ex_branch, id_ex_jump, id_ex_mem_to_reg;
    // EX/MEM
    logic [31:0] ex_mem_alu_res, ex_mem_rs2_data, ex_mem_pc_branch;
    logic [4:0]  ex_mem_rd;
    logic        ex_mem_reg_write, ex_mem_mem_read, ex_mem_mem_write;
    logic        ex_mem_mem_to_reg, ex_mem_zero, ex_mem_branch, ex_mem_jump;
    // MEM/WB
    logic [31:0] mem_wb_alu_res, mem_wb_mem_data;
    logic [4:0]  mem_wb_rd;
    logic        mem_wb_reg_write, mem_wb_mem_to_reg;

    // ---------- PC ----------
    logic [31:0] pc, pc_next;
    logic        stall, flush;
    assign flush    = (ex_mem_branch && ex_mem_zero) || ex_mem_jump;
    assign pc_next  = flush  ? ex_mem_pc_branch :
                      stall  ? pc               :
                               pc + 32'd4;
    always_ff @(posedge clk or posedge rst)
        pc <= rst ? 32'd0 : pc_next;

    // ---------- IF ----------
    logic [31:0] if_instr;
    instr_mem u_imem (.pc(pc), .instr(if_instr));
    always_ff @(posedge clk or posedge rst) begin
        if (rst||flush) begin if_id_pc<='0; if_id_instr<=32'h00000013; end
        else if (!stall) begin if_id_pc<=pc; if_id_instr<=if_instr; end
    end

    // ---------- ID ----------
    logic [31:0] id_imm, id_rs1_data, id_rs2_data, wb_wd;
    logic        id_reg_write, id_mem_read, id_mem_write;
    logic        id_branch, id_jump, id_mem_to_reg;
    logic [1:0]  id_alu_src;
    logic [3:0]  id_alu_op;
    assign wb_wd = mem_wb_mem_to_reg ? mem_wb_mem_data : mem_wb_alu_res;

    reg_file u_rf (
        .clk(clk), .rst(rst),
        .rs1(if_id_instr[19:15]), .rs2(if_id_instr[24:20]),
        .rd(mem_wb_rd), .we(mem_wb_reg_write), .wd(wb_wd),
        .rd1(id_rs1_data), .rd2(id_rs2_data));
    imm_gen u_immgen (.instr(if_id_instr), .imm(id_imm));
    control_unit u_cu (
        .opcode(if_id_instr[6:0]), .funct3(if_id_instr[14:12]),
        .funct7(if_id_instr[31:25]),
        .reg_write(id_reg_write), .mem_read(id_mem_read),
        .mem_write(id_mem_write), .branch(id_branch), .jump(id_jump),
        .alu_src(id_alu_src), .alu_op(id_alu_op), .mem_to_reg(id_mem_to_reg));
    hazard_unit u_hz (
        .id_ex_mem_read(id_ex_mem_read), .id_ex_rd(id_ex_rd),
        .if_id_rs1(if_id_instr[19:15]), .if_id_rs2(if_id_instr[24:20]),
        .stall(stall));

    always_ff @(posedge clk or posedge rst) begin
        if (rst||flush||stall) begin
            id_ex_pc<='0; id_ex_rs1_data<='0; id_ex_rs2_data<='0;
            id_ex_imm<='0; id_ex_rs1<='0; id_ex_rs2<='0; id_ex_rd<='0;
            id_ex_alu_op<='0; id_ex_alu_src<='0;
            {id_ex_reg_write,id_ex_mem_read,id_ex_mem_write,
             id_ex_branch,id_ex_jump,id_ex_mem_to_reg}<='0;
        end else begin
            id_ex_pc        <= if_id_pc;
            id_ex_rs1_data  <= id_rs1_data;
            id_ex_rs2_data  <= id_rs2_data;
            id_ex_imm       <= id_imm;
            id_ex_rs1       <= if_id_instr[19:15];
            id_ex_rs2       <= if_id_instr[24:20];
            id_ex_rd        <= if_id_instr[11:7];
            id_ex_alu_op    <= id_alu_op;
            id_ex_alu_src   <= id_alu_src;
            id_ex_reg_write <= id_reg_write;
            id_ex_mem_read  <= id_mem_read;
            id_ex_mem_write <= id_mem_write;
            id_ex_branch    <= id_branch;
            id_ex_jump      <= id_jump;
            id_ex_mem_to_reg<= id_mem_to_reg;
        end
    end

    // ---------- EX ----------
    logic [1:0]  fwd_a, fwd_b;
    logic [31:0] alu_a_raw, alu_b_raw, alu_a, alu_b, alu_res;
    logic        alu_zero;

    forward_unit u_fwd (
        .ex_mem_rd(ex_mem_rd), .mem_wb_rd(mem_wb_rd),
        .ex_mem_rw(ex_mem_reg_write), .mem_wb_rw(mem_wb_reg_write),
        .id_ex_rs1(id_ex_rs1), .id_ex_rs2(id_ex_rs2),
        .fwd_a(fwd_a), .fwd_b(fwd_b));

    always_comb begin
        case(fwd_a)
            2'b10:   alu_a_raw = ex_mem_alu_res;
            2'b01:   alu_a_raw = wb_wd;
            default: alu_a_raw = id_ex_rs1_data;
        endcase
        case(fwd_b)
            2'b10:   alu_b_raw = ex_mem_alu_res;
            2'b01:   alu_b_raw = wb_wd;
            default: alu_b_raw = id_ex_rs2_data;
        endcase
        case(id_ex_alu_src)
            2'b01:   alu_b = id_ex_imm;
            2'b10:   alu_b = id_ex_pc + 32'd4;
            default: alu_b = alu_b_raw;
        endcase
        alu_a = alu_a_raw;
    end

    alu u_alu (.a(alu_a),.b(alu_b),.op(id_ex_alu_op),
               .result(alu_res),.zero(alu_zero));

    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            ex_mem_alu_res<='0; ex_mem_rs2_data<='0; ex_mem_pc_branch<='0;
            ex_mem_rd<='0; ex_mem_zero<='0;
            {ex_mem_reg_write,ex_mem_mem_read,ex_mem_mem_write,
             ex_mem_mem_to_reg,ex_mem_branch,ex_mem_jump}<='0;
        end else begin
            ex_mem_alu_res    <= alu_res;
            ex_mem_rs2_data   <= alu_b_raw;
            ex_mem_pc_branch  <= id_ex_pc + id_ex_imm;
            ex_mem_rd         <= id_ex_rd;
            ex_mem_zero       <= alu_zero;
            ex_mem_reg_write  <= id_ex_reg_write;
            ex_mem_mem_read   <= id_ex_mem_read;
            ex_mem_mem_write  <= id_ex_mem_write;
            ex_mem_mem_to_reg <= id_ex_mem_to_reg;
            ex_mem_branch     <= id_ex_branch;
            ex_mem_jump       <= id_ex_jump;
        end
    end

    // ---------- MEM ----------
    logic [31:0] dmem_rdata, snn_rdata, mem_rdata;
    logic        snn_sel;
    assign snn_sel = (ex_mem_alu_res[31:16] == 16'h1000);

    data_mem u_dmem (
        .clk(clk), .addr(ex_mem_alu_res), .wdata(ex_mem_rs2_data),
        .we(ex_mem_mem_write && !snn_sel),
        .re(ex_mem_mem_read  && !snn_sel),
        .rdata(dmem_rdata));

    snn_accel u_snn (
        .clk(clk), .rst(rst),
        .valid(ex_mem_mem_read | ex_mem_mem_write),
        .addr(ex_mem_alu_res), .wdata(ex_mem_rs2_data),
        .we(ex_mem_mem_write && snn_sel),
        .rdata(snn_rdata));

    assign mem_rdata = snn_sel ? snn_rdata : dmem_rdata;

    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            mem_wb_alu_res<='0; mem_wb_mem_data<='0;
            mem_wb_rd<='0; mem_wb_reg_write<='0; mem_wb_mem_to_reg<='0;
        end else begin
            mem_wb_alu_res    <= ex_mem_alu_res;
            mem_wb_mem_data   <= mem_rdata;
            mem_wb_rd         <= ex_mem_rd;
            mem_wb_reg_write  <= ex_mem_reg_write;
            mem_wb_mem_to_reg <= ex_mem_mem_to_reg;
        end
    end
    // WB is combinational (wb_wd computed above in ID stage)

endmodule
