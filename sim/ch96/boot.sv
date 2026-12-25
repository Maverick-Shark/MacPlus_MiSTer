// System-level simulation. One tick per Mac system clock. Use synchronous
// latency models here. The pin-level test exercises the actual PLL sweep,
// asynchronous bridge and APS6404L wire protocol.
module pll(input refclk, output outclk_0, outclk_1, locked);
    assign outclk_0=refclk;
    assign outclk_1=refclk;
    assign locked=1;
endmodule
module ch96_psram_pll(input refclk, phase_en, updn, input [4:0] cntsel,
    output clk, clk_cap, locked, phase_done);
    assign clk=refclk;
    assign clk_cap=refclk;
    assign locked=1;
    assign phase_done=0;
endmodule
module bank(input clk, rd, we, input [1:0] ds,
            input [22:0] addr, input [15:0] din, output reg [15:0] dout, output ready);
    reg [15:0] mem[0:4194303];
    reg [2:0] delay_count=0;
    assign ready=!delay_count;
    always @(posedge clk) begin
        if(!ready) delay_count<=delay_count-1;
        if(rd || we) begin
            if(!ready || rd==we || addr[0] || !ds) $fatal(1,"invalid command");
            if(we && ds[0]) mem[addr[22:1]][7:0]<=din[7:0];
            if(we && ds[1]) mem[addr[22:1]][15:8]<=din[15:8];
            if(rd) dout<=mem[addr[22:1]];
            delay_count<=rd ? 5 : 3;
        end
    end
endmodule
module ch96_psram (
    input clk, scanclk, clk_cap, pll_locked, phase_done,
    output phase_en, updn, calibrated,
    output [4:0] cntsel,
    input [22:0] addr1, addr2,
    input [1:0] ds1, ds2,
    input [15:0] din1, din2,
    input [1:0] rd, we,
    output [1:0] ready,
    output [15:0] q1, q2,
    output PSRAM_CE_N, PSRAM2_CE_N,
    output [3:0] PSRAM_SIO_OUT, PSRAM_SIO_OE, PSRAM2_SIO_OUT, PSRAM2_SIO_OE,
    input [3:0] PSRAM_SIO_IN, PSRAM2_SIO_IN
);
    assign calibrated=1;
    // Optionally model a warm restart with the Plus ROMBase low-memory
    // global preserved. This avoids repeating the cold RAM test.
    initial if ($test$plusargs("warm")) begin
        main.mem[21'h157]=16'h0040;
        main.mem[21'h158]=16'h0000;
    end
    bank main(clk,rd[0],we[0],ds1,addr1,din1,q1,ready[0]);
    bank disk(clk,rd[1],we[1],ds2,addr2,din2,q2,ready[1]);
endmodule

module boot (
    input clk, reset, fp, uio, strobe,
    input [15:0] word,
    input [21:0] inspect,
    output [15:0] memory, disk,
    output waiting, pixel, hs, vs, de, cpu, overlay, inserted,
    output [7:0] green,
    output [23:0] addr,
    output [6:0] requests,
    output [31:0] lba, writes, reads, disk_reads, screen_writes,
    output [1:0] motor, byte_enable,
    output [19:0] ram_addr,
    output [15:0] ram_din
);
    wire [45:0] hb;
    assign hb[35:33]={fp,uio,strobe};
    assign hb[31:16]=word;
    assign waiting=hb[37];
    emu dut(.CLK_50M(clk),.RESET(reset),.HPS_BUS(hb),
            .CE_PIXEL(pixel),.VGA_HS(hs),.VGA_VS(vs),.VGA_DE(de),.VGA_G(green));
    assign byte_enable=(dut.ps_we[0] && dut.addr1<23'h100000) ? dut.ds1 : 0;
    assign ram_addr=dut.addr1[19:0];
    assign ram_din=dut.din1;
    assign cpu=dut._cpuReset;
    assign overlay=dut.memoryOverlayOn;
    assign inserted=dut.dsk_int_ins;
    assign addr={dut.cpuAddr[23:1],1'b0};
    assign motor=dut.diskMotor;
    assign memory=dut.phy.main.mem[inspect];
    assign disk=dut.phy.disk.mem[inspect];
    assign requests=dut.sd_rd;
    assign lba=dut.sd_lba[2];
    always @(posedge clk) begin
        if(dut.DDRAM_WE || dut.DDRAM_RD) $fatal(1,"unexpected DDR transaction");
        if(dut.ps_we[0] && !dut.addr1[22]) begin
            writes<=writes+1;
            if(dut.addr1>=23'h0fa700 && dut.addr1<23'h0ffc80) screen_writes<=screen_writes+1;
        end
        if(dut.ps_rd[0]) reads<=reads+1;
        if(dut.ps_rd[1]) disk_reads<=disk_reads+1;
    end
endmodule
