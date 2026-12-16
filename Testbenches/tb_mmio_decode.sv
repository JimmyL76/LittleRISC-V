// no timescale, because mmio_controller.sv has none and a compile cannot mix the two
//////////////////////////////////////////////////////////////////////////////////
// tb_mmio_decode
//
// Unit test for the address decode in mmio_controller.
// The MMIO block must claim only 0x8000-0x8FFF (addr[15:12] == 4'h8).
// It used to claim everything with addr[15] set, which left no room for new
// peripherals at 0x9000 and above.
//
// Checks:
//   - a read drives the data bus exactly when addr[15:12] == 8
//   - a write never drives the data bus (no contention with the CPU's store data)
//   - the legacy registers still work: LED at 0x8000 and seven-segment at 0x8004
//////////////////////////////////////////////////////////////////////////////////

module tb_mmio_decode;
    logic CLK = 1'b0;
    logic RST = 1'b1;
    logic [31:0] mem_addr = 32'd0;
    logic mem_we = 1'b0, mem_valid = 1'b0, debug_active = 1'b0;
    wire  [31:0] debug_mem_data, cpu_mem_data;
    logic [31:0] cpu_drive = 32'd0;
    logic        cpu_drive_en = 1'b0;
    assign cpu_mem_data = cpu_drive_en ? cpu_drive : 32'bz;

    logic [7:0] rx_byte = 8'd0;
    logic       rx_valid = 1'b0, tx_busy = 1'b0;
    wire  [7:0] tx_byte;
    wire        tx_start;
    wire  [31:0] led_value, sseg_value;

    mmio_controller dut (
        .CLK, .RST, .mem_addr, .mem_we, .mem_valid, .debug_active,
        .debug_mem_data, .cpu_mem_data,
        .rx_byte, .rx_valid, .tx_byte, .tx_start, .tx_busy,
        .led_value, .sseg_value
    );

    always #5 CLK = ~CLK;

    int test_count = 0, pass_count = 0, fail_count = 0;

    task automatic check(input string name, input bit cond);
        test_count++;
        if (cond) pass_count++;
        else begin
            fail_count++;
            $display("[FAIL] %s", name);
        end
    endtask

    function automatic bit is_driven(input logic [31:0] bus);
        return (bus !== 32'hzzzz_zzzz);
    endfunction

    localparam int NUM_OFFSETS = 6;
    logic [11:0] offsets [NUM_OFFSETS] = '{12'h000, 12'h004, 12'h008, 12'h00C, 12'h010, 12'hFFC};

    initial begin
        repeat (3) @(posedge CLK);
        RST = 1'b0;
        @(posedge CLK);

        // decode sweep over addr[15:12]
        for (int hi = 0; hi < 16; hi++) begin
            for (int o = 0; o < NUM_OFFSETS; o++) begin
                mem_addr = {16'd0, hi[3:0], offsets[o]};

                mem_we = 1'b0;
                #1;
                check($sformatf("read 0x%04h drives cpu bus iff in 0x8000-0x8FFF", mem_addr[15:0]),
                      is_driven(cpu_mem_data) == (hi == 8));
                check($sformatf("read 0x%04h drives debug bus iff in 0x8000-0x8FFF", mem_addr[15:0]),
                      is_driven(debug_mem_data) == (hi == 8));

                // a write must never drive, the cpu owns the bus then
                mem_we = 1'b1;
                cpu_drive = 32'hA5A5_5A5A;
                cpu_drive_en = 1'b1;
                #1;
                check($sformatf("write 0x%04h leaves the bus to the cpu", mem_addr[15:0]),
                      cpu_mem_data === 32'hA5A5_5A5A);
                cpu_drive_en = 1'b0;
                mem_we = 1'b0;
            end
        end

        // legacy registers still work
        mem_addr = 32'h0000_8000; mem_we = 1'b1; cpu_drive = 32'h0000_BEEF; cpu_drive_en = 1'b1;
        @(posedge CLK); #1;
        check("LED register written through 0x8000", led_value === 32'h0000_BEEF);
        cpu_drive_en = 1'b0; mem_we = 1'b0;
        @(posedge CLK); #1;
        check("LED register reads back through 0x8000", cpu_mem_data === 32'h0000_BEEF);

        mem_addr = 32'h0000_8004; mem_we = 1'b1; cpu_drive = 32'h1234_5678; cpu_drive_en = 1'b1;
        @(posedge CLK); #1;
        check("seven-segment register written through 0x8004", sseg_value === 32'h1234_5678);
        cpu_drive_en = 1'b0; mem_we = 1'b0;
        @(posedge CLK); #1;
        check("seven-segment register reads back through 0x8004", cpu_mem_data === 32'h1234_5678);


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
        #1000000;
        $display("[FATAL] tb_mmio_decode watchdog timeout");
        $display("  Result:      1 TESTS FAILED");
        $finish;
    end
endmodule
