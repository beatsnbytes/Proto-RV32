// riscv_cpu.sv
// The top level module that connects fetch&decode with execute

//TODO perform a general code refactoring. bundle logic together per stage pipeline registers and reorder module instationation, seq and comb blocks where needed
import riscv_cache_pkg::*;

module riscv_cpu #(
   parameter string IMEM_HEX_FILE = "UNSET.hex"
 )(
    input logic clk,
    input logic rst,
     //CPU-to-Cache connection
     output logic cpu_req_write, // Read = 0, Write = 1
     output logic cpu_req_flush,
     output logic [2:0] flush_mode, // TODO just 2 modes 010 and 011 but keeping all 3 bits for possible future corrections
     output logic cpu_req_valid, 
     input logic cpu_req_ready,
     output logic [31 : 0] cpu_addr,
     output logic [31 : 0] cpu_wdata,
     output logic [3:0] cpu_wmask,
     input logic [31 : 0] cpu_resp_data,
     input logic cpu_resp_valid,
     output logic cpu_resp_ready,
     // FPGA Outputs tha leave SoC level //
     output logic [31:0] cpu_wb_pc,
    // Dcache state inputs for monitoring
    input cache_state_t dcache_current_state,
    input cache_state_t dcache_next_state,
    input logic main_mem_stall
);

    logic [4:0] rs1_addr, rs2_addr, rd_addr;
    logic [31:0] imm;
    logic [4:0] exec_op;
    logic reg_wr_en;
    logic [31:0] instr;
    logic use_imm;
    logic branch_taken;
    logic [2:0] func3;
    logic is_branch;

    logic memory_read, memory_write, memory_to_reg;
    logic [31:0] dmem [255:0]; // 1KB data memory
    logic [31:0] memory_load_data; // Data read from memory
    logic [31:0] wb_data; // writeback data - ALU or memory
    logic [31:0] memory_wr_data;

    // Signals for the EX pipeline register
    logic [4:0] ex_rs1_addr, ex_rs2_addr;
    logic [4:0] ex_rd_addr;
    logic [31:0] ex_imm;
    logic [4:0] ex_exec_op;
    logic ex_reg_wr_en;
    logic ex_use_imm;
    logic ex_memory_read;
    logic ex_memory_write;
    logic ex_memory_to_reg;
    logic ex_is_branch;
    logic [2:0] ex_func3;
    logic [31:0] ex_pc;
    logic [31:0] if_pc;
    logic [31:0] target_pc;
    logic zero;
    logic [31:0] exec_result;
    logic ex_is_jal, ex_is_jalr;
    logic fwd_mem_rs1, fwd_mem_rs2;
    logic [1:0] fwd_to_rs1, fwd_to_rs2;

    logic [31:0] mem_exec_result;
    logic mem_memory_to_reg;
    logic [4:0] mem_rd_addr;
    logic mem_reg_wr_en;
    logic mem_memory_write; 
    logic [31:0] mem_memory_wr_data;

    logic muldiv_busy;
    logic mul_done;

    logic real_start;
    logic load_use_hzrd_bubble;

    // FETCH related
    logic [31:0] if_instr;

    // Branch Predictor related
        // IF
    logic prediction_taken;
    logic [31:0] prediction_pc;
    logic [31:0] resolution_pc;
    logic [31:0] prediction_target;
        // ID
    logic early_jal_jump;
    logic [31:0] jal_target;
    logic jal_jump_flush;

        // EX
    logic taken_misprediction, target_misprediction;
    logic [31:0] id_prediction_target, ex_prediction_target;
    logic ex_prediction_taken;
    logic misprediction;
    logic [31:0] actual_target;
    logic ex_valid_instr;

    // ID Pipeline registers
    logic [31:0] id_pc;
    logic [31:0] id_instr;

    // Branch related
    logic condition_needs_zero, condition_not_needs_zero;

    // JAL/JALR related
    logic is_jal, is_jalr;

    // CSR related
    logic [31:0] csr_wr_data;
    logic [31:0] csr_rd_data;
    logic [31:0] mem_csr_wr_data;
    logic csr_rd_en;
    logic [1:0] csr_op, ex_csr_op;
    logic csr_rw;
    logic ex_csr_rw;
    logic csr_wr_en;
    logic ex_csr_wr_en;
    logic mem_csr_wr_en;
    logic [11:0] csr_addr;  // The whole 12 bits come from the decoder
    logic [11:0] ex_csr_addr; // I hold only 4 bits at the rest of the pipeline
    logic [11:0] mem_csr_addr;
    logic is_csr, ex_is_csr;
    logic id_valid_instr;

    // ID pipeline registers & signals
    logic id_prediction_taken;

    //MEM pipeline registers & signals
    logic [31:0] mem_data;
    logic mem_stall;
    logic cache_operation_done;
    logic mem_memory_read;
    logic mem_is_jal, mem_is_jalr;
    logic [2:0] mem_func3;
    logic is_store_word, is_store_half_word, is_store_byte;
    logic is_load_word, is_load_half_word, is_load_byte, is_load_signed;
    logic [3:0] write_mask;
    logic [31:0] sized_load_data;
    logic [4:0] mem_exec_op;
    logic is_flush, ex_is_flush, mem_is_flush; // TODO maybe adopt this style on declaring all together rather than stage-by-stage
    logic mem_valid_instr;  

    // WB pipeline registers
    logic [31:0] wb_exec_result;
    logic wb_memory_to_reg;  
    logic [4:0] wb_rd_addr;
    logic wb_reg_wr_en; 
    logic [31:0] wb_csr_wr_data;
    logic wb_csr_wr_en;
    logic [11:0] wb_csr_addr;  
    logic wb_memory_write; 
    logic [31:0] wb_memory_wr_data;
    logic fwd_wb_rs1, fwd_wb_rs2;
    logic [31:0] wb_memory_load_data;
    logic [31:0] mem_pc, wb_pc;
    logic wb_is_jal, wb_is_jalr;
    logic [31:0] wb_return_address_data;
    logic [31:0] last_wb_pc;
    logic is_retired_inst_valid;
    logic wb_valid_instr;

    // NEXT PC COMPUTATION
    always_ff @(posedge clk) begin
        if (rst) begin
            if_pc <= 32'd0;    
        end else if ( muldiv_busy || load_use_hzrd_bubble || mem_stall) begin // mem_stall wins everywhere. In the case of branch_taken alongside with mem_stall the latter will
                                                                              // win and the pc will "erroneously" show the wrong PC for the mem_stall duration. 
                                                                              // When it finalizes branch_taken will take over and put the jump pc here.
            // FREEZE - hold current value - no assignment needed   
        end else if (misprediction) begin  // Misprediction should hav the highest priority to assert instruction flow integrity 
            if_pc <= actual_target; 
        end else if (early_jal_jump) begin
            if_pc <= jal_target;
        end else if (prediction_taken) begin
            if_pc <= prediction_target;
        end else begin
            if_pc <= if_pc + 32'd4;
        end
    end


    riscv_fetch #(
        .IMEM_HEX_FILE(IMEM_HEX_FILE)
    ) riscv_fetch_inst (
        .pc(if_pc),
        .instr(if_instr)
    );


    riscv_branch_predictor #(
        .BHT_SIZE(64), // Can be sized to desire
        .BTB_SIZE(64) // BTB and BHT size can be different
    ) riscv_branch_predictor_inst (
        .clk(clk),
        .rst(rst),
        .pc(if_pc),
        .update_pc(ex_pc),
        .is_branch(ex_is_branch),
        .resolution_target(target_pc),
        .resolution_taken(branch_taken),
        .prediction_target(prediction_target),
        .prediction_taken(prediction_taken)
    );


    logic event_mem_stall, event_muldiv_busy, event_load_use_hzrd_bubble, event_branch_misprediction;
    logic event_mem_stall_raw, event_muldiv_busy_raw, event_load_use_hzrd_bubble_raw;
    always_comb begin : event_monitoring_block  
        // Prioritized stall events, mutually-exclusive
        event_mem_stall = mem_valid_instr && mem_stall; 
        event_muldiv_busy = muldiv_busy && ex_valid_instr && !event_mem_stall;
        event_load_use_hzrd_bubble = load_use_hzrd_bubble && ex_valid_instr && id_valid_instr && !event_mem_stall && !event_muldiv_busy;
        event_branch_misprediction = misprediction && ex_valid_instr && !event_mem_stall && !event_muldiv_busy && !event_load_use_hzrd_bubble;
        
        // Raw, non-mutually-exclusive-events for further analysis
        event_mem_stall_raw = event_mem_stall; 
        event_muldiv_busy_raw = muldiv_busy && ex_valid_instr;
        event_load_use_hzrd_bubble_raw = load_use_hzrd_bubble && ex_valid_instr && id_valid_instr;
    end

    // Event counter block TODO Feed to the CSR registers to read accordingly from SW
    localparam int STALL_CNT_WIDTH = 32;
    logic [STALL_CNT_WIDTH-1 : 0] mem_stall_cc_counter, muldiv_busy_cc_counter, load_use_hzrd_cc_bubble_counter, branch_misprediction_cc_counter;
    always_ff @(posedge clk) begin : stall_monitoring_logic
        if (rst) begin
            mem_stall_cc_counter <= '0;
            muldiv_busy_cc_counter <= '0;
            load_use_hzrd_cc_bubble_counter <= '0;
            branch_misprediction_cc_counter <= '0;
        end else begin
            if (event_mem_stall) begin
                mem_stall_cc_counter <= mem_stall_cc_counter + 1; 
            end else if (event_muldiv_busy) begin
                muldiv_busy_cc_counter <= muldiv_busy_cc_counter + 1;
            end else if (event_branch_misprediction) begin
                branch_misprediction_cc_counter <= branch_misprediction_cc_counter + 2;                 
            end else if (event_load_use_hzrd_bubble) begin
                load_use_hzrd_cc_bubble_counter <= load_use_hzrd_cc_bubble_counter + 1; 
            end
        end
    end


    always_ff @(posedge clk) begin
        if(rst) begin // Removed branch_taken from here because it was causing JAL/R instructions while stall to be lost in the pipeline (they werent stalling)
            id_pc <= '0;
            id_instr <= '0;
            id_prediction_taken <= '0;
            id_prediction_target <= '0;
            id_valid_instr <= 1'b0;
        end else if (muldiv_busy || mem_stall) begin
            // FREEZE - hold current values - no assignment needed here 
        end else if (misprediction) begin 
            // TODO branch taken to be replaced by flush signal. could that be misprediction?
            id_pc <= '0;
            id_instr <= '0; //TODO replace with RISC-V NOP (addi x0, x0, 0) 0x13
            id_prediction_taken <= '0;
            id_prediction_target <= '0;
            id_valid_instr <= 1'b0;
        end else if (load_use_hzrd_bubble) begin
            // FREEZE - hold current values - no assignment needed here
        end else if (jal_jump_flush) begin 
            // TODO branch taken to be replaced by flush signal. could that be misprediction?
            id_pc <= '0;
            id_instr <= '0;
            id_prediction_taken <= '0;
            id_prediction_target <= '0;
            id_valid_instr <= 1'b0;
        end else begin
            id_pc <= if_pc;
            id_instr <= if_instr;
            id_prediction_taken <= prediction_taken;
            id_prediction_target <= prediction_target;
            id_valid_instr <= 1'b1;
        end
    end
   
    always_comb begin: early_prediction_jal_logic
        early_jal_jump = is_jal && !id_prediction_taken;
        jal_jump_flush = early_jal_jump && !id_prediction_taken;
        jal_target = id_pc + imm;
    end
    
    riscv_decode riscv_decode_inst(
        .instr(id_instr),
        .rs1_addr(rs1_addr),
        .rs2_addr(rs2_addr),
        .rd_addr(rd_addr),
        .imm(imm),
        .exec_op(exec_op),
        .reg_wr_en(reg_wr_en),
        .use_imm(use_imm),
        .is_branch(is_branch),
        .func3(func3),
        .memory_read(memory_read),
        .memory_write(memory_write),
        .memory_to_reg(memory_to_reg),
        .is_flush(is_flush),
        .is_jal(is_jal), // Signal that selects to writeback/forward PC+4 
        .is_jalr(is_jalr), // Signal that selects to writeback/forward PC+4 
        .csr_addr(csr_addr), // To csr regfile 
        .is_csr(is_csr),
        .csr_wr_en(csr_wr_en), // To csr regfile directly
        .csr_op(csr_op)
    );



    always_ff @(posedge clk) begin
        if(rst) begin // TODO removed branch_taken from here because it was causing JAL/R instructions while stall to be lost in the pipeline (they werent stalling)
            ex_rs1_addr <= 5'b0;
            ex_rs2_addr <= 5'b0;
            ex_rd_addr <= 5'b0;
            ex_imm <= 32'b0;
            ex_exec_op <= 5'b0;
            ex_reg_wr_en <= 1'b0;
            ex_use_imm <= 1'b0;
            ex_memory_read <= 1'b0;
            ex_memory_write  <= 1'b0;
            ex_memory_to_reg <= 1'b0;
            ex_is_branch <= 1'b0;
            ex_func3 <= 3'b0;
            ex_csr_addr <= 12'b0;
            ex_is_csr <= 1'b0;
            ex_csr_wr_en <= 1'b0;
            ex_csr_op <= 2'b0;
            ex_pc <= 32'b0;
            ex_is_jal <= 1'b0;
            ex_is_jalr <= 1'b0;
            ex_is_flush <= 1'b0;
            ex_prediction_taken <= '0;
            ex_prediction_target <= '0;
            ex_valid_instr <= 1'b0;
        end else if (mem_stall || muldiv_busy) begin
            // FREEZE - hold current values - no assignment needed here 
        end else if (load_use_hzrd_bubble || misprediction) begin //TODO remove branch_taken // load_use_hazard has to insert a bubble but has to have lower priority than mem_stall so we have to duplicate the zero branches.
        // TODO probably branch_taken should be replaced by flush now. Now brach_taken doesnt mean flush because the speculative prediction can be right
            ex_rs1_addr <= 5'b0;
            ex_rs2_addr <= 5'b0;
            ex_rd_addr <= 5'b0;
            ex_imm <= 32'b0;
            ex_exec_op <= 5'b0;
            ex_reg_wr_en <= 1'b0;
            ex_use_imm <= 1'b0;
            ex_memory_read <= 1'b0;
            ex_memory_write  <= 1'b0;
            ex_memory_to_reg <= 1'b0;
            ex_is_branch <= 1'b0;
            ex_func3 <= 3'b0; 
            ex_csr_addr <= 12'b0;
            ex_is_csr <= 1'b0;
            ex_csr_wr_en <= 1'b0;
            ex_csr_op <= 2'b0;
            ex_pc <= 32'b0;
            ex_is_jal <= 1'b0;
            ex_is_jalr <= 1'b0;
            ex_is_flush <= 1'b0;
            ex_prediction_taken <= '0;
            ex_prediction_target <= '0;    
            ex_valid_instr <= 1'b0;        
        end else begin
            ex_rs1_addr <= rs1_addr;
            ex_rs2_addr <= rs2_addr;
            ex_rd_addr <= rd_addr;
            ex_imm <= imm;
            ex_exec_op <= exec_op;
            ex_reg_wr_en <= reg_wr_en;
            ex_use_imm <= use_imm;
            ex_memory_read <= memory_read;
            ex_memory_write  <= memory_write;
            ex_memory_to_reg <= memory_to_reg;
            ex_is_branch <= is_branch;
            ex_func3 <= func3;
            ex_pc <= id_pc;
            ex_csr_addr <= csr_addr; // 4 bits enough for 16 CSR registers
            ex_is_csr <= is_csr;
            ex_csr_wr_en <= csr_wr_en;
            ex_csr_op <= csr_op;
            ex_is_jal <= is_jal;
            ex_is_jalr <= is_jalr;
            ex_is_flush <= is_flush;
            ex_prediction_taken <= id_prediction_taken;
            ex_prediction_target <= id_prediction_target;    
            ex_valid_instr <= id_valid_instr;        
        end
    end

    always_comb begin: branch_resolution_logic
        target_pc = ex_is_jalr ? (exec_result & ~(32'b1)) : (ex_pc + ex_imm); // Select between (ex_pc + ex_imm) and (rs1 + imm) & ~1 coming from the ALU in the case of JALR
        condition_needs_zero = ((ex_func3==3'b000) || (ex_func3==3'b101) || (ex_func3==3'b111));
        condition_not_needs_zero = ((ex_func3==3'b001) || (ex_func3==3'b100) || (ex_func3==3'b110));
        branch_taken = ex_is_jal || ex_is_jalr || (ex_is_branch && ((condition_needs_zero && zero) || (condition_not_needs_zero && !zero)));

        // Compare with speculative results and assert misprediction
        taken_misprediction = (ex_prediction_taken != branch_taken); //Dont care about the branch predictor taken/not taken when there is a jump instruction 
        target_misprediction = ex_prediction_target != target_pc;
        misprediction =  taken_misprediction || (ex_prediction_taken && branch_taken && target_misprediction); // When both prediction and actual not taken we should not assert misprediction irregardless of target matching.
        actual_target = branch_taken ? target_pc : ex_pc + 32'd4;
    end


    // Theoretically it will persist only for 1cc since when the NOPped ex register will flood EX stage then ex_memory_read=0 and load_bubble=0
    assign load_use_hzrd_bubble = (ex_memory_read) && ((ex_rd_addr == rs1_addr) && (ex_rd_addr != 5'd0) || (ex_rd_addr == rs2_addr) && (ex_rd_addr != 5'd0)); // Insert an 1cc bubble if current instruction in execute is LOAD and the next instruction is dependent.

    riscv_execute riscv_execute_inst (
        .clk(clk),
        .rst(rst),
        .rs1_addr(ex_rs1_addr),
        .rs2_addr(ex_rs2_addr),
        .pc(ex_pc),
        .use_imm(ex_use_imm),
        .exec_op(ex_exec_op),
        .imm(ex_imm),
        .mem_fwd_data(mem_exec_result), // The data forwarded by the mem stage (i.e ALU result)
        .wb_fwd_data(wb_data), // The data forwarded by the wb stage (i.e memory load results)  memory_load_data // TODO if this fixes it then this port is reduntant
        .wb_data(wb_data), // The data muxed in the WB stage (either the exec stage result or the memory load result)
        .fwd_to_rs1(fwd_to_rs1),
        .fwd_to_rs2(fwd_to_rs2),
        .wb_rd_addr(wb_rd_addr), 
        .wb_reg_wr_en(wb_reg_wr_en), 
        .exec_result(exec_result),
        .zero(zero),
        .memory_wr_data(memory_wr_data),
        .muldiv_busy(muldiv_busy),
        .csr_addr(ex_csr_addr),
        .is_csr(ex_is_csr),
        .csr_wr_en(ex_csr_wr_en),
        .csr_op(ex_csr_op),
        .is_retired_inst_valid(is_retired_inst_valid)
    );


    // EX/MEM pipeline register
    always_ff @(posedge clk) begin
        if (rst) begin
            mem_exec_result <= 32'b0;
            mem_exec_op <= 5'b0;
            mem_memory_to_reg <= 1'b0;  
            mem_rd_addr <= 5'b0;
            mem_reg_wr_en <= 1'b0; 
            mem_memory_read <= '0;
            mem_memory_write <= '0; 
            mem_memory_wr_data <= '0;
            mem_pc <= 32'b0;
            mem_is_jal <= 1'b0;
            mem_is_jalr <= 1'b0;
            mem_func3 <= 3'b0;
            mem_is_flush <= 1'b0;
            mem_valid_instr <= 1'b0;        
        end else if (mem_stall) begin
            // FREEZE - hold current values - no assignmenwb_memory_load_datat needed here
        end else if (muldiv_busy) begin
            mem_exec_result <= 32'b0;
            mem_exec_op <= 5'b0;
            mem_memory_to_reg <= 1'b0;  
            mem_rd_addr <= 5'b0;
            mem_reg_wr_en <= 1'b0; 
            mem_memory_read <= '0;
            mem_memory_write <= '0; 
            mem_memory_wr_data <= '0;
            mem_pc <= 32'b0;
            mem_is_jal <= 1'b0;
            mem_is_jalr <= 1'b0;
            mem_func3 <= 3'b0;
            mem_is_flush <= 1'b0;
            mem_valid_instr <= 1'b0;
        end else begin
            mem_exec_result <= exec_result;
            mem_exec_op <= ex_exec_op;
            mem_memory_to_reg <= ex_memory_to_reg;
            mem_rd_addr <= ex_rd_addr;
            mem_reg_wr_en <= ex_reg_wr_en;
            mem_memory_write <= ex_memory_write; 
            mem_memory_read <= ex_memory_read; 
            mem_memory_wr_data <= memory_wr_data;
            mem_pc <= ex_pc;
            mem_is_jal <= ex_is_jal;
            mem_is_jalr <= ex_is_jalr;
            mem_func3 <= ex_func3;
            mem_is_flush <= ex_is_flush;
            mem_valid_instr <= ex_valid_instr;
        end
    end


    localparam int DCACHE_COUNTER_WIDTH = 32;
    logic event_dcache_access, event_dcache_read_hit, event_dcache_write_hit;
    logic event_dcache_read_access, event_dcache_write_access, event_dcache_flush_access;
    logic event_dcache_read_miss, event_dcache_write_miss, event_dcache_read_conflict_miss, event_dcache_write_conflict_miss;
    always_comb begin : cache_monitoring_logic
        event_dcache_access = cpu_req_valid && cpu_req_ready && mem_valid_instr; /// Can be deduced by the valid handshake signal. This is the number of times the CPU has requested a cache access (read/write/flush)
        event_dcache_read_access = event_dcache_access && mem_memory_read;
        event_dcache_write_access = event_dcache_access && mem_memory_write;
        event_dcache_flush_access = event_dcache_access && mem_is_flush;
        event_dcache_read_hit = (dcache_current_state == DCACHE_IDLE) && (dcache_next_state == CPU_RESPOND) && mem_valid_instr && mem_memory_read; // Can be deduced by the valid handshake signal. This is the number of times the CPU has requested a cache access (read/write/flush)
        event_dcache_write_hit = (dcache_current_state == DCACHE_IDLE) && (dcache_next_state == WRITE) && mem_valid_instr && mem_memory_write; // Can be deduced by the valid handshake signal. This is the number of times the CPU has requested a cache access (read/write/flush)
        event_dcache_read_miss = (dcache_current_state == DCACHE_IDLE) && ((dcache_next_state == M_SEND_LOAD_REQ) || (dcache_next_state == EVICT_LINE)) && mem_valid_instr && mem_memory_read; 
        event_dcache_write_miss = (dcache_current_state == DCACHE_IDLE) && ((dcache_next_state == M_SEND_LOAD_REQ) || (dcache_next_state == EVICT_LINE)) && mem_valid_instr && mem_memory_write; 
        event_dcache_read_conflict_miss = (dcache_current_state == DCACHE_IDLE) && (dcache_next_state == EVICT_LINE) && mem_valid_instr && mem_memory_read;
        event_dcache_write_conflict_miss = (dcache_current_state == DCACHE_IDLE) && (dcache_next_state == EVICT_LINE) && mem_valid_instr && mem_memory_write;
    end
    //TODO Why do I have a handshake when the mem instruction is not valid? Can this be legal?

    logic [DCACHE_COUNTER_WIDTH-1:0] dcache_access_counter, dcache_read_hit_counter, dcache_write_hit_counter;
    logic [DCACHE_COUNTER_WIDTH-1:0] dcache_read_access_counter, dcache_write_access_counter, dcache_flush_access_counter;
    logic [DCACHE_COUNTER_WIDTH-1:0] main_mem_stall_counter;
    logic [DCACHE_COUNTER_WIDTH-1:0] dcache_read_miss_counter, dcache_write_miss_counter, dcache_read_conflict_miss_counter, dcache_write_conflict_miss_counter;
    always_ff @(posedge clk) begin : dcache_event_counter_logic //TODO to be replaced by the respective csr register readout. This is just for debug purposes
        if (rst) begin
            dcache_access_counter <= '0;
            dcache_read_hit_counter <= '0;
            dcache_write_hit_counter <= '0;
            dcache_read_access_counter <= '0;
            dcache_write_access_counter <= '0;
            dcache_flush_access_counter <= '0;
            main_mem_stall_counter <= '0;
            dcache_read_miss_counter <= '0;
            dcache_write_miss_counter <= '0;
            dcache_read_conflict_miss_counter <= '0;
            dcache_write_conflict_miss_counter <= '0;
        end else begin
            dcache_access_counter <= event_dcache_access ? (dcache_access_counter + 1) : dcache_access_counter;
            dcache_read_hit_counter <= event_dcache_read_hit ? (dcache_read_hit_counter + 1) : dcache_read_hit_counter;
            dcache_write_hit_counter <= event_dcache_write_hit ? (dcache_write_hit_counter + 1) : dcache_write_hit_counter;
            dcache_read_access_counter <= event_dcache_read_access ? (dcache_read_access_counter + 1) : dcache_read_access_counter;
            dcache_write_access_counter <= event_dcache_write_access ? (dcache_write_access_counter + 1) : dcache_write_access_counter;
            dcache_flush_access_counter <= event_dcache_flush_access ? (dcache_flush_access_counter + 1) : dcache_flush_access_counter;
            main_mem_stall_counter <= main_mem_stall ? (main_mem_stall_counter + 1) : main_mem_stall_counter;
            dcache_read_miss_counter <= event_dcache_read_miss ? (dcache_read_miss_counter + 1) : dcache_read_miss_counter;
            dcache_write_miss_counter <= event_dcache_write_miss ? (dcache_write_miss_counter + 1) : dcache_write_miss_counter;
            dcache_read_conflict_miss_counter <= event_dcache_read_conflict_miss ? (dcache_read_conflict_miss_counter + 1) : dcache_read_conflict_miss_counter;
            dcache_write_conflict_miss_counter <= event_dcache_write_conflict_miss ? (dcache_write_conflict_miss_counter + 1) : dcache_write_conflict_miss_counter;
        end
    end

    assign fwd_mem_rs1 = ( (mem_reg_wr_en && !mem_memory_to_reg) && (ex_rs1_addr == mem_rd_addr) 
                    && (mem_rd_addr != 5'b0)) ? 1'b1 : 1'b0;
    assign fwd_mem_rs2 = ( (mem_reg_wr_en && !mem_memory_to_reg) && (ex_rs2_addr == mem_rd_addr) 
                    && (mem_rd_addr != 5'b0)) ? 1'b1 : 1'b0;


    // Following FSM model that takes care of the memory access (currently cache), design stall and the respective data transfers.
    typedef enum logic[1:0] {
        MEM_IDLE = 2'b00,
        MEM_SEND_REQUEST = 2'b01,
        MEM_WAIT_RESPONSE = 2'b10
    } state_t;

    state_t current_state, next_state;

    // State transition
    always_ff @(posedge clk) begin
        if (rst) begin
            current_state <= MEM_IDLE;
        end else begin
            current_state <= next_state;
        end
    end

    // Next state logic
    always_comb begin
        case(current_state)
            MEM_IDLE: next_state = (mem_memory_read || mem_memory_write || mem_is_flush) ? MEM_SEND_REQUEST : MEM_IDLE;
            MEM_SEND_REQUEST: next_state = cpu_req_ready ? MEM_WAIT_RESPONSE : MEM_SEND_REQUEST;
            MEM_WAIT_RESPONSE: next_state = cpu_resp_valid ? MEM_IDLE : MEM_WAIT_RESPONSE;
            default: next_state = MEM_IDLE;
        endcase
    end

logic mem_is_store_to_exclude_d, mem_load_use_hzrd_bubble_d;

logic busy;
    // Output logic
    always_comb begin
        cpu_req_valid = 1'b0;
        cpu_req_write = 1'b0;
        cpu_addr = 32'b0;
        cpu_wdata = 32'b0;
        cpu_wmask = 4'b0;
        cpu_resp_ready = 1'b0;
        cpu_req_flush = 1'b0;
        flush_mode = 3'b0;
        case(current_state)
            MEM_SEND_REQUEST: begin
                cpu_req_valid = 1'b1;
                cpu_req_write = mem_memory_write;                
                cpu_addr = mem_exec_result; // In the case of a memory instruction the computed adress comes from the output of the ALU
                cpu_wdata = mem_memory_wr_data; //TODO this should receive the wb_data in case we exclude the store from the load_use hazard bubble. This is because the ALU result is not the correct data to write in case of a store instruction that is dependent on a previous load instruction. The correct data to write is the one that comes from the WB stage (i.e the memory load result).
                cpu_wmask = write_mask;
                cpu_req_flush = mem_is_flush;
                flush_mode = mem_func3; // 010 = single address, 011 = entire cache
            end
            MEM_WAIT_RESPONSE: begin
                cpu_resp_ready = 1'b1;
            end 
            default:;
        endcase
    end
    // End of cache-related FSM model


    always_comb begin:handle_sub_word_stores
        is_store_word = (mem_func3==3'b010);
        is_store_half_word = (mem_func3==3'b001);
        is_store_byte = (mem_func3==3'b000);
    
        case(mem_func3)
            3'b010: write_mask = 4'b1111; //SW
            3'b001: write_mask = mem_exec_result[1] ? 4'b1100 : 4'b0011; // SH (upper-half), SH (lower-half)
            3'b000: write_mask = 4'b0001 << mem_exec_result[1:0]; // SB (byte3, byte2, bye1, byte0)
            default: write_mask = 4'b0000; //Default to write nothing
        endcase

    end

    // The signals below assume that in the mem_stall case all MEM register signals stay frozen so there is no need to latch any signals mid stall
    always_comb begin : handle_sub_word_loads
        is_load_word = (mem_func3==3'b010); 
        is_load_half_word = (mem_func3[0] == 1'b1);
        is_load_byte = (mem_func3[0] == 1'b0) && !(mem_func3[1] == 1'b1); // Avoid matching the case of LW func3=010
        is_load_signed = (mem_func3[2] == 1'b0) && !(mem_func3[1] == 1'b1);
        sized_load_data = 32'b0;

        if (is_load_word) begin
            sized_load_data = cpu_resp_data;
        end else if (is_load_half_word) begin // LH
            if (mem_exec_result[1]==1'b0) begin // the lower half
                sized_load_data = is_load_signed ? { {16{cpu_resp_data[15]}}, cpu_resp_data[15:0] } : { 16'b0, cpu_resp_data[15:0] }; 
            end else begin // the upper half
                sized_load_data = is_load_signed ? { {16{cpu_resp_data[31]}}, cpu_resp_data[31:16] } : { 16'b0, cpu_resp_data[31:16] }; 
            end
        end else if (is_load_byte) begin // LB
            case(mem_exec_result[1:0])
                2'b00: sized_load_data = is_load_signed ? { {24{cpu_resp_data[7]}}, cpu_resp_data[7:0] } : { 24'b0, cpu_resp_data[7:0] };
                2'b01: sized_load_data = is_load_signed ? { {24{cpu_resp_data[15]}}, cpu_resp_data[15:8] } : { 24'b0, cpu_resp_data[15:8] };
                2'b10: sized_load_data = is_load_signed ? { {24{cpu_resp_data[23]}}, cpu_resp_data[23:16] } : { 24'b0, cpu_resp_data[23:16] };
                2'b11: sized_load_data = is_load_signed ? { {24{cpu_resp_data[31]}}, cpu_resp_data[31:24] } : { 24'b0, cpu_resp_data[31:24] };
                default: sized_load_data = 32'b0;
            endcase
        end
    end

    assign mem_stall = (mem_memory_read || mem_memory_write || mem_is_flush) && !(cpu_resp_ready && cpu_resp_valid) && mem_valid_instr; //TODO have put mem_valid. Should it be true too?// Safe only while cache handshake outputs are registered/glitch-free (Moore)
    assign memory_load_data = (cpu_resp_ready && cpu_resp_valid) ? sized_load_data : 32'b0;

    // MEM/WB pipeline register
    always_ff @(posedge clk) begin
        if (rst || mem_stall) begin
            wb_exec_result <= 32'b0; 
            wb_memory_to_reg <= 1'b0;  
            wb_rd_addr <= 5'b0;
            wb_reg_wr_en <= 1'b0; 
            wb_memory_load_data <= 32'b0;
            wb_pc <= 32'b0;
            wb_is_jal <= 1'b0;
            wb_is_jalr <= 1'b0;
            wb_valid_instr <= 1'b0;
        end else begin
            wb_exec_result <= mem_exec_result;
            wb_memory_to_reg <= mem_memory_to_reg;
            wb_rd_addr <= mem_rd_addr;
            wb_reg_wr_en <= mem_reg_wr_en;
            wb_memory_load_data <= memory_load_data;
            wb_pc <= mem_pc;
            wb_is_jal <= mem_is_jal;
            wb_is_jalr <= mem_is_jalr;
            wb_valid_instr <= mem_valid_instr;
        end
    end

    // Pass to the outer world via SoC ouput
    assign cpu_wb_pc = wb_pc;

    // Prune later if both instruction counts stay the same
    always_ff @(posedge clk) begin : minstret_signal_generation
        if (rst) begin
            last_wb_pc <= 32'b0;
        end else begin
            last_wb_pc <= wb_pc;
        end
    end
    // assign is_retired_inst_valid = ((last_wb_pc != wb_pc) && (last_wb_pc != 32'b0)); // If the PC changed and its not a NOP
    assign is_retired_inst_valid = wb_valid_instr; // If the instruction in the WB stage is valid then it is retired. This is a more robust way to assert this signal since it will not be affected by flushes or stalls.


    always_comb begin : writeback_logic
        // Writeback MUX (Decide between JAL, ALU and memory results) 
        wb_return_address_data = wb_pc + 32'd4; //TODO maybe capture the normal PC+4 and carry it down here?
        wb_data = (wb_is_jal || wb_is_jalr) ? wb_return_address_data 
                            : (wb_memory_to_reg ? wb_memory_load_data 
                            :  wb_exec_result); // In the case of jalr or nor jal and not memory to reg then we write back the execute stages result

        // Forwarding logic for the WB stage
        fwd_wb_rs1 = ((ex_rs1_addr == wb_rd_addr) && (wb_rd_addr != 5'b0)) ? 1'b1 : 1'b0;
        fwd_wb_rs2 = ((ex_rs2_addr == wb_rd_addr) && (wb_rd_addr != 5'b0)) ? 1'b1 : 1'b0;


        // Priority encoders for the forwarding logic from mem and wb stages. When both asserted MEM wins since its latest instruction with most up-to-date value
        fwd_to_rs1 = 2'b00; // 2-bit fwd logic 00=no_fwd
        if (fwd_mem_rs1) begin
            fwd_to_rs1 = 2'b10;
        end else if (fwd_wb_rs1) begin
            fwd_to_rs1 = 2'b11;
        end

        fwd_to_rs2 = 2'b00;
        if (fwd_mem_rs2) begin
            fwd_to_rs2 = 2'b10;
        end else if (fwd_wb_rs2) begin
            fwd_to_rs2 = 2'b11;
        end

    end
   






endmodule