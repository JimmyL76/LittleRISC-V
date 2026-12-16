`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// tb_cpu_x0
//
// x0 must read as zero no matter what is written to it.
//
// A plain "j" is "jal x0, offset", so every unconditional jump writes its link
// address to x0. Common instructions read x0: li is addi rd, x0, imm, mv is
// addi rd, rs, 0 or add rd, x0, rs, and beqz and bnez compare against x0.
// If a write to x0 can be seen by a later read, those instructions compute
// wrong values.
//
// Each case writes something to x0 and then reads x0 at pipeline distances 1 to 5.
// Every read must return 0, which makes each result equal to x1 (5).
//////////////////////////////////////////////////////////////////////////////////

module tb_cpu_x0;
    logic CLK;
    logic btnL, btnR, btnU, btnD;
    logic [2:0] sw;
    logic rx_external, tx_external;
    logic [15:0] led;
    logic [6:0] sseg;
    logic [3:0] an;

    complete_risc_v dut (.*);

    int test_count = 0, pass_count = 0, fail_count = 0;
    task automatic check(input string name, input logic [31:0] actual, input logic [31:0] expected);
        test_count++;
        if (actual === expected) pass_count++;
        else begin
            fail_count++;
            $display("[FAIL] %s: expected 0x%08h, got 0x%08h", name, expected, actual);
        end
    endtask

    function automatic logic [31:0] r_type(input logic [6:0] f7, input logic [2:0] f3, input int rd, input int rs1, input int rs2);
        return {f7, 5'(rs2), 5'(rs1), f3, 5'(rd), 7'b0110011};
    endfunction
    function automatic logic [31:0] addi(input int rd, input int rs1, input int imm);
        return {12'(imm), 5'(rs1), 3'b000, 5'(rd), 7'b0010011};
    endfunction
    function automatic logic [31:0] lw(input int rd, input int rs1, input int imm);
        return {12'(imm), 5'(rs1), 3'b010, 5'(rd), 7'b0000011};
    endfunction
    function automatic logic [31:0] sw_(input int rs2, input int rs1, input int imm);
        return {imm[11:5] == 0 ? 7'd0 : 7'(imm >> 5), 5'(rs2), 5'(rs1), 3'b010, 5'(imm & 31), 7'b0100011};
    endfunction
    // jal x0, +offset (offset in bytes, even)
    function automatic logic [31:0] jal_x0(input int off);
        logic [20:0] o = 21'(off);
        return {o[20], o[10:1], o[11], o[19:12], 5'd0, 7'b1101111};
    endfunction

    logic [31:0] prog [$];
    task automatic emit(input logic [31:0] w); prog.push_back(w); endtask
    task automatic nops(input int n); repeat (n) emit(addi(0, 0, 0)); endtask

    // five reads of x0 after the write, each into its own register: x(base) .. x(base+4)
    // add rd, x0, x1 equals x1 when x0 reads 0
    task automatic read_x0_five(input int base);
        for (int k = 0; k < 5; k++) emit(r_type(7'h00, 3'b000, base + k, 0, 1));
    endtask

    logic [31:0] x1_value = 32'd5;

    task automatic build();
        emit(addi(1, 0, 5));                                       // x1 = 5
        emit({12'd0, 5'd0, 3'b000, 5'd30, 7'b0110111});            // lui x30, 0 (placeholder, x30 = 0)
        emit({20'h4, 5'd31, 7'b0110111});                          // lui x31, 0x4, data memory base

        // case A: add into x0, then five reads straight after
        emit(r_type(7'h00, 3'b000, 0, 1, 1));                      // add x0, x1, x1  (would write 10)
        read_x0_five(2);                                           // x2..x6

        // case B: mul into x0
        emit(r_type(7'h01, 3'b000, 0, 1, 1));                      // mul x0, x1, x1  (would write 25)
        read_x0_five(7);                                           // x7..x11

        // case C: jal x0 (a plain j), then reads at the jump target
        emit(jal_x0(12));                                          // j +12, skips the next two
        emit(addi(20, 0, 99));                                     // skipped
        emit(addi(21, 0, 99));                                     // skipped
        read_x0_five(12);                                          // x12..x16

        // case D: load into x0, then reads
        emit(sw_(1, 31, 12'h700));                                 // sw x1, 0x700(x31)
        emit(lw(0, 31, 12'h700));                                  // lw x0, 0x700(x31)
        read_x0_five(17);                                          // x17..x21 (x20 and x21 are rewritten here)

        // case E: addi x0 with a large value, then li-style read
        emit(addi(0, 0, 1234));
        emit(addi(22, 0, 7));                                      // li x22, 7 must give 7, not 1241
        emit(addi(23, 0, 8));                                      // li x23, 8
        // after the last instruction everything is zero, which ends the program
    endtask

    initial begin CLK = 1'b0; forever #5 CLK = ~CLK; end

    initial begin
        btnL = 0; btnR = 0; btnU = 0; btnD = 0;
        rx_external = 1'b1;
        sw = 3'b011;
        build();
        #1;
        for (int i = 0; i < 4096; i++) dut.I_MEM.RAM[i] = 32'd0;
        for (int i = 0; i < prog.size(); i++) dut.I_MEM.RAM[i] = prog[i];
        #49;
        sw = 3'b010;
        wait (dut.CPU.Finish_Ctr == 2'd3);
        repeat (4) @(posedge CLK);

        for (int k = 0; k < 5; k++) begin
            check($sformatf("add into x0, read at distance %0d", k + 1),  dut.CPU.registers.REG[2 + k],  32'd5);
            check($sformatf("mul into x0, read at distance %0d", k + 1),  dut.CPU.registers.REG[7 + k],  32'd5);
            check($sformatf("jal x0, read at distance %0d", k + 1),       dut.CPU.registers.REG[12 + k], 32'd5);
        end
        // case D registers x17..x19 are plain; x20 and x21 were skip markers in case C and are rewritten here
        for (int k = 0; k < 5; k++)
            check($sformatf("lw into x0, read at distance %0d", k + 1),   dut.CPU.registers.REG[17 + k], 32'd5);
        check("addi x0, x0, 1234 then li x22, 7",  dut.CPU.registers.REG[22], 32'd7);
        check("li x23, 8 after that",              dut.CPU.registers.REG[23], 32'd8);
        check("x0 itself reads zero in the register file", dut.CPU.registers.REG[0], 32'd0);

        $display("program: %0d instructions", prog.size());
        $display("========================================");
        $display("Test Summary:");
        $display("  Total Tests: %0d", test_count);
        $display("  Passed:      %0d", pass_count);
        $display("  Failed:      %0d", fail_count);
        if (fail_count == 0) $display("  Result:      ALL TESTS PASSED");
        else                 $display("  Result:      %0d TESTS FAILED", fail_count);
        $display("========================================");
        $finish;
    end

    initial begin
        #2000000;
        $display("[FATAL] tb_cpu_x0 watchdog timeout");
        $display("  Result:      1 TESTS FAILED");
        $finish;
    end
endmodule
