`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// tb_cpu_mul
//
// Checks the RV32M mul instruction on the full LittleRISC-V pipeline.
//
// The testbench assembles a program, writes it into instruction memory, runs it,
// and compares the stored results against a reference computed by shift and add,
// not by the * operator, so the check does not repeat the RTL's own arithmetic.
//
// Coverage:
//   - zero, one, negative, maximum and minimum operands, and products that overflow
//   - back-to-back dependent muls, with 0, 1, 2 and 4 instructions between producer and consumer
//   - rd equal to rs1, and rd equal to x0
//   - a mul result used at once as store data and by add and sub
//   - a load feeding a mul, on rs1 and on rs2 (load-use stall)
//
// Results are stored to data memory. The result area is pre-filled with a sentinel,
// because many correct results are 0 and a skipped store must not pass.
// Any other RV32M instruction in decode raises $error in risc_v.sv, which the
// runner reports as a failure.
//////////////////////////////////////////////////////////////////////////////////

module tb_cpu_mul;
    logic CLK;
    logic btnL, btnR, btnU, btnD;
    logic [2:0] sw;
    logic rx_external, tx_external;
    logic [15:0] led;
    logic [6:0] sseg;
    logic [3:0] an;

    complete_risc_v dut (.*);

    // ---- check counters, same summary format as the other testbenches ----
    int test_count = 0, pass_count = 0, fail_count = 0;

    task automatic check(input string name, input logic [31:0] actual, input logic [31:0] expected);
        test_count++;
        if (actual === expected) pass_count++;
        else begin
            fail_count++;
            $display("[FAIL] %s: expected 0x%08h, got 0x%08h", name, expected, actual);
        end
    endtask

    // ---- reference multiply: shift and add, low 32 bits ----
    function automatic logic [31:0] ref_mul(input logic [31:0] a, input logic [31:0] b);
        logic [63:0] acc = 64'd0;
        logic [63:0] sh  = {32'd0, a};
        for (int i = 0; i < 32; i++) begin
            if (b[i]) acc = acc + sh;
            sh = sh << 1;
        end
        return acc[31:0];
    endfunction

    // ---- tiny assembler ----
    function automatic logic [31:0] enc_r(input logic [6:0] f7, input int rs2, input int rs1,
                                          input logic [2:0] f3, input int rd);
        return {f7, 5'(rs2), 5'(rs1), f3, 5'(rd), 7'b0110011};
    endfunction
    function automatic logic [31:0] enc_i(input logic [11:0] imm, input int rs1, input logic [2:0] f3,
                                          input int rd, input logic [6:0] op);
        return {imm, 5'(rs1), f3, 5'(rd), op};
    endfunction
    function automatic logic [31:0] enc_s(input logic [11:0] imm, input int rs2, input int rs1);
        return {imm[11:5], 5'(rs2), 5'(rs1), 3'b010, imm[4:0], 7'b0100011};
    endfunction
    function automatic logic [31:0] enc_u(input logic [19:0] imm, input int rd);
        return {imm, 5'(rd), 7'b0110111};
    endfunction

    logic [31:0] prog [$];
    string       res_name [$];
    logic [31:0] res_exp  [$];

    task automatic emit(input logic [31:0] w);
        prog.push_back(w);
    endtask
    task automatic li(input int rd, input logic [31:0] v);
        logic [19:0] hi;
        hi = 20'((v + 32'h800) >> 12);
        emit(enc_u(hi, rd));
        emit(enc_i(v[11:0], rd, 3'b000, rd, 7'b0010011));   // addi rd, rd, lo
    endtask
    task automatic mul(input int rd, input int rs1, input int rs2);
        emit(enc_r(7'b0000001, rs2, rs1, 3'b000, rd));
    endtask
    task automatic add(input int rd, input int rs1, input int rs2);
        emit(enc_r(7'b0000000, rs2, rs1, 3'b000, rd));
    endtask
    task automatic sub(input int rd, input int rs1, input int rs2);
        emit(enc_r(7'b0100000, rs2, rs1, 3'b000, rd));
    endtask
    task automatic nop();
        emit(enc_i(12'd0, 0, 3'b000, 0, 7'b0010011));       // addi x0, x0, 0
    endtask
    task automatic lw(input int rd, input int imm);
        emit(enc_i(12'(imm), 31, 3'b010, rd, 7'b0000011));  // lw rd, imm(x31)
    endtask
    // store a register to the next result slot and remember what it should hold
    task automatic store_result(input int rs, input string name, input logic [31:0] expected);
        emit(enc_s(12'(4 * res_exp.size()), rs, 31));       // sw rs, 4*n(x31)
        res_name.push_back(name);
        res_exp.push_back(expected);
    endtask

    localparam int SCRATCH_OFF = 12'h700;                   // scratch word for the load tests
    localparam int SENTINEL_WORDS = 128;
    localparam logic [31:0] SENTINEL = 32'hDEAD_BEEF;

    task automatic case_mul(input logic [31:0] a, input logic [31:0] b, input string name);
        li(1, a);
        li(2, b);
        mul(3, 1, 2);
        store_result(3, name, ref_mul(a, b));
    endtask

    task automatic build_program();
        logic [31:0] exp_v;
        emit(enc_u(20'h4, 31));                             // lui x31, 0x4  -> data memory base 0x4000

        // operand corner cases
        case_mul(32'd0,          32'd12345,      "0 * 12345");
        case_mul(32'd1,          32'h7FFF_FFFF,  "1 * max");
        case_mul(32'hFFFF_FFFF,  32'hFFFF_FFFF,  "-1 * -1");
        case_mul(32'hFFFF_FFFF,  32'd5,          "-1 * 5");
        case_mul(32'h7FFF_FFFF,  32'h7FFF_FFFF,  "max * max");
        case_mul(32'h8000_0000,  32'h8000_0000,  "min * min");
        case_mul(32'h8000_0000,  32'hFFFF_FFFF,  "min * -1");
        case_mul(32'h1234_5678,  32'h9ABC_DEF0,  "0x12345678 * 0x9abcdef0");
        case_mul(32'h0000_FFFF,  32'h0000_FFFF,  "0xffff * 0xffff");
        case_mul(32'h0001_0000,  32'h0001_0000,  "65536 * 65536 overflows to 0");
        case_mul(32'hFFFF_FFF9,  32'd6,          "-7 * 6");
        case_mul(32'd100000,     32'd100000,     "100000 * 100000");

        // dependent chain, producer immediately before consumer
        li(5, 32'd3);
        mul(6, 5, 5);                                       // 9
        mul(7, 6, 5);                                       // 27, rs1 forwarded from the mul before
        mul(8, 7, 7);                                       // 729, both operands forwarded
        store_result(6, "chain 3*3", 32'd9);
        store_result(7, "chain 9*3", 32'd27);
        store_result(8, "chain 27*27", 32'd729);

        // distance 1, 2 and 4 between producer and consumer
        li(9, 32'd5);
        mul(10, 9, 9);                                      // 25
        nop();
        mul(11, 10, 9);                                     // 125
        nop(); nop();
        mul(12, 11, 9);                                     // 625
        nop(); nop(); nop(); nop();
        mul(14, 12, 9);                                     // 3125, read from the register file
        store_result(10, "distance 0 then 25", 32'd25);
        store_result(11, "distance 1 gives 125", 32'd125);
        store_result(12, "distance 2 gives 625", 32'd625);
        store_result(14, "distance 4 gives 3125", 32'd3125);

        // rd equal to rs1
        li(15, 32'd7);
        li(16, 32'd6);
        mul(15, 15, 16);
        store_result(15, "rd == rs1", 32'd42);

        // rd equal to x0 is discarded
        li(17, 32'd5);
        mul(0, 17, 17);
        add(18, 0, 17);                                     // x0 must still read 0
        store_result(0,  "mul into x0 leaves x0 at 0", 32'd0);
        store_result(18, "x0 + 5 after mul into x0", 32'd5);

        // result used at once as store data, and by add and sub
        mul(19, 17, 17);                                    // 25
        store_result(19, "mul result stored at once", 32'd25);
        mul(27, 17, 17);                                    // 25
        add(28, 27, 17);                                    // 30
        sub(29, 28, 27);                                    // 5
        store_result(28, "add using mul result", 32'd30);
        store_result(29, "sub using mul result", 32'd5);

        // load feeding mul, on rs1 and on rs2
        li(20, 32'hFFFF_FFFD);                              // -3
        emit(enc_s(12'(SCRATCH_OFF), 20, 31));              // sw x20, scratch(x31)
        lw(21, SCRATCH_OFF);
        mul(22, 21, 21);                                    // load-use on both operands, 9
        lw(23, SCRATCH_OFF);
        mul(24, 17, 23);                                    // load-use on rs2, 5 * -3
        lw(25, SCRATCH_OFF);
        mul(26, 25, 17);                                    // load-use on rs1, -3 * 5
        store_result(22, "load feeds both operands", 32'd9);
        store_result(24, "load feeds rs2", 32'hFFFF_FFF1);
        store_result(26, "load feeds rs1", 32'hFFFF_FFF1);
        // everything after the last instruction is zero, which the cpu treats as the end
    endtask

    initial begin
        CLK = 1'b0;
        forever #5 CLK = ~CLK;
    end

    initial begin
        btnL = 0; btnR = 0; btnU = 0; btnD = 0;
        rx_external = 1'b1;
        sw = 3'b011;                                        // reset high, GO high

        // reference self-check against known products, before any hardware is involved
        check("ref_mul 100000*100000", ref_mul(32'd100000, 32'd100000), 32'h540B_E400);
        check("ref_mul 0xffff*0xffff", ref_mul(32'h0000_FFFF, 32'h0000_FFFF), 32'hFFFE_0001);
        check("ref_mul -7*6",          ref_mul(32'hFFFF_FFF9, 32'd6),        32'hFFFF_FFD6);
        check("ref_mul max*max",       ref_mul(32'h7FFF_FFFF, 32'h7FFF_FFFF), 32'd1);
        check("ref_mul min*-1",        ref_mul(32'h8000_0000, 32'hFFFF_FFFF), 32'h8000_0000);

        build_program();

        #1;                                                 // after the memories' own initial blocks
        for (int i = 0; i < 4096; i++) dut.I_MEM.RAM[i] = 32'd0;     // no stale code after the program
        for (int i = 0; i < prog.size(); i++) dut.I_MEM.RAM[i] = prog[i];
        for (int i = 0; i < SENTINEL_WORDS; i++) dut.D_MEM.RAM[i] = SENTINEL;

        #49;
        sw = 3'b010;                                        // release reset, GO stays high

        wait (dut.CPU.Finish_Ctr == 2'd3);
        repeat (4) @(posedge CLK);

        for (int i = 0; i < res_exp.size(); i++)
            check(res_name[i], dut.D_MEM.RAM[i], res_exp[i]);
        check("scratch word holds the stored -3", dut.D_MEM.RAM[SCRATCH_OFF / 4], 32'hFFFF_FFFD);
        check("x0 is still zero", dut.CPU.registers.REG[0], 32'd0);

        $display("program: %0d instructions, %0d results checked", prog.size(), res_exp.size());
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
        $display("[FATAL] tb_cpu_mul watchdog timeout, the program never reached its end");
        $display("  Result:      1 TESTS FAILED");
        $finish;
    end
endmodule
