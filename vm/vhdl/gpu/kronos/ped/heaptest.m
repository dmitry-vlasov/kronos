MODULE heaptest; (* 2026-11-24: does Heap.allocate work in a plain task on the card? ped's cdsHeap
                    raises (and halts silently) when it does not *)
IMPORT  SYSTEM;
IMPORT  Heap;
IMPORT  tty: Terminal;
VAR a: SYSTEM.ADDRESS; i: INTEGER;
PROCEDURE try(n: INTEGER);
BEGIN
  Heap.allocate(a,n);
  IF Heap.done THEN tty.print('heaptest: %d words allocated at %$6h\n', n, INTEGER(a)); Heap.deallocate(a,n)
  ELSE tty.print('heaptest: %d words FAILED, error %$8h\n', n, Heap.error)
  END
END try;
BEGIN
  try(100); try(2820); try(3076); try(100000); try(500000)
END heaptest.
