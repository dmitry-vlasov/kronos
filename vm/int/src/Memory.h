//////////////////////////////////////////////////////////////////////////////
// Memory.h  (there is NO correspondent Memory.cpp)
//
// Author:
//      Dmitry ("Leo") Kuznetsov
// Revision History
//      Jan 18, 1998 - originated
//      Jan 18, 2001 - moved out inline functions bodies (VC6.0 bugs)
#pragma once

class IGD480;

//////////////////////////////////////////////////////////////////////////////
// MEMORY ACCESS TRACE  (host-port addition, 2026-07-28)
//
// Set KRONOS_MEMTRACE=<file> and the VM records every CPU memory access into a
// ring buffer, dumping the LAST KRONOS_MEMTRACE_N of them at exit. A ring
// rather than a log because the interesting part is the END of a run -- boot
// the OS, run a benchmark, quit, and what survives is the benchmark's steady
// state rather than gigabytes of boot.
//
// WHY: the FPGA cache work had only one real access trace, a BOOT, and a boot
// streams once through 512 KB. Its misses are capacity misses, so it cannot
// evaluate cache size or associativity at all -- growing the modelled cache
// 8x moved its miss rate not one hundredth of a percent. Judging a cache on
// that trace would be measuring the wrong thing confidently.
//
// Records are 4 bytes: the word address in bits 0..29, the kind in bits 30..31
//   0 = read (data)   1 = write (data)   2 = instruction fetch
// Instruction fetch is tapped separately in VM.cpp, because the interpreter
// reads code through a raw byte pointer that never touches this class -- which
// is convenient, since the hardware fetches through its own cache port too.

//////////////////////////////////////////////////////////////////////////////
// OPCODE HISTOGRAM  (host-port addition, 2026-08-25)
//
// Set KRONOS_OPHIST=<file> and the VM counts every executed opcode plus every
// data read/write. SIGUSR1 appends the counts to the file and ZEROES them, so a
// driver can bracket exactly one command: boot, log in, SIGUSR1 (discard the
// boot), run the benchmark, SIGUSR1 (keep it). The memtrace ring answers
// "which addresses"; this answers "which instructions, how many" -- the
// question a code generator needs.
namespace ophist
{
    extern unsigned long long count[256];   // executed opcodes, by byte
    extern unsigned long long nrd, nwr;     // data reads / writes
    // branch stats (direction 8 step 3): taken counts for the conditional
    // jumps 18/1A/1C/1E (indexed op - 0x18), and a modeled 4-entry return-
    // address stack: hits = an RTN landed where the matching call predicted
    extern unsigned long long jtaken[8];
    extern unsigned long long ras_hit, ras_miss, ras_calls;
    extern bool               on;
    extern volatile int       want_dump;    // set by SIGUSR1, served by the loop
    void init();
    void dump();
}

namespace memtrace
{
    enum { RD = 0u, WR = 1u, FETCH = 2u };
    extern unsigned* ring;          // null unless tracing is on
    extern size_t    mask;          // capacity - 1 (capacity is a power of 2)
    extern size_t    pos;
    extern unsigned  last_fetch_word;
    void init();                    // called once from MEMORY's constructor
    void dump();

    inline void put(unsigned word_addr, unsigned kind)
    {
        if (ophist::on)                         // counts even with no ring
        {
            if (kind == WR) ophist::nwr++; else if (kind == RD) ophist::nrd++;
        }
        if (ring == nullptr) return;            // one predictable branch
        ring[pos++ & mask] = (word_addr & 0x3FFFFFFFu) | (kind << 30);
    }
}



enum
{
    IGD480base   = 0x1F0000,    // 8MB
    IGD480offset = 0x008000,    // bitmap offset
    IGD480bitmap = 0x1F8000,    // bitmap base
    IGD480size   = 512 * 512 / 8
};


/* KRONOS_WATCH=<lo>:<hi> -- report every write into a word-address range.
   Built for the `illegal process` hunt: the timer's trap vector (mem[2]) was
   found pointing at a string buffer instead of a process descriptor, and the
   low vector table is written rarely enough that watching it names the writer. */
