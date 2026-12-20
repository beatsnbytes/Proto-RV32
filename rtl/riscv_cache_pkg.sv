package riscv_cache_pkg;
    // Cache FSM states

typedef enum logic [3:0] {
    DCACHE_IDLE            = 4'b0000,
    M_SEND_LOAD_REQ = 4'b0001,
    M_WAIT_LOAD_RESP= 4'b0010,
    WRITE           = 4'b0011,
    EVICT_LINE      = 4'b0100,
    M_WAIT_EVICT_RESP=4'b0101,
    FLUSH_ADDR      = 4'b0110,
    M_WAIT_FLUSH_RESP=4'b0111,
    FLUSH_ALL       = 4'b1000,
    FLUSH_ALL_NEXT  = 4'b1001,
    CPU_RESPOND     = 4'b1010
} cache_state_t;

endpackage : riscv_cache_pkg