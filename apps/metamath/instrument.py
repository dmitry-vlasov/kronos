#!/usr/bin/env python3
"""Add heap-debug prints (stderr) to a Metamath source tree that kronos_pun.py
produced: sentinel integrity check at every pool-layer entry, a catch for
poolFree() of static or x4 pointers, a raw-word-address catch in the slot
helpers, and an address map of the key statics at startup.
  instrument.py SRCDIR   (in place)"""
import sys, re, os
D = sys.argv[1]
chk = '''
/* KRONOS debug (instrument.py): plausible word / byte address ranges (statics 0x5xxxx.., heap < 0x80000 words) */
#define BADW(p) ((unsigned long)(p) < 0x50000 || (unsigned long)(p) >= 0x80000)
#define BADB(p) ((unsigned long)(p) < 0x140000 || (unsigned long)(p) >= 0x200000)
void chkNull(const char *where) {
  static int reported = 0;
  if (reported) return;
  if (g_NmbrNull.allocSize != sizeof(long) || g_PntrNull.allocSize != sizeof(long)
      || g_NmbrNull.poolLoc != -1 || g_PntrNull.poolLoc != -1) {
    reported = 1;
    fprintf(stderr, "X CORRUPT at %s: NmbrNull={%lx,%lx,%lx,%lx} PntrNull={%lx,%lx,%lx}\\n", where,
      g_NmbrNull.poolLoc, g_NmbrNull.allocSize, g_NmbrNull.actualSize, g_NmbrNull.nullElement,
      g_PntrNull.poolLoc, g_PntrNull.allocSize, g_PntrNull.actualSize);
  }
}
'''
p = os.path.join(D, 'mmdata.c'); s = open(p).read()
i = s.index('struct nullPntrStruct g_PntrNull'); i = s.index('\n', i) + 1
s = s[:i] + chk + s[i:]
for fn in ['void *poolFixedMalloc(long size)', 'void *poolMalloc(long size)', 'void poolFree(void *ptr)', 'void addToUsedPool(void *ptr)',
           'void memFreePoolPurge(flag untilOK)', 'void nmbrLet(nmbrString **target, const nmbrString *source)',
           'void pntrLet(pntrString **target, const pntrString *source)', 'temp_nmbrString *nmbrTempAlloc(long size)',
           'temp_pntrString *pntrTempAlloc(long size)']:
    j = s.index(fn); k = s.index('{', j) + 1
    name = fn.split('(')[0].split()[-1].lstrip('*')
    extra = ''
    if name == 'poolFree':
        extra = ('\n  if ((unsigned long)ptr < 0x180000) fprintf(stderr, "P static %lx [%lx %lx %lx]\\n", (long)ptr, ((long *)ptr)[-3], ((long *)ptr)[-2], ((long *)ptr)[-1]);'
                 '\n  if ((unsigned long)ptr > 0x400000) fprintf(stderr, "P bad %lx (x4 of %lx)\\n", (long)ptr, (long)ptr >> 2);')
    if name in ('nmbrLet', 'pntrLet'):
        extra = ('\n  if (BADW(*target) || BADW(source)) fprintf(stderr, "X RAW %s target=%%lx val=%%lx source=%%lx\\n", (long)target, (long)*target, (long)source);' % name)
    s = s[:k] + '\n  chkNull("%s");' % name + extra + s[k:]
for fn in ('nmbrLetSlot', 'pntrLetSlot'):
    old = 'void %s(pntrString *slot, const %sString *source) {\n' % (fn, fn[:4])
    assert s.count(old) == 1, fn
    s = s.replace(old, old + '  if (*slot && BADB(*slot)) fprintf(stderr, "X RAWSLOT %s slot=%%lx val=%%lx\\n", (long)slot, (long)*slot);\n' % fn)
# nmbrLen / pntrLen: every value read must be a plausible word address
for fn in ('long nmbrLen(const nmbrString *s)', 'long pntrLen(const pntrString *s)'):
    j = s.index(fn); k = s.index('{', j) + 1
    s = s[:k] + '\n  if (BADW(s)) { static int n = 0; if (n++ < 20) fprintf(stderr, "X BADLEN %s s=%%lx\\n", (long)s); }' % fn.split('(')[0].split()[-1] + s[k:]
open(p, 'w').write(s)
p = os.path.join(D, 'mmdata.h'); s = open(p).read(); open(p, 'w').write(s.rstrip('\n') + '\nvoid chkNull(const char *where);\n')
p = os.path.join(D, 'mmvstr.c'); s = open(p).read()
s = s.replace('#include "mmvstr.h"', '#include "mmvstr.h"\n#include "mmdata.h"', 1)
for fn in ['void let(vstring *target, const char *source)', 'static void* tempAlloc(long size)', 'void freeTempAlloc(void)']:
    j = s.index(fn); k = s.index('{', j) + 1
    s = s[:k] + '\n  chkNull("%s");' % fn.split('(')[0].split()[-1].lstrip('*') + s[k:]
open(p, 'w').write(s)
p = os.path.join(D, 'metamath.c'); s = open(p).read()
i = s.index('int main(int argc, char *argv[]) {'); k = s.index('{', i) + 1
s = s[:k] + '''
  { extern temp_nmbrString *nmbrTempAllocStack[]; extern pntrString *pntrTempAllocStack[];
  fprintf(stderr, "X ADDR g_NmbrNull %lx g_PntrNull %lx nmbrTempAllocStack %lx pntrTempAllocStack %lx g_ProofInProgress %lx g_WrkProof %lx\\n",
    (long)&g_NmbrNull, (long)&g_PntrNull, (long)nmbrTempAllocStack, (long)pntrTempAllocStack, (long)&g_ProofInProgress, (long)&g_WrkProof); }
''' + s[k:]
s = s.replace('      print2("Entering the Proof Assistant.  "\n', '      fprintf(stderr, "X PROVE\\n");\n      print2("Entering the Proof Assistant.  "\n', 1)
open(p, 'w').write(s)
print('instrumented', D)