namespace kwatch {
    extern int lo, hi;              // inclusive; lo>hi disables
    extern int curPC, curG, curIR, curL;
    extern int *memData;   // raw word array, for the frame walk  // updated by the interpreter each instruction
    void hit(int addr, int val);
    /* KRONOS_LASTW=1: remember who last wrote each word.  A log of every write
       would drown us; this answers the only question that matters -- "who
       clobbered this procedure table?" -- in O(1) per write. */
    extern int *lastPC, *lastG, *lastIR;
    extern int  lastN;
    /* KRONOS_LOWWRITE=<boundary>: a loaded program (G above the boundary)
       writing BELOW it is writing into the resident OS / other modules --
       which is precisely the corruption that kills the machine.  Catch it at
       the instant it happens instead of at the downstream bad call. */
    extern int  lowGuard;
    extern int  strcatEntered;
    extern int  traceStore, traceEntry;
    /* operands of the last byte-store (opcode 0x50): j = word base, i = byte
       offset.  Which of the two is wrong decides between "corrupt base
       pointer" and "word address used as a byte address". */
    extern int  auxJ, auxI, auxValid;
    /* everDisk[w]=1 once word w has been written by a disk read, i.e. it held
       loaded MODULE CODE.  Never cleared -- so if a frame that is still
       reachable through a live descriptor now reads as heap data, the block
       was recycled underneath its owner. */
    extern unsigned char *everDisk;
    void lowhit(int addr, int val);
}

class MEMORY
{
public: // IGD480 starts at 8MB. Don't make MemorySize 8MB!
    MEMORY(int nMemorySizeBytes);
    virtual ~MEMORY();

    inline int GetSize() const { return nMemorySize; }

    private: class reference; public:

    inline
    reference operator[](int n);
                                        
    inline
    bool OutOfRange() 
    { 
        bool bWasOutOfRange = bOutOfRange; 
        bOutOfRange = false; 
        return bWasOutOfRange; 
    }

private:
    class reference // see notes below
    {
        public:
            inline reference(int* ptr, MEMORY* m);
            inline void operator=(int i);
            inline void operator=(const reference& source);
            inline operator int() const;
            // addressing as in &mem[i]
            inline byte* operator&() const;
        private:
            int* p;
            MEMORY& mem;

    };
    friend class reference;
    friend class IGD480;
    int* data;
    int  nMemorySize;
    bool bOutOfRange;
public:
    int  lastBadAddr;
};


inline MEMORY::reference::reference(int* ptr, MEMORY* m) : 
    mem(*m),
    p(ptr)
{
}


inline
MEMORY::reference MEMORY::operator[](int n)
{
    n &= ~0xC0000000; // clear bits {31,30} Kronos feature
    if (n >= 0 && n < nMemorySize)
        return reference(&data[n], this);
    else if (n >= IGD480base && n <= IGD480base + IGD480offset + IGD480size)
    {
        return reference(&data[n], this);  // IGD address
    }
    else
    {
//      trace("MEMORY.OutOfRange 0x%08x\n", n);
        bOutOfRange = true;
        lastBadAddr = n;
        return reference(null, this);
    }
}


inline void MEMORY::reference::operator=(int i)
{
    if (p == null)
        return;
    memtrace::put((unsigned)(p - mem.data), memtrace::WR);
    { int _a = (int)(p - mem.data);
      if (_a >= kwatch::lo && _a <= kwatch::hi) kwatch::hit(_a, i);
      if (kwatch::lowGuard > 0 && _a < kwatch::lowGuard && kwatch::curG > kwatch::lowGuard)
          kwatch::lowhit(_a, i);   /* BEFORE the update: reports the PREVIOUS writer */
      if (kwatch::lastPC != 0 && _a < kwatch::lastN)
          { kwatch::lastPC[_a] = kwatch::curPC; kwatch::lastG[_a] = kwatch::curG;
            kwatch::lastIR[_a] = kwatch::curIR; } }
    *p = i;
}


