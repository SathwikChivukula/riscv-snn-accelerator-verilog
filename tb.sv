// Code your testbench here
// or browse Examples
// ============================================================
//  TESTBENCH — paste into EDA Playground Testbench box
//  design.sv  goes into the Design Files box
//  Top module: tb
//  Includes live CPI tracking + full pipeline monitor
// ============================================================
`timescale 1ns/1ps

module tb;

    logic clk, rst;
    initial clk = 0;
    always #5 clk = ~clk;   // 100 MHz

    int pass_cnt, fail_cnt;

    task automatic check(
        input string       label,
        input logic [63:0] got,
        input logic [63:0] exp
    );
        if (got === exp) begin
            $display("  [PASS] %-42s got=0x%0h", label, got);
            pass_cnt++;
        end else begin
            $display("  [FAIL] %-42s got=0x%0h  exp=0x%0h", label, got, exp);
            fail_cnt++;
        end
    endtask

    // ================================================================
    // DUT INSTANCES  (module types defined in design.sv)
    // ================================================================
    logic [31:0] alu_a, alu_b, alu_res;
    logic [3:0]  alu_op;
    logic        alu_zero;
    alu tb_alu (.a(alu_a),.b(alu_b),.op(alu_op),.result(alu_res),.zero(alu_zero));

    logic [4:0]  rf_rs1, rf_rs2, rf_rd;
    logic [31:0] rf_wd, rf_rd1, rf_rd2;
    logic        rf_we;
    reg_file tb_rf (.clk(clk),.rst(rst),.rs1(rf_rs1),.rs2(rf_rs2),
                    .rd(rf_rd),.we(rf_we),.wd(rf_wd),.rd1(rf_rd1),.rd2(rf_rd2));

    logic [31:0] ig_instr, ig_imm;
    imm_gen tb_ig (.instr(ig_instr),.imm(ig_imm));

    logic        lif_rst, lif_en, lif_spike;
    logic [15:0] lif_cur, lif_vmem;
    lif_neuron #(.ID(99)) tb_lif (.clk(clk),.rst(lif_rst),
        .i_current(lif_cur),.enable(lif_en),.spike(lif_spike),.v_mem(lif_vmem));

    logic        snn_valid, snn_we;
    logic [31:0] snn_addr, snn_wdata, snn_rdata;
    snn_accel tb_snn (.clk(clk),.rst(rst),.valid(snn_valid),.addr(snn_addr),
                      .wdata(snn_wdata),.we(snn_we),.rdata(snn_rdata));

    logic        hz_memrd, hz_stall;
    logic [4:0]  hz_rd, hz_rs1, hz_rs2;
    hazard_unit tb_hz (.id_ex_mem_read(hz_memrd),.id_ex_rd(hz_rd),
                       .if_id_rs1(hz_rs1),.if_id_rs2(hz_rs2),.stall(hz_stall));

    logic [4:0]  fw_exrd, fw_wbrd, fw_rs1, fw_rs2;
    logic        fw_exrw, fw_wbrw;
    logic [1:0]  fw_a, fw_b;
    forward_unit tb_fw (.ex_mem_rd(fw_exrd),.mem_wb_rd(fw_wbrd),
                        .ex_mem_rw(fw_exrw),.mem_wb_rw(fw_wbrw),
                        .id_ex_rs1(fw_rs1),.id_ex_rs2(fw_rs2),
                        .fwd_a(fw_a),.fwd_b(fw_b));

    rv32i_snn_top dut (.clk(clk),.rst(rst));

    // ================================================================
    // CPI TRACKING
    // Counts live from the pipeline signals of dut every clock cycle.
    // ================================================================
    longint unsigned cpi_cycles;       // total clocks since rst deasserted
    longint unsigned cpi_instr;        // productive (non-stall, non-flush) cycles
    longint unsigned stall_cycles;     // hazard-unit stall cycles
    longint unsigned flush_cycles;     // branch/jump flush cycles
    longint unsigned branch_taken_cnt; // number of branches taken
    longint unsigned load_use_cnt;     // number of load-use stalls

    always_ff @(posedge clk) begin
        if (rst) begin
            cpi_cycles       <= 0;
            cpi_instr        <= 0;
            stall_cycles     <= 0;
            flush_cycles     <= 0;
            branch_taken_cnt <= 0;
            load_use_cnt     <= 0;
        end else begin
            cpi_cycles <= cpi_cycles + 1;
            if (dut.stall) begin
                stall_cycles <= stall_cycles + 1;
                load_use_cnt <= load_use_cnt + 1;
            end else if (dut.flush) begin
                flush_cycles <= flush_cycles + 1;
                if (dut.ex_mem_branch && dut.ex_mem_zero)
                    branch_taken_cnt <= branch_taken_cnt + 1;
            end else begin
                cpi_instr <= cpi_instr + 1;  // useful instruction slot
            end
        end
    end

    // ================================================================
    // PER-CYCLE PIPELINE MONITOR
    // Enabled during TC9 to show full execution trace.
    // ================================================================
    logic mon_en;
    initial mon_en = 0;

    always @(posedge clk) begin
        if (mon_en && !rst) begin
            $display(
                "  [cyc=%04d] PC=%02h | IF/ID=%02h ID/EX=%02h EX/MEM=%02h | stl=%b flsh=%b | ctrl=%h cur0=%03h vmem0=%03h spk=%b",
                cpi_cycles,
                dut.pc,
                dut.if_id_pc,
                dut.id_ex_pc,
                dut.ex_mem_alu_res[7:0],   // lower byte of EX/MEM addr (SNN offset)
                dut.stall,
                dut.flush,
                dut.u_snn.ctrl_reg[0],
                dut.u_snn.i_current[0],
                dut.u_snn.neurons[0].u_lif.v_mem,
                dut.u_snn.neurons[0].u_lif.spike
            );
        end
    end

    // ================================================================
    // CPI REPORT TASK  — called after TC9 completes
    // ================================================================
    task print_cpi_report;
        real cpi_val, ipc_val, eff_pct, br_pct, st_pct;
        cpi_val = (cpi_instr  > 0) ? real'(cpi_cycles) / real'(cpi_instr)  : 0.0;
        ipc_val = (cpi_cycles > 0) ? real'(cpi_instr)  / real'(cpi_cycles) : 0.0;
        eff_pct = ipc_val * 100.0;
        br_pct  = (cpi_cycles > 0) ? 100.0*real'(flush_cycles)  / real'(cpi_cycles) : 0.0;
        st_pct  = (cpi_cycles > 0) ? 100.0*real'(stall_cycles)  / real'(cpi_cycles) : 0.0;

        $display("");
        $display("+=======================================================+");
        $display("|           CPI / PERFORMANCE REPORT                   |");
        $display("|-------------------------------------------------------|");
        $display("|  Total clock cycles        : %-6d                   |", cpi_cycles);
        $display("|  Instructions retired      : %-6d                   |", cpi_instr);
        $display("|  Stall cycles  (load-use)  : %-6d                   |", stall_cycles);
        $display("|  Flush cycles  (br/jump)   : %-6d                   |", flush_cycles);
        $display("|    Branches taken          : %-6d                   |", branch_taken_cnt);
        $display("|    Load-use hazards        : %-6d                   |", load_use_cnt);
        $display("|-------------------------------------------------------|");
        $display("|  CPI  (cycles / instr)     : %-8.4f                 |", cpi_val);
        $display("|  IPC  (instr  / cycle)     : %-8.4f                 |", ipc_val);
        $display("|  Pipeline efficiency       : %-5.1f%%                  |", eff_pct);
        $display("|-------------------------------------------------------|");
        $display("|  HAZARD BREAKDOWN (% of total cycles)                 |");
        $display("|    Branch/jump penalty     : %5.1f%%                   |", br_pct);
        $display("|    Load-use stall          : %5.1f%%                   |", st_pct);
        $display("|    Productive (useful)     : %5.1f%%                   |", eff_pct);
        $display("|-------------------------------------------------------|");
        $display("|  THEORETICAL LIMITS                                   |");
        $display("|    Ideal CPI (no hazards)          = 1.000           |");
        $display("|    BEQ always-taken asymptote (5/3)= 1.667           |");
        $display("|    Forwarding eliminates RAW stalls: YES             |");
        $display("|    Explicit NOP removes load-use  : YES             |");
        $display("+=======================================================+");
    endtask

    // ================================================================
    // TC1: ALU
    // ================================================================
    task tc1_alu;
        $display("\n--- TC1: ALU ---");
        alu_a=32'd15;      alu_b=32'd10; alu_op=4'b0000; #1;
        check("ADD  15+10=25",             {32'd0,alu_res},{32'd0,32'd25});
        alu_op=4'b0001; #1;
        check("SUB  15-10=5",              {32'd0,alu_res},{32'd0,32'd5});
        alu_a=32'd7; alu_b=32'd7; #1;
        check("SUB  zero=1",               {63'd0,alu_zero},{63'd0,1'b1});
        alu_a=32'hFF00FF00; alu_b=32'hF0F0F0F0; alu_op=4'b0010; #1;
        check("AND",                       {32'd0,alu_res},{32'd0,32'hF000F000});
        alu_op=4'b0011; #1;
        check("OR",                        {32'd0,alu_res},{32'd0,32'hFFF0FFF0});
        alu_a=32'hAAAAAAAA; alu_b=32'h55555555; alu_op=4'b0100; #1;
        check("XOR",                       {32'd0,alu_res},{32'd0,32'hFFFFFFFF});
        alu_a=32'd1; alu_b=32'd4; alu_op=4'b0101; #1;
        check("SLL  1<<4=16",              {32'd0,alu_res},{32'd0,32'd16});
        alu_a=32'd256; alu_b=32'd3; alu_op=4'b0110; #1;
        check("SRL  256>>3=32",            {32'd0,alu_res},{32'd0,32'd32});
        alu_a=32'hFFFFFF00; alu_b=32'd4; alu_op=4'b0111; #1;
        check("SRA  sign-extend",          {32'd0,alu_res},{32'd0,32'hFFFFFFF0});
        alu_a=32'hFFFFFFFF; alu_b=32'd1; alu_op=4'b1000; #1;
        check("SLT  -1<1=1",               {32'd0,alu_res},{32'd0,32'd1});
        alu_op=4'b1001; #1;
        check("SLTU 0xFFFF>1=0",           {32'd0,alu_res},{32'd0,32'd0});
        alu_b=32'hABCD0000; alu_op=4'b1010; #1;
        check("LUI  passthrough",          {32'd0,alu_res},{32'd0,32'hABCD0000});
    endtask

    // ================================================================
    // TC2: Register File
    // ================================================================
    task tc2_regfile;
        $display("\n--- TC2: Register File ---");
        rst=1; repeat(2) @(posedge clk); rst=0;
        rf_rd=5'd1; rf_wd=32'hDEADBEEF; rf_we=1;
        @(posedge clk); rf_we=0; rf_rs1=5'd1; #1;
        check("RF   write/read x1",        {32'd0,rf_rd1},{32'd0,32'hDEADBEEF});
        rf_rd=5'd0; rf_wd=32'hFFFFFFFF; rf_we=1;
        @(posedge clk); rf_we=0; rf_rs1=5'd0; #1;
        check("RF   x0 always 0",          {32'd0,rf_rd1},64'd0);
        rf_rd=5'd15; rf_wd=32'hCAFEBABE; rf_we=1;
        @(posedge clk); rf_we=0; rf_rs2=5'd15; #1;
        check("RF   x15 via rs2",          {32'd0,rf_rd2},{32'd0,32'hCAFEBABE});
    endtask

    // ================================================================
    // TC3: Immediate Generator
    // ================================================================
    task tc3_immgen;
        $display("\n--- TC3: Immediate Generator ---");
        ig_instr=32'hFFB00093; #1;
        check("IMM  I-type -5",            {32'd0,ig_imm},{32'd0,32'hFFFFFFFB});
        ig_instr=32'hFE209E23; #1;
        check("IMM  S-type -4",            {32'd0,ig_imm},{32'd0,32'hFFFFFFFC});
        ig_instr=32'h00000463; #1;
        check("IMM  B-type +8",            {32'd0,ig_imm},{32'd0,32'd8});
        ig_instr=32'hABCDE0B7; #1;
        check("IMM  U-type LUI",           {32'd0,ig_imm},{32'd0,32'hABCDE000});
        ig_instr=32'h0000006F; #1;
        check("IMM  J-type 0",             {32'd0,ig_imm},64'd0);
    endtask

    // ================================================================
    // TC4: LIF Neuron
    // ================================================================
    task tc4_lif;
        int spike_cycle;
        $display("\n--- TC4: LIF Neuron ---");
        lif_rst=1; lif_en=0; lif_cur=0;
        repeat(2) @(posedge clk); lif_rst=0;

        lif_en=1; lif_cur=0; @(posedge clk); #1;
        check("LIF  idle vmem=0",          {48'd0,lif_vmem},64'd0);
        check("LIF  idle spike=0",         {63'd0,lif_spike},64'd0);

        // Integrate cur=128, cut immediately on spike
        lif_cur=16'd128; spike_cycle=0;
        forever begin
            @(posedge clk); #1;
            if (lif_spike) begin
                spike_cycle++;
                lif_cur=16'd0;
                $display("  INFO: spike at cycle %0d  vmem_post=%0h", spike_cycle, lif_vmem);
                break;
            end
            if (spike_cycle > 50) break;
        end
        check("LIF  spike occurred",       {63'd0,(spike_cycle>0)},{63'd0,1'b1});
        @(posedge clk); #1;
        check("LIF  vmem=0 after spike",   {48'd0,lif_vmem},64'd0);

        lif_cur=16'd200; repeat(2) @(posedge clk);
        lif_rst=1; @(posedge clk); #1;
        check("LIF  hard rst vmem=0",      {48'd0,lif_vmem},64'd0);
        lif_rst=0;

        lif_en=0; lif_cur=16'd500; @(posedge clk); #1;
        check("LIF  disabled spike=0",     {63'd0,lif_spike},64'd0);
        lif_en=0; lif_cur=0;
    endtask

    // ================================================================
    // TC5: SNN Accelerator MMIO
    // ================================================================
    task tc5_snn_mmio;
        $display("\n--- TC5: SNN Accelerator MMIO ---");
        rst=1; repeat(2) @(posedge clk); rst=0;

        snn_valid=1; snn_we=1;
        snn_addr=32'h10000000; snn_wdata=32'h1;
        @(posedge clk); snn_we=0; #1;
        check("SNN  ctrl=1 readback",      {32'd0,snn_rdata},{32'd0,32'd1});

        snn_we=1; snn_addr=32'h10000004; snn_wdata=32'h100;
        @(posedge clk); snn_valid=0; snn_we=0;
        repeat(8) @(posedge clk);

        snn_valid=1; snn_we=0; snn_addr=32'h10000018; #1;
        $display("  INFO: vmem0 after 8 cycles = 0x%0h", snn_rdata[15:0]);
        check("SNN  vmem0 > 0",            {32'd0,(snn_rdata>0)},{32'd0,32'd1});

        begin
            automatic int found=0;
            for (int i=0; i<80; i++) begin
                snn_valid=1; snn_we=0; snn_addr=32'h10000014; #1;
                if (snn_rdata[0]) begin found=1; break; end
                @(posedge clk);
            end
            check("SNN  spike[0] detected",{63'd0,tb_snn.neurons[0].u_lif.spike},{63'd0,1'b1});
        end

        snn_valid=1; snn_we=1;
        snn_addr=32'h10000000; snn_wdata=32'h2;
        @(posedge clk); @(posedge clk); #1;
        check("SNN  soft rst vmem=0",      {48'd0,tb_snn.neurons[0].u_lif.v_mem},64'd0);
        snn_valid=0; snn_we=0;
    endtask

    // ================================================================
    // TC6: Hazard Unit
    // ================================================================
    task tc6_hazard;
        $display("\n--- TC6: Hazard Unit ---");
        hz_memrd=1; hz_rd=5'd3; hz_rs1=5'd3; hz_rs2=5'd0; #1;
        check("HZ   stall rs1 match",      {63'd0,hz_stall},{63'd0,1'b1});
        hz_rs1=5'd0; hz_rs2=5'd3; #1;
        check("HZ   stall rs2 match",      {63'd0,hz_stall},{63'd0,1'b1});
        hz_rs1=5'd1; hz_rs2=5'd2; #1;
        check("HZ   no stall no match",    {63'd0,hz_stall},{63'd0,1'b0});
        hz_memrd=0; hz_rs1=5'd3; #1;
        check("HZ   no stall not-load",    {63'd0,hz_stall},{63'd0,1'b0});
        hz_memrd=0; hz_rd=0; hz_rs1=0; hz_rs2=0;
    endtask

    // ================================================================
    // TC7: Forwarding Unit
    // ================================================================
    task tc7_forward;
        $display("\n--- TC7: Forwarding Unit ---");
        fw_exrw=1; fw_exrd=5'd5; fw_wbrw=0; fw_wbrd=5'd0;
        fw_rs1=5'd5; fw_rs2=5'd0; #1;
        check("FWD  EX-EX  fwd_a=10",     {62'd0,fw_a},{62'd0,2'b10});
        check("FWD  EX-EX  fwd_b=00",     {62'd0,fw_b},{62'd0,2'b00});
        fw_exrw=0; fw_wbrw=1; fw_wbrd=5'd7; fw_rs1=5'd0; fw_rs2=5'd7; #1;
        check("FWD  MEM-WB fwd_b=01",     {62'd0,fw_b},{62'd0,2'b01});
        check("FWD  MEM-WB fwd_a=00",     {62'd0,fw_a},{62'd0,2'b00});
        fw_exrw=1; fw_exrd=5'd7; fw_wbrw=1; fw_wbrd=5'd7; fw_rs2=5'd7; #1;
        check("FWD  EX>MEM priority",     {62'd0,fw_b},{62'd0,2'b10});
        fw_exrd=5'd0; fw_wbrd=5'd0; fw_rs1=5'd0; fw_rs2=5'd0; #1;
        check("FWD  x0 no fwd_a",         {62'd0,fw_a},{62'd0,2'b00});
        check("FWD  x0 no fwd_b",         {62'd0,fw_b},{62'd0,2'b00});
        fw_exrw=0; fw_wbrw=0;
    endtask

    // ================================================================
    // TC8: Full Pipeline Integration
    // ================================================================
    task tc8_pipeline;
        $display("\n--- TC8: Pipeline Integration ---");
        rst=1; repeat(4) @(posedge clk); rst=0;
        repeat(400) @(posedge clk);
        check("PL   PC advanced",          {32'd0,(dut.pc>32'd0)},{32'd0,32'd1});
        check("PL   SNN ctrl enabled",     {31'd0,dut.u_snn.ctrl_reg[0]},{31'd0,1'b1});
        check("PL   neuron0 cur=0x100",    {16'd0,dut.u_snn.i_current[0]},{16'd0,16'h100});
        $display("  INFO: PC=0x%0h ctrl=0x%0h cur0=0x%0h vmem0=0x%0h",
            dut.pc, dut.u_snn.ctrl_reg,
            dut.u_snn.i_current[0],
            dut.u_snn.neurons[0].u_lif.v_mem);
    endtask

    // ================================================================
    // TC9: Spike via Pipeline MMIO  +  CPI monitor enabled
    // ================================================================
    task tc9_spike_pipeline;
        logic spiked;
        $display("\n--- TC9: Pipeline-driven spike (with CPI trace) ---");
        rst=1; repeat(4) @(posedge clk); rst=0;

        // Enable per-cycle pipeline monitor
        mon_en = 1;
        $display("  [cyc=NNNN] PC   | IF/ID  ID/EX  EX/MEM | stl flsh | ctrl cur0  vmem0 spk");
        $display("  %s", {"-----------------------------------------------------------------------"});

        spiked=0;
        fork
            begin : wait_spike
                @(posedge dut.u_snn.neurons[0].u_lif.spike);
                spiked=1;
                $display("  *** SPIKE DETECTED at t=%0t cyc=%0d ***", $time, cpi_cycles);
                disable timeout_blk;
            end
            begin : timeout_blk
                repeat(4000) @(posedge clk);
                $display("  WARN: no spike in 4000 cycles");
                disable wait_spike;
            end
        join_any

        // Run a few more cycles to let pipeline drain after spike
        repeat(20) @(posedge clk);
        mon_en = 0;

        check("TC9  pipeline spike",       {63'd0,spiked},{63'd0,1'b1});
        $display("  INFO: dmem[0]=0x%0h (spike result stored)", dut.u_dmem.mem[0]);

        // Print CPI report after real execution
        print_cpi_report;
    endtask

    // ================================================================
    // TC10: BEQ + JAL
    // ================================================================
    task tc10_branch_jal;
        $display("\n--- TC10: Branch / JAL ---");
        rst=1; repeat(4) @(posedge clk); rst=0;
        repeat(800) @(posedge clk);
        $display("  INFO: final PC=0x%0h  (expect 0x30)", dut.pc);
        check("TC10 JAL self-loop PC=0x30",{32'd0,(dut.pc==32'h30)},{32'd0,32'd1});
    endtask

    // ================================================================
    // Global spike monitor
    // ================================================================
    always @(posedge clk)
        if (!rst && dut.u_snn.neurons[0].u_lif.spike)
            $display("[SPIKE] t=%0t  cyc=%0d  PC=0x%0h  vmem0=0x%0h",
                     $time, cpi_cycles, dut.pc,
                     dut.u_snn.neurons[0].u_lif.v_mem);

    // ================================================================
    // MAIN
    // ================================================================
    initial begin
        pass_cnt=0; fail_cnt=0; rst=1; mon_en=0;
        alu_a='0; alu_b='0; alu_op='0;
        rf_rs1='0; rf_rs2='0; rf_rd='0; rf_wd='0; rf_we=0;
        ig_instr='0;
        lif_rst=1; lif_en=0; lif_cur='0;
        snn_valid=0; snn_we=0; snn_addr='0; snn_wdata='0;
        hz_memrd=0; hz_rd='0; hz_rs1='0; hz_rs2='0;
        fw_exrd='0; fw_wbrd='0; fw_rs1='0; fw_rs2='0; fw_exrw=0; fw_wbrw=0;
        #20;

        $display("+=======================================================+");
        $display("|      RV32I + LIF SNN  --  Full Testbench v4          |");
        $display("|      5-Stage Pipeline  |  Live CPI Tracking          |");
        $display("+=======================================================+");
        $dumpfile("dump.vcd");
        $dumpvars(0,tb);

        tc1_alu;
        tc2_regfile;
        tc3_immgen;
        tc4_lif;
        tc5_snn_mmio;
        tc6_hazard;
        tc7_forward;
        tc8_pipeline;
        tc9_spike_pipeline;   // <-- CPI report printed here
        tc10_branch_jal;

        #50;
        $display("");
        $display("+=======================================================+");
        $display("|  FINAL RESULT:  PASS=%-3d   FAIL=%-3d                  |",
                 pass_cnt, fail_cnt);
        $display(fail_cnt==0 ?
            "|  ALL TESTS PASSED                                    |" :
            "|  FAILURES DETECTED -- see above                      |");
        $display("+=======================================================+");
        $finish;
    end

    initial begin #900000; $display("[WATCHDOG] 900us timeout"); $finish; end

endmodule
