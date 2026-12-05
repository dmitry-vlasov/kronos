# kstub -- link stubs for the OS's own Modula modules

DOOM on the Kronos calls three procedures of Excelsior's system modules
directly, the way the C runtime calls its Modula bridge `c_run`
(crts/c_run.c): pcc's `modula` declaration passes the arguments on the
E-stack, and clink resolves the name to (module, procedure number) from a
**stub module** whose functions are listed in the order of the module's
definition (`.d`) -- that order is the procedure numbering (procedure 0 is
the module body). clink writes every import with the key -1, which the
loader does not check, so at run time the system's own `Time.cod`,
`Keyboard.cod` and `CPD.cod` are loaded by name.

| stub        | module (excelsior/src/sys/lib) | used                                   |
|-------------|--------------------------------|----------------------------------------|
| Time.c      | Time.d                         | 5 `sys_time(unit)`: ms since boot       |
| Keyboard.c  | Keyboard.d                     | 1 `read(VAR ch)`, 5 `ready()`           |
| CPD.c       | CPD.d                          | 1 `read(VAR x, y, keys)`, 2 `ready()`   |

The names in a stub are DOOM's (they only have to be unique); the order is
the module's. build.sh compiles the stubs into `build/kstub/` and links
against `build/kstub/kos.lib`: a library member becomes no `.cod`, so no
stub can ever be shipped -- a stub `.cod` next to DOOM would be loaded
instead of the system's module (and break everything that imports it).
