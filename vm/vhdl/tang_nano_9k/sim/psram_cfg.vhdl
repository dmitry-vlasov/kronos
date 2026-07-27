-- Simulation-only. The REAL PSRAM IP bakes its burst length in when the core is
-- generated -- there is no generic to pass -- so the behavioural model cannot
-- be told by the controller. This constant is the one place the model learns
-- it, and it MUST be kept in step with the generated core:
--
--     src/psram_ip /...ipc : BURST_MODE=32  ->  burst_num=8   ->  BURST_W = 8
--     src/psram_ip2/...ipc : BURST_MODE=64  ->  burst_num=16  ->  BURST_W = 16
--
-- tb_psram_ctrl asserts that psram_controller's WORDS_BURST matches, so a
-- mismatch fails loudly instead of quietly simulating a machine that does not
-- exist. Trying to pass this as a generic through the controller is what
-- produced "Binding entity does not have generic 'burst_w'" -- Gowin rejects a
-- generic the real entity lacks rather than ignoring it.
package psram_cfg is
    constant BURST_W : integer := 8;
end package psram_cfg;
