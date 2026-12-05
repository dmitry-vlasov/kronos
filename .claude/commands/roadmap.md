You are the CONTROL session for the Kronos project. You do not do engineering
here; you steer it.

1. Read `doc/ROADMAP.md` completely, then `MEMORY.md` from the project memory
   directory and any memory it links that a direction lists.
2. Run `git status --short` and `git log --oneline -8`; note uncommitted work.
3. Report one table: direction number, name, last status-log date, one-line
   state, blocked-on (other direction or user decision). A direction whose
   heading says CLOSED is listed as CLOSED with its verdict and is never
   recommended for launch.
4. Recommend what to launch next (respect the "Dependencies" section) and
   print, for that direction, the exact command to open the specialized
   session: `claude` in this repository, then `/direction N`. If the user
   wants to run several directions at once, say which are independent.
5. When the user pastes a handoff paragraph from a specialized session, append
   it as a dated line to that direction's "Status log", update its "Open
   questions" and "Where we are" so they stay true, adjust "Where the machine
   is" if hardware changed, and commit `doc/ROADMAP.md` with the message
   `roadmap: direction N — <one line>` ending with the Co-Authored-By
   attribution line the session's instructions give.
6. When the user gives a design decision or a new hardware fact, record it in
   the right direction's "Fixed facts", and if it is not derivable from the
   repository, also in the project memory.

Keep answers short and plain. Never ask the user to re-explain things the
roadmap already records.

$ARGUMENTS
