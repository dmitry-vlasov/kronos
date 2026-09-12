IMPLEMENTATION MODULE osNet[1]; (* Igo 17-Dec-91. (c) KRONOS *)

(* Reduced 2026-09-12 for the OneChipBook world: the link layer and IP only.
   The original imports udp, rpc and nfs as well; those are not compiled in
   this world yet.  This module exists only to pull the network kernel into
   SYSTEM.BOOT: system.m imports it, config -m collects the closure, and the
   INIT list runs the bodies at boot in task0 -- which is what makes netdrv's
   registry ONE instance for every task (see the handbook, section 2.10). *)

IMPORT  netKernel;
IMPORT  netdrv;
IMPORT  ip;

BEGIN
END osNet.
