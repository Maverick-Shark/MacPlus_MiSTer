`timescale 1ns/1ps
module tb_memory #(parameter RETRY=0, FULL=0);
    reg clk_ram=0, scanclk=0, clk_cap=0, pll_locked=0;
    always #5 clk_ram = !clk_ram;
    always #10 scanclk = !scanclk;
    wire phase_en, updn, calibrated;
    wire [4:0] cntsel;
    wire phase_done = !phase_en;
    real phase=1.5625;
    always @(posedge phase_en) begin
        if (cntsel !== 1) $fatal(1,"wrong DPS counter");
        phase=phase+(updn ? 0.15625 : -0.15625);
    end
    always @(clk_ram) clk_cap <= #(phase) clk_ram;
    wire PSRAM_CE_N, PSRAM2_CE_N;
    tri0 [3:0] PSRAM_SIO_IN, PSRAM2_SIO_IN;
    wire [3:0] PSRAM_SIO_OUT, PSRAM2_SIO_OUT;
    wire [3:0] PSRAM_SIO_OE, PSRAM2_SIO_OE;
    for (genvar i=0; i<4; i=i+1) begin
        assign PSRAM_SIO_IN[i] = PSRAM_SIO_OE[i] ? PSRAM_SIO_OUT[i] : 1'bz;
        assign PSRAM2_SIO_IN[i] = PSRAM2_SIO_OE[i] ? PSRAM2_SIO_OUT[i] : 1'bz;
    end
    // Use the model's high impedance idle level with the board pull-downs
    // modelled by tri0, so a command can override them as soon as CE falls.
    aps6404l_model #(.IDLE_NS(4'bzzzz),.TACLK_NS(2.0),.MISS_35(RETRY)) chip1 (
        .sclk(clk_ram), .ce_n(PSRAM_CE_N), .sio(PSRAM_SIO_IN));
    aps6404l_model #(.IDLE_NS(4'bzzzz),.TACLK_NS(5.5),.START_QPI(1)) chip2 (
        .sclk(clk_ram), .ce_n(PSRAM2_CE_N), .sio(PSRAM2_SIO_IN));

    reg clk_sys = 0;
    always #15.957 clk_sys = !clk_sys;
    wire [22:0] addr1, addr2;
    wire [15:0] din1, din2, q1, q2;
    wire [1:0] ds1, ds2, rd, we, ready;
    ch96_psram phy(.clk(clk_ram), .*);
    defparam phy.cal.PASSES = FULL ? 4 : 1;
    defparam phy.cal.N_WORDS = FULL ? 16 : 4;

    reg cpu_reset=0, ram=0, rom=0, rw=1, downloading=0, upload=0;
    reg [1:0] strobes=0, ram_size=3, rom_size=1;
    reg [2:0] rom_slot=0;
    reg [21:1] cpu_addr;
    reg [15:0] cpu_data, upload_data;
    reg [15:1] av_addr=15'h5380;
    reg [20:0] upload_addr;
    wire hold, ioctl_wait;
    wire [15:0] cpu_q, av_q;
    mac_main_memory main_mem (.ps_addr(addr1),.ps_data(din1),.ps_ds(ds1),
        .rd(rd[0]),.we(we[0]),.ready(ready[0]),.q(q1),.*);

    reg [1:0] slot=0, mount=0, wr_req=0, fetch_req=0, loading=0;
    reg [21:0] read0=0, read1=0, wr0=0, wr1=0, fetch0=0, fetch1=0;
    reg [15:0] data0, data1;
    reg [1:0] mask0=3, mask1=3;
    wire [1:0] grant, wr_ack, fetch_ack;
    wire [7:0] disk_byte;
    wire [15:0] fetch_data;
    reg cen=0;
    mac_disk_memory disks (.ps_addr(addr2),.ps_data(din2),.ps_ds(ds2),
        .rd(rd[1]),.we(we[1]),.ready(ready[1]),.q(q2),.ds0(mask0),.ds1(mask1),.*);

    integer ops=0;
    always @(posedge clk_ram) if (we[0] || rd[0]) ops <= ops+1;
    task automatic cycle(input is_rom, input is_read, input [21:0] a,
                         input [1:0] mask, input [15:0] value);
        integer prior;
        begin
            @(negedge clk_sys);
            prior=ops;
            cpu_addr=a[21:1]; ram=!is_rom; rom=is_rom; rw=is_read;
            strobes=0;
            repeat(2) @(negedge clk_sys);
            if(!hold || ops!=prior) $fatal(1,"early DTACK");
            strobes=mask; cpu_data=value;
            @(negedge clk_sys);
            while(hold) @(negedge clk_sys);
            if(is_read && cpu_q!==value) $fatal(1,"read %h expected %h got %h",a,value,cpu_q);
            repeat(6) @(negedge clk_sys);
            if(ops>prior+1 || (!is_read && ops!=prior+1) || hold) $fatal(1,"duplicate command");
            ram=0; rom=0; strobes=0;
        end
    endtask
    task automatic load(input [20:0] a, input [15:0] data);
        begin
            @(negedge clk_sys);
            downloading=1; upload=1; upload_addr=a; upload_data=data;
            @(negedge clk_sys);
            upload=0;
            while(ioctl_wait) @(negedge clk_sys);
            downloading=0;
        end
    endtask
    task automatic disk_read(input d, input [21:0] a, input [7:0] value);
        begin
            @(negedge clk_sys);
            if(d) read1=a; else read0=a;
            slot=1<<d; cen=1;
            do @(posedge clk_sys); while(grant[d]!==1);
            @(negedge clk_sys);
            cen=0; slot=0;
            if(disk_byte!==value) $fatal(1,"disk %b @%h got %h expected %h",d,a,disk_byte,value);
        end
    endtask
    task automatic disk_write(input d, input [21:0] a, input [15:0] data, input [1:0] mask);
        begin
            @(negedge clk_sys);
            if(d) begin wr1=a; data1=data; mask1=mask; end
            else begin wr0=a; data0=data; mask0=mask; end
            wr_req[d]=1;
            do @(posedge clk_sys); while(wr_ack[d]!==1);
            @(negedge clk_sys); wr_req[d]=0;
        end
    endtask

    integer i, prev_ops;
    initial begin
        #100; pll_locked=1;
        load(0,16'h3412); // host already waiting during the calibration sweep
        if(!calibrated) $fatal(1,"early transfer");
        cycle(1,1,0,3,16'h1234);
        prev_ops=ops;
        cycle(1,1,0,3,16'h1234);
        if(ops!=prev_ops) $fatal(1,"ROM hit fetched twice");
        load(0,16'h5634);
        cycle(1,1,0,3,16'h3456);
        for (i=0;i<4;i=i+1) begin
            rom_slot=i;
            rom_size=i%3;
            load(i<<18,16'h2010+i);
            if(addr1!==(23'h400000+(i<<19))) $fatal(1,"boot address");
            cycle(1,1,22'h3c0000,3,16'h1020+(i<<8));
        end
        rom_slot=4; rom_size=3;
        load(21'h17ffff,16'hfeaa);
        cycle(1,1,22'h0ffffe,3,16'haafe);
        if(addr1!==23'h6ffffe) $fatal(1,"custom slot");

        fork
            begin
                for(i=0;i<4;i=i+1) begin
                    ram_size=i;
                    cycle(0,0,22'h3fa700,3,16'h1122);
                    if(addr1!==(i==0 ? 23'h1a700 : i==1 ? 23'h7a700 : i==2 ? 23'hfa700 : 23'h3fa700))
                        $fatal(1,"RAM mask");
                    cycle(0,0,22'h3fa700,2,16'h3300);
                    cycle(0,0,22'h3fa700,1,16'h0044);
                    cycle(0,1,22'h3fa700,3,16'h3344);
                    cycle(0,0,22'h00a700,3,16'h55aa);
                    // Evict the line, then fetch the two byte writes from QPI.
                    prev_ops=ops;
                    cycle(0,1,22'h3fa700,3,16'h3344);
                    if(ops!=prev_ops+1) $fatal(1,"expected RAM eviction");
                    cycle(0,0,22'h00a700,2,16'h7700);
                    cycle(0,1,22'h00a700,3,16'h77aa);
                    if(av_q!==16'h3344) $fatal(1,"AV mirror");
                end
            end
            begin
                loading=3;
                fork
                    disk_write(0,22'h3ffffe,16'hcaf0,3);
                    disk_write(1,22'h3ffffe,16'h77be,3);
                join
                loading=0;
                disk_read(1,22'h3fffff,8'hbe);
                disk_read(0,22'h3ffffe,8'hca);
                disk_write(0,22'h3ffffe,16'h0066,1);
                disk_read(0,22'h3fffff,8'h66);
                disk_read(1,22'h3ffffe,8'h77);
                fetch0=22'h3ffffe; fetch_req=1;
                do @(posedge clk_sys); while(fetch_ack[0]!==1);
                if(fetch_data!==16'hca66) $fatal(1,"sector fetch");
                @(negedge clk_sys); fetch_req=0;
                mount=3; @(negedge clk_sys); mount=0;
                if(disks.valid!=0) $fatal(1,"stale prefetch on mount");
            end
        join
        if(chip1.tsp_fails || chip2.tsp_fails || chip1.thd_fails || chip2.thd_fails)
            $fatal(1,"PSRAM timing");
        $display("PASS dual QPI, RAM and ROM masks, byte lanes, AV mirror, disks and sector fetch");
        $finish;
    end
    initial #50000000 $fatal(1,"timeout");
endmodule
