// One outstanding command per chip. Multi-bit buses are held constant until
// the return toggle crosses back. Only the toggles need synchronizers.
module mac_psram_port (
    input clk_sys, clk_ram, calibrated,
    input start, write,
    input [22:0] addr,
    input [15:0] data,
    input [1:0] ds,
    output reg busy = 0,
    output done,
    output reg [15:0] result,
    output reg [22:0] ps_addr,
    output reg [15:0] ps_data,
    output reg [1:0] ps_ds,
    output rd, we,
    input ready,
    input [15:0] q
);
    reg request = 0, ack = 0, writing;
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *) reg [1:0] req_sync = 0, ack_sync = 0;
    assign done = busy && ack_sync[1] == request;

    always @(posedge clk_sys) begin
        ack_sync <= {ack_sync[0],ack};
        if (start && !busy) begin
            ps_addr <= {addr[22:1],1'b0};
            ps_data <= data;
            ps_ds <= write ? ds : 2'b11;
            writing <= write;
            busy <= 1;
            request <= !request;
        end
        if (done) busy <= 0;
    end

    reg active = 0;
    wire launch = calibrated && !active && ready && req_sync[1] != ack;
    assign rd = launch && !writing;
    assign we = launch && writing;
    always @(posedge clk_ram) begin
        req_sync <= {req_sync[0],request};
        if (!calibrated) active <= 0;
        else if (launch) active <= 1;
        else if (active && ready) begin
            active <= 0;
            result <= q;
            ack <= req_sync[1];
        end
    end
endmodule

module mac_main_memory (
    input clk_sys, clk_ram, calibrated,
    input cpu_reset, ram, rom, rw,
    input [1:0] strobes, ram_size, rom_size,
    input [2:0] rom_slot,
    input [21:1] cpu_addr,
    input [15:0] cpu_data,
    output hold,
    output [15:0] cpu_q,
    input [15:1] av_addr,
    output [15:0] av_q,
    input downloading, upload,
    input [20:0] upload_addr,
    input [15:0] upload_data,
    output ioctl_wait,
    output [22:0] ps_addr,
    output [15:0] ps_data,
    output [1:0] ps_ds,
    output rd, we,
    input ready,
    input [15:0] q
);
    // Mirror the installed RAM and the active ROM as the Mac address
    // controller does. The overlay has already been decoded by addrDecoder.
    wire [5:0] bank_mask = ram_size == 0 ? 6'h01 : ram_size == 1 ? 6'h07 :
                           ram_size == 2 ? 6'h0f : 6'h3f;
    wire [3:0] rom_mask = rom_size == 0 ? 4'h0 : rom_size == 1 ? 4'h1 :
                          rom_size == 2 ? 4'h3 : 4'hf;
    wire [5:0] bank = cpu_addr[21:16] & bank_mask;
    wire [3:0] page = cpu_addr[19:16] & rom_mask;
    wire [22:0] mac_addr = ram ? {1'b0,bank,cpu_addr[15:1],1'b0} :
                           rom_slot[2] ? {3'b110,page,cpu_addr[15:1],1'b0} :
                           {2'b10,rom_slot[1:0],page[2:0],cpu_addr[15:1],1'b0};

    // Absorb a ROM word even during calibration or an outstanding CPU cycle.
    reg pending = 0;
    reg [20:0] loader_addr;
    reg [15:0] loader_data;
    reg loader, cancelled, last_rw;
    reg complete = 0;
    wire busy, done;
    wire access = (ram || (rom && rw)) && !cpu_reset && !downloading;
    wire selected = access && |strobes;
    wire finished = complete && last_rw == rw;
    // The IWM byte polling loops cannot afford a QPI round trip on
    // every instruction. Keep 2K words each of RAM and ROM in M10Ks.
    // The full physical tag includes the selected bank / ROM slot.
    wire [15:0] result;
    wire [11:0] index = {mac_addr[22],mac_addr[11:1]};
    reg [26:0] cache [0:4095];
    reg [26:0] line;
    reg [11:0] lookup;
    integer i;
    initial for (i=0; i<4096; i=i+1) cache[i] = 0;
    wire match_line = lookup == index && line[26:16] == {1'b1,mac_addr[21:12]};
    wire hit = rw && match_line;
    wire cpu_start = selected && !finished && !busy && !pending && !upload && !hit;
    wire load_start = pending && !busy;
    wire response = done && !loader && !cancelled && last_rw && rw;
    wire post_write = cpu_start && !rw;
    assign ioctl_wait = pending || upload;
    assign hold = access && !(selected && (finished || response || hit || post_write));
    assign cpu_q = (finished || response) ? result : line[15:0];

    // A write is acknowledged once the bridge owns its address and data.
    // There is no other RAM writer. Replace a full word, merge a known
    // byte pair, or drop the line if the untouched byte isn't cached.
    // A new ROM word invalidates its index before the CPU can resume.
    wire [11:0] update_index = load_start ? {1'b1,loader_addr[10:0]} :
                               post_write ? index : {ps_addr[22],ps_addr[11:1]};
    wire [26:0] written = {&strobes || match_line,mac_addr[21:12],
                           strobes[1] ? cpu_data[15:8] : line[15:8],
                           strobes[0] ? cpu_data[7:0] : line[7:0]};
    always @(posedge clk_sys) begin
        lookup <= index;
        line <= cache[index];
        if (load_start || post_write || response)
            cache[update_index] <= load_start ? 27'd0 : post_write ? written :
                                   {1'b1,ps_addr[21:12],result};
    end

    always @(posedge clk_sys) begin
        if (upload) begin
            pending <= 1;
            loader_addr <= upload_addr;
            loader_data <= {upload_data[7:0],upload_data[15:8]};
        end
        if (load_start || cpu_start) begin
            loader <= load_start;
            last_rw <= rw;
            cancelled <= 0;
        end else if (!selected || last_rw != rw) cancelled <= 1;
        if (post_write) complete <= 1;
        else if (!selected || last_rw != rw) complete <= 0;
        else if (response) complete <= 1;
        if (done && loader) pending <= 0;
    end

    mac_psram_port port (
        .clk_sys(clk_sys), .clk_ram(clk_ram), .calibrated(calibrated),
        .start(load_start || cpu_start), .write(load_start || !rw),
        .addr(load_start ? {1'b1,loader_addr,1'b0} : mac_addr),
        .data(load_start ? loader_data : cpu_data),
        .ds(load_start ? 2'b11 : strobes),
        .busy(busy), .done(done), .result(result),
        .ps_addr(ps_addr), .ps_data(ps_data), .ps_ds(ps_ds),
        .rd(rd), .we(we), .ready(ready), .q(q)
    );

    // Both screens and both sound buffers fit in the last bank. They must
    // meet the fixed video/audio slots even during a long CPU transaction.
    reg [7:0] high [0:32767], low [0:32767];
    reg [15:0] av;
    always @(posedge clk_sys) begin
        if (cpu_start && !rw && bank == bank_mask) begin
            if (strobes[1]) high[cpu_addr[15:1]] <= cpu_data[15:8];
            if (strobes[0]) low[cpu_addr[15:1]] <= cpu_data[7:0];
        end
        av <= {high[av_addr],low[av_addr]};
    end
    assign av_q = av;
endmodule

// PSRAM2 is split into two 4 MiB images. Drive reads use the original
// cen/cep grant timing. Loads, commits and SD writeback are handshaked.
module mac_disk_memory (
    input clk_sys, clk_ram, calibrated, cen,
    input [1:0] slot, mount,
    input [21:0] read0, read1,
    output [1:0] grant,
    output reg [7:0] disk_byte,
    input [1:0] wr_req, fetch_req, loading,
    input [21:0] wr0, wr1, fetch0, fetch1,
    input [15:0] data0, data1,
    input [1:0] ds0, ds1,
    output [1:0] wr_ack, fetch_ack,
    output [15:0] fetch_data,
    output [22:0] ps_addr,
    output [15:0] ps_data,
    output [1:0] ps_ds,
    output rd, we,
    input ready,
    input [15:0] q
);
    reg [1:0] valid = 0;
    reg [21:1] tag0, tag1;
    reg [15:0] cache0, cache1;
    wire [1:0] hit = valid & {tag1 == read1[21:1],tag0 == read0[21:1]};
    assign grant = slot & hit & ~mount;
    always @(posedge clk_sys) if (cen) begin
        if (grant[0]) disk_byte <= read0[0] ? cache0[7:0] : cache0[15:8];
        if (grant[1]) disk_byte <= read1[0] ? cache1[7:0] : cache1[15:8];
    end

    // Alternate drives and give the stream a turn between maintenance
    // transfers. Within a drive the SD writer waits for the loader.
    wire [1:0] miss = ~hit & ~mount;
    wire [1:0] service = wr_req | fetch_req;
    reg next_drive = 0;
    reg [1:0] prefer_read = 2'b11;
    wire [1:0] candidates = miss | service;
    wire drive = candidates[next_drive] ? next_drive : !next_drive;
    wire stream = miss[drive] && (prefer_read[drive] || !service[drive]);
    wire write = !stream && wr_req[drive];
    wire [21:0] offset = stream ? (drive ? read1 : read0) :
                         write ? (drive ? wr1 : wr0) : (drive ? fetch1 : fetch0);
    wire busy, done;
    wire start = !busy && |candidates;
    reg target, reading, writing, from_loader, aborted;
    wire [1:0] target_mask = target ? 2'b10 : 2'b01;
    wire same_source = loading[target] == from_loader;
    wire [21:0] live_addr = writing ? (target ? wr1 : wr0) : (target ? fetch1 : fetch0);
    wire current = writing ? (wr_req[target] && same_source) : fetch_req[target];
    wire respond = done && !reading && !aborted && current && live_addr[21:1] == ps_addr[21:1];
    assign wr_ack = target_mask & {2{respond && writing}};
    assign fetch_ack = target_mask & {2{respond && !writing}} & ~mount;

    always @(posedge clk_sys) begin
        if (start) begin
            target <= drive;
            next_drive <= !drive;
            prefer_read[drive] <= !stream;
            reading <= stream;
            writing <= write;
            from_loader <= loading[drive];
            aborted <= 0;
        end else if (busy && (reading ? mount[target] : !current))
            aborted <= 1;

        if (done && reading && !aborted) begin
            valid[target] <= 1;
            if (target) begin
                tag1 <= ps_addr[21:1];
                cache1 <= fetch_data;
            end else begin
                tag0 <= ps_addr[21:1];
                cache0 <= fetch_data;
            end
        end
        if (mount[0] || (done && writing && !target && tag0 == ps_addr[21:1])) valid[0] <= 0;
        if (mount[1] || (done && writing &&  target && tag1 == ps_addr[21:1])) valid[1] <= 0;
    end

    mac_psram_port port (
        .clk_sys(clk_sys), .clk_ram(clk_ram), .calibrated(calibrated),
        .start(start), .write(write), .addr({drive,offset}),
        .data(drive ? data1 : data0), .ds(drive ? ds1 : ds0),
        .busy(busy), .done(done), .result(fetch_data),
        .ps_addr(ps_addr), .ps_data(ps_data), .ps_ds(ps_ds),
        .rd(rd), .we(we), .ready(ready), .q(q)
    );
endmodule
