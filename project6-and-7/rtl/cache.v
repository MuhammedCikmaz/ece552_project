`default_nettype none

module cache (
    // Global clock.
    input  wire        i_clk,
    // Synchronous active-high reset.
    input  wire        i_rst,
    // External memory interface. See hart interface for details. This
    // interface is nearly identical to the phase 5 memory interface, with the
    // exception that the byte mask (`o_mem_mask`) has been removed. This is
    // no longer needed as the cache will only access the memory at word
    // granularity, and implement masking internally.
    input  wire        i_mem_ready,
    output wire [31:0] o_mem_addr,
    output wire        o_mem_ren,
    output wire        o_mem_wen,
    output wire [31:0] o_mem_wdata,
    input  wire [31:0] i_mem_rdata,
    input  wire        i_mem_valid,
    // Interface to CPU hart. This is nearly identical to the phase 5 hart memory
    // interface, but includes a stall signal (`o_busy`), and the input/output
    // polarities are swapped for obvious reasons.
    //
    // The CPU should use this as a stall signal for both instruction fetch
    // (IF) and memory (MEM) stages, from the instruction or data cache
    // respectively. If a memory request is made (`i_req_ren` for instruction
    // cache, or either `i_req_ren` or `i_req_wen` for data cache), this
    // should be asserted *combinationally* if the request results in a cache
    // miss.
    //
    // In case of a cache miss, the CPU must stall the respective pipeline
    // stage and deassert ren/wen on subsequent cycles, until the cache
    // deasserts `o_busy` to indicate it has serviced the cache miss. However,
    // the CPU must keep the other request lines constant. For example, the
    // CPU should not change the request address while stalling.
    output wire        o_busy,
    // 32-bit read/write address to access from the cache. This should be
    // 32-bit aligned (i.e. the two LSBs should be zero). See `i_req_mask` for
    // how to perform half-word and byte accesses to unaligned addresses.
    input  wire [31:0] i_req_addr,
    // When asserted, the cache should perform a read at the aligned address
    // specified by `i_req_addr` and return the 32-bit word at that address,
    // either immediately (i.e. combinationally) on a cache hit, or
    // synchronously on a cache miss. It is illegal to assert this and
    // `i_dmem_wen` on the same cycle.
    input  wire        i_req_ren,
    // When asserted, the cache should perform a write at the aligned address
    // specified by `i_req_addr` with the 32-bit word provided in
    // `o_req_wdata` (specified by the mask). This is necessarily synchronous,
    // but may either happen on the next clock edge (on a cache hit) or after
    // multiple cycles of latency (cache miss). As the cache is write-through
    // and write-allocate, writes must be applied to both the cache and
    // underlying memory.
    // It is illegal to assert this and `i_dmem_ren` on the same cycle.
    input  wire        i_req_wen,
    // The memory interface expects word (32 bit) aligned addresses. However,
    // the processor supports byte and half-word loads and stores at unaligned and
    // 16-bit aligned addresses, respectively. To support this, the access
    // mask specifies which bytes within the 32-bit word are actually read
    // from or written to memory.
    input  wire [ 3:0] i_req_mask,
    // The 32-bit word to write to memory, if the request is a write
    // (i_req_wen is asserted). Only the bytes corresponding to set bits in
    // the mask should be written into the cache (and to backing memory).
    input  wire [31:0] i_req_wdata,
    // THe 32-bit data word read from memory on a read request.
    output wire [31:0] o_res_rdata
);
    // These parameters are equivalent to those provided in the project
    // 6 specification. Feel free to use them, but hardcoding these numbers
    // rather than using the localparams is also permitted, as long as the
    // same values are used (and consistent with the project specification).
    //
    // 32 sets * 2 ways per set * 16 bytes per way = 1K cache
    localparam O = 4;            // 4 bit offset => 16 byte cache line
    localparam S = 5;            // 5 bit set index => 32 sets
    // ** and / are course-rules-banned (real hardware power/divide
    // operators synthesize poorly); O and S are fixed per the note above,
    // so these are equivalent shift-based constant expressions, not a
    // behavior change.
    localparam DEPTH = 1 << S;   // 32 sets
    localparam W = 2;            // 2 way set associative, NMRU
    localparam T = 32 - O - S;   // 23 bit tag
    localparam D = (1 << O) >> 2; // 16 bytes per line / 4 bytes per word = 4 words per line

    // The following memory arrays model the cache structure. As this is
    // an internal implementation detail, you are *free* to modify these
    // arrays as you please.

    // Backing memory, modeled as two separate ways.
    reg [   31:0] datas0 [DEPTH - 1:0][D - 1:0];
    reg [   31:0] datas1 [DEPTH - 1:0][D - 1:0];
    reg [T - 1:0] tags0  [DEPTH - 1:0];
    reg [T - 1:0] tags1  [DEPTH - 1:0];
    reg [1:0] valid [DEPTH - 1:0];
    reg       lru   [DEPTH - 1:0];

    // Fill in your implementation here.



    localparam IDLE = 2'b00; // waiting for a request we answer hits here
    localparam FILL = 2'b01; // bringing the missing line in from memory every cycle
    localparam UPDATE_CACHE = 2'b10; // writing the store data into the cache
    localparam WRITE_MEMORY = 2'b11; // sending the store data to memory

    // FSM registers
    // saved when we leave IDLE, since ren/wen drop after the first cycle and
    // victim can change while the line is being filled
    reg [1:0] state;
    reg [0:0] selected_way;
    reg [0:0] pending_write;
    reg [2:0] issued;
    reg [1:0] received;

    // address split
    wire [T - 1:0] tag = i_req_addr[31:9];
    wire [S - 1:0] set = i_req_addr[8:4];
    wire [1:0] word = i_req_addr[3:2];

    // 2 way set associative cache
    // a way hits when its line is valid and holds the same tag
    wire hit0 = valid[set][0] & (tags0[set] == tag);
    wire hit1 = valid[set][1] & (tags1[set] == tag);
    wire hit = hit0 | hit1;
    wire hit_way = hit1; 

    wire victim = ~valid[set][0] ? 1'b0 :
                  ~valid[set][1] ? 1'b1 :
                  ~lru[set];

    // chose the way
    // in IDLE we use the way that hit, after that the way we saved
    wire way = (state == IDLE) ? hit_way : selected_way;
    wire [31:0] cached_word = way ? datas1[set][word] : datas0[set][word];

    // byte-masked write data
    wire [31:0] merged = {
        i_req_mask[3] ? i_req_wdata[31:24] : cached_word[31:24],
        i_req_mask[2] ? i_req_wdata[23:16] : cached_word[23:16],
        i_req_mask[1] ? i_req_wdata[15: 8] : cached_word[15: 8],
        i_req_mask[0] ? i_req_wdata[ 7: 0] : cached_word[ 7: 0]
    };


    // control conditions
    wire in_idle = (state == IDLE);
    wire req = i_req_ren | i_req_wen; // any request this cycle
    wire miss = in_idle & req & ~hit; // reads and writes both fill first (write-allocate)
    wire read_hit = in_idle & i_req_ren & hit;
    wire write_hit_now = in_idle & i_req_wen & hit & i_mem_ready;
    wire write_hit_wait = in_idle & i_req_wen & hit & ~i_mem_ready;
    wire fill_read = (state == FILL) & i_mem_ready & (issued < 4);
    wire fill_word = (state == FILL) & i_mem_valid;
    wire fill_complete = fill_word & (received == 3);
    wire mem_write = write_hit_now | ((state == WRITE_MEMORY) & i_mem_ready);

    // outputs
    assign o_mem_ren = fill_read;
    assign o_mem_wen = mem_write;
    assign o_mem_addr = (state == FILL) ? {tag, set, issued[1:0], 2'b00} : {i_req_addr[31:2], 2'b00};
    assign o_mem_wdata = merged;
    // on a hit the data is ready right away. the CPU ignores it while we are busy
    assign o_res_rdata = cached_word;
    // stall in the same cycle as a miss or a write that has to wait, then stay
    // busy until the FSM is back in IDLE
    assign o_busy = ~in_idle | miss | write_hit_wait;

    // valid bits and replacement bits
    genvar g;
    generate
    for (g = 0; g < DEPTH; g = g + 1) begin : set_state
        always @(posedge i_clk) begin
            if (i_rst) begin
                // empty cache after reset
                valid[g] <= 2'b00;
                lru[g] <= 1'b0;
            end else begin
                // only the set this request maps to changes
                if (set == g) begin
                    if (fill_complete) begin
                        // the new line is ready
                        // mark it valid and most recently used
                        valid[g][selected_way] <= 1'b1;
                        lru[g] <= selected_way;
                    end else if (read_hit | write_hit_now) begin
                        lru[g] <= hit_way;
                    end else if (state == UPDATE_CACHE) begin
                        lru[g] <= selected_way;
                    end
                end
            end
        end
    end
    endgenerate

    // FSM
    always @(posedge i_clk) begin
        if (i_rst) begin
            state <= IDLE;
            selected_way <= 1'b0;
            pending_write <= 1'b0;
            issued <= 3'd0;
            received <= 2'd0;
        end else begin
            case (state)
                IDLE: begin
                    if (miss) begin
                        selected_way <= victim;
                        pending_write <= i_req_wen;
                        issued <= 3'd0;
                        received <= 2'd0;
                        state <= FILL;
                    end else if (write_hit_now) begin
                        if (hit_way)
                            datas1[set][word] <= merged;
                        else
                            datas0[set][word] <= merged;
                    end else if (write_hit_wait) begin
                        selected_way <= hit_way;
                        state <= UPDATE_CACHE;
                    end
                    // a read hit needs nothing here, the data is already on o_res_rdata
                end
                FILL: begin
                    if (fill_read)
                        issued <= issued + 3'd1;
                    if (fill_word) begin
                        if (selected_way)
                            datas1[set][received] <= i_mem_rdata;
                        else
                            datas0[set][received] <= i_mem_rdata;
                        received <= received + 2'd1;
                    end
                    if (fill_complete) begin
                        if (selected_way)
                            tags1[set] <= tag;
                        else
                            tags0[set] <= tag;
                        state <= pending_write ? UPDATE_CACHE : IDLE;
                    end
                end
                UPDATE_CACHE: begin
                    if (selected_way)
                        datas1[set][word] <= merged;
                    else
                        datas0[set][word] <= merged;
                    state <= WRITE_MEMORY;
                end
                WRITE_MEMORY: begin
                    if (i_mem_ready)
                        state <= IDLE;
                end
                default: state <= IDLE;
            endcase
        end
    end
endmodule

`default_nettype wire
