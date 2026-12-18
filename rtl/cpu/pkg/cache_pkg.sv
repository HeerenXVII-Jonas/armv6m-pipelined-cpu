`ifndef CACHE_PKG_SV
`define CACHE_PKG_SV

`timescale 1ns / 1ps

package cache_pkg;

    //cache policy on store hit
    typedef enum logic {WRITE_THROUGH, WRITE_BACK} hit_t;
    //cache policy on store miss
    typedef enum logic {WRITE_AROUND, WRITE_ALLOCATE} miss_t;

endpackage
`endif