inline void MEMORY::reference::operator=(const MEMORY::reference& source)
{
    if (p == null)
        return;
    memtrace::put((unsigned)(p - mem.data), memtrace::WR);
    { int _a = (int)(p - mem.data);
      if (_a >= kwatch::lo && _a <= kwatch::hi) kwatch::hit(_a, int(source));
      if (kwatch::lowGuard > 0 && _a < kwatch::lowGuard && kwatch::curG > kwatch::lowGuard)
          kwatch::lowhit(_a, int(source));   /* BEFORE the update: reports the PREVIOUS writer */
      if (kwatch::lastPC != 0 && _a < kwatch::lastN)
          { kwatch::lastPC[_a] = kwatch::curPC; kwatch::lastG[_a] = kwatch::curG;
            kwatch::lastIR[_a] = kwatch::curIR; } }
    *p = int(source);
}


inline MEMORY::reference::operator int() const
{
    if (p != null)
    {
        memtrace::put((unsigned)(p - mem.data), memtrace::RD);
        return *p;
    }
    else
        return 0;
}


// addressing as in &mem[i]
inline byte* MEMORY::reference::operator&() const
{
    return (byte*)p;
}


//////////////////////////////////////////////////////////////////////////////
// You may or may not believe me but there is no trace of "reference"
// class in optimized code.
// I tried 2 alternative approaches: 1) SEH, 2) Read/Write functions
//  1)  SEH --  I do not want RTL to be present and inline assembler
//              does not allow me to define _except_link equ 0
//  2) Read/Write functions failed to inline in huge switch statment.
//
// If you are still skeptical here is the assembler code I found convincing:
//
//  void Test()
//  {
//      const int MemorySize = 1024*1024; // 1MW = 4MB
//      MEMORY mem(MemorySize*4);
//      for (int i = -1; i < MemorySize+2; i++)
//      {
//          mem[i] = mem[i] + 0x153;
//          if (mem.OutOfRange())
//              OutputDebugString("out of range\n");
//      }
//  }
//
// 
//63:   void Test()
//64:   {
//00401300   push        ebx
//00401301   push        ebp
//00401302   push        esi
//00401303   push        edi
//65:       const int MemorySize = 1024*1024; // 1MW = 4MB
//66:       MEMORY mem(MemorySize*4);
//00401304   push        4
//00401306   push        1000h
//0040130B   push        400004h
//00401310   push        0
//00401312   xor         bl,bl
//00401314   call        dword ptr [__imp__VirtualAlloc@16(0x004090e0)]
//0040131A   lea         edi,dword ptr [eax+400000h]
//67:       for (int i = -1; i < MemorySize+2; i++)
//00401320   or          esi,0FFh
//00401323   lea         ebp,dword ptr [eax-4]
//00401326   mov         dword ptr [edi],12345678h
//68:       {
//69:           mem[i] = mem[i] + 0x153;
//0040132C   test        esi,esi
//0040132E   jl          Test(0x0040133c)+3Ch
//00401330   cmp         esi,100000h
//00401336   jge         Test(0x0040133c)+3Ch
//00401338   mov         eax,ebp
//0040133A   jmp         Test(0x00401340)+40h
//0040133C   mov         bl,1
//0040133E   mov         eax,edi
//00401340   mov         ecx,dword ptr [eax]
//00401342   test        esi,esi
//00401344   jl          Test(0x00401352)+52h
//00401346   cmp         esi,100000h
//0040134C   jge         Test(0x00401352)+52h
//0040134E   mov         eax,ebp
//00401350   jmp         Test(0x00401356)+56h
//00401352   mov         bl,1
//00401354   mov         eax,edi
//00401356   add         ecx,153h
//0040135C   mov         dword ptr [eax],ecx
//70:           if (mem.OutOfRange())
//0040135E   mov         al,bl
//00401360   xor         bl,bl
//00401362   test        al,al
//00401364   je          Test(0x00401371)+71h
//71:               OutputDebugString("out of range\n");
//00401366   push        offset ??_C@_0O@CKPC@out?5of?5range?6?$AA@(0x00408038)
//0040136B   call        dword ptr [__imp__OutputDebugStringA@4(0x004090dc)]
//00401371   inc         esi
//00401372   add         ebp,4
//00401375   cmp         esi,100002h
//0040137B   jl          Test(0x0040132c)+2Ch
//72:       }
//73:   }
//0040137D   pop         edi
//0040137E   pop         esi
//0040137F   pop         ebp
//00401380   pop         ebx
//00401381   ret
