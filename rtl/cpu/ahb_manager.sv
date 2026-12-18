`timescale 1ns / 1ps
`default_nettype none

// Shared manager. Requests handshake on valid && ready at a rising edge.
// A registered address stage decouples arbitration from HREADY stalls.
// Responses are completion-cycle pulses: clients MUST capture them, even
// when their pipeline is stalled. Each accepted request gets one response.
module ahb_manager (
  input  logic        clock,
  input  logic        reset_n,

  // ---- Fetch client (instruction fetch) ----------------------------------
  input  logic        if_req_valid,
  output logic        if_req_ready,
  input  logic [31:0] if_req_addr,    // must be word-aligned
  input  logic        if_req_seq,     // a later beat of a burst (SEQ): wins over data, back to back
  input  logic [2:0]  if_req_burst,   // HBURST of this request
  output logic        if_rsp_valid,
  output logic        if_rsp_err,     // with if_rsp_valid: the transfer got an ERROR response (or was cancelled)
  output logic [31:0] if_rsp_data,

  // ---- Data client (loads / stores) --------------------------------------
  input  logic        data_req_valid,
  output logic        data_req_ready,
  input  logic [31:0] data_req_addr,
  input  logic        data_req_write,
  input  logic [1:0]  data_req_size,
  input  logic [31:0] data_req_wdata, // already placed in byte lanes
  input  logic        data_req_seq,   // this request is a later beat of a burst (SEQ). The beats of a
                                      // burst must be requested back to back (keep data_req_valid high)
  input  logic [2:0]  data_req_burst, // HBURST of this request (same for every beat of a burst)
  output logic        data_rsp_valid,
  output logic        data_rsp_err,   // with data_rsp_valid: same, for a data transfer
  output logic [31:0] data_rsp_data,

  // ---- Status -------------------------------------------------------------
  output logic        busy,

  // ---- AHB-Lite manager port ---------------------------------------------
  output logic [31:0] haddr_o,
  output logic [1:0]  htrans_o,
  output logic        hwrite_o,
  output logic [2:0]  hsize_o,
  output logic [2:0]  hburst_o,
  output logic [3:0]  hprot_o,
  output logic        hmastlock_o,
  output logic [31:0] hwdata_o,
  input  logic [31:0] hrdata_i,
  input  logic        hready_i,
  input  logic        hresp_i
);
  import ahb_pkg::*;

  // ==========================================================================
  // Internal state
  // ==========================================================================

  // Address phase (ap_*): the transfer currently driven on the bus.
  logic        ap_valid;
  logic        ap_data;   // 1 = data access, 0 = fetch
  logic        ap_write;
  logic [31:0] ap_addr;
  logic [31:0] ap_wdata;  // travels with the address, driven one phase later
  logic [1:0]  ap_size;
  logic        ap_seq;
  logic [2:0]  ap_burst;

  // Data phase (dp_*): the transfer waiting for its HREADY completion.
  logic        dp_valid;
  logic        dp_data;   // 1 = data access, 0 = fetch
  logic [31:0] dp_wdata;
  logic        dp_cancel; // the transfer in the data phase was cancelled (it never reached the bus)

  // Error handling.
  logic        err1;      // last cycle was the first cycle of an ERROR response: this is the second
  logic        cancel;    // in the second ERROR cycle: drive IDLE instead of the next transfer

  // ==========================================================================
  // Request handshake / arbitration (data has priority over fetch)
  // ==========================================================================

  // Do not accept another request on the ERROR completion edge. The address
  // already behind the failing transfer is cancelled below and still gets a
  // synthetic error completion, so clients can drain their outstanding count.
  assign data_req_ready = reset_n && hready_i && !hresp_i && !(if_req_valid && if_req_seq);
  assign if_req_ready   = reset_n && hready_i && !hresp_i && (!data_req_valid || if_req_seq);

  // ==========================================================================
  // Error cancel
  // ==========================================================================

  // Cancel the transfer behind an error, unless it is an older data access
  // behind a failed fetch (that one must still happen).
  assign cancel = err1 && ap_valid && (dp_data || !ap_data);

  // ==========================================================================
  // AHB-Lite outputs
  // ==========================================================================

  // Address phase signals
  assign haddr_o     = ap_addr;
  assign htrans_o    = (reset_n && ap_valid && !cancel) ? (ap_seq ? HtransSeq : HtransNonseq) : HtransIdle;
  assign hwrite_o    = ap_write;
  assign hsize_o     = {1'b0, ap_size};
  assign hprot_o     = ap_data ? (HprotPrivileged | HprotData) : HprotPrivileged;

  assign hburst_o    = ap_burst;

  // Constants
  assign hmastlock_o = 1'b0;

  // Data phase signals
  assign hwdata_o    = dp_wdata;

  // ==========================================================================
  // Responses to the clients (one-cycle pulses in the completion cycle)
  // ==========================================================================

  // Fetch
  assign if_rsp_valid   = reset_n && dp_valid && !dp_data && hready_i;
  assign if_rsp_err     = if_rsp_valid && (hresp_i || dp_cancel);
  assign if_rsp_data    = hrdata_i;

  // Data
  assign data_rsp_valid = reset_n && dp_valid && dp_data && hready_i;
  assign data_rsp_err   = data_rsp_valid && (hresp_i || dp_cancel);
  assign data_rsp_data  = hrdata_i;

  // ==========================================================================
  // Status
  // ==========================================================================

  assign busy = ap_valid || dp_valid;

  // ==========================================================================
  // Sequential: ERROR response tracking
  // ==========================================================================

  always_ff @(posedge clock) begin
    if (!reset_n) err1 <= 1'b0;
    else err1 <= hresp_i && !hready_i;
  end

  // ==========================================================================
  // Sequential: address-phase and data-phase registers
  // Everything advances only when HREADY is high.
  // ==========================================================================

  always_ff @(posedge clock) begin
    if (!reset_n) begin
      ap_valid  <= 0;
      ap_data   <= 0;
      ap_write  <= 0;
      ap_addr   <= 0;
      ap_wdata  <= 0;
      ap_size   <= 2'b10;
      ap_seq    <= 0;
      ap_burst  <= HburstSingle;
      dp_valid  <= 0;
      dp_data   <= 0;
      dp_wdata  <= 0;
      dp_cancel <= 0;
    end else if (hready_i) begin
      // Address phase -> data phase
      dp_valid  <= ap_valid;
      dp_data   <= ap_data;
      dp_cancel <= cancel;
      dp_wdata  <= ap_wdata;

      // Accepted request -> address phase
      ap_valid <= (data_req_valid && data_req_ready) || (if_req_valid && if_req_ready);
      if (data_req_valid && data_req_ready) begin
        // Data access
        ap_data  <= 1;
        ap_write <= data_req_write;
        ap_addr  <= data_req_addr;
        ap_size  <= data_req_size;
        ap_wdata <= data_req_wdata;
        ap_seq   <= data_req_seq;
        ap_burst <= data_req_burst;
      end else if (if_req_valid && if_req_ready) begin
        // Fetch: always a word read
        ap_data  <= 0;
        ap_write <= 0;
        ap_addr  <= if_req_addr;
        ap_size  <= 2'b10;
        ap_wdata <= 0;
        ap_seq   <= if_req_seq;
        ap_burst <= if_req_burst;
      end
    end
  end
endmodule

`default_nettype wire
