# Boot hooks (2026-10-25)

`profile.@` = the world's /profile.@ with one line added after `human -i`: `/usr1/rc`.
Each machine then runs its own `/usr1/rc.@` from its data volume (a missing one only
prints "no such entry"):

* `host_rc.@` -> the OneChipBook's /usr1/rc.@: `sleeptime 0` (from /usr1/c) and `kbusd &`.
  kbnet stays manual there: `net` (slnet) must set the host's address first.
* `k20_rc.@`  -> the Tang Nano 20K's /usr1/rc.@: kbusd, kbnet (10.0.0.2), pingd -q.

On the OneChipBook since 2026-10-25 (old profile kept as /profile.bak on the board).
The 20K's card images with both: ~/dev/kronos-backups/2026-10-25-tang20k-card/ v5.
