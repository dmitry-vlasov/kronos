#include <cstdlib>
#include <cstdio>
#include <csignal>
#include <cstring>
#include <unistd.h>
#include "preCompiled.h"
#include "Memory.h"


constexpr int MEM_COMMIT = 0x00001000;
constexpr int MEM_RESERVE = 0x00002000;
constexpr int MEM_RESET = 0x00080000;
constexpr int MEM_RELEASE = 0x00800000;
constexpr int PAGE_READWRITE = 0x0;

inline void* VirtualAlloc(void* dummy, size_t size, dword x, dword y) {
    // Windows VirtualAlloc(MEM_COMMIT) returns ZERO-initialized pages; malloc
    // does not.  The Kronos OS + C runtime rely on zeroed memory (BSS,
    // uninitialised globals, fresh heap) -- host-port 2026-07: use calloc so
    // the port matches Windows semantics (was `malloc`, giving intermittent
    // garbage-pointer memory-violation traps).
    return calloc(size, 1);
}

inline void VirtualFree(void* p, dword x, dword y) {
    free(p);
}



//////////////////////////////////////////////////////////////////////////////
// Memory access trace -- see the header for why this exists.
namespace memtrace
{
    unsigned* ring = nullptr;
    size_t    mask = 0;
    size_t    pos  = 0;
    unsigned  last_fetch_word = ~0u;
    bool      in_spill = false;
    static const char* path = nullptr;

    void dump()
    {
        if (ring == nullptr) return;
        FILE* f = fopen(path, "wb");
        if (f == nullptr) return;
        size_t cap = mask + 1;
        // Emit oldest-first. If the ring never wrapped, only pos entries are
        // valid -- writing the whole buffer would emit zeros as if they were
        // accesses to address 0, which is a real address here.
        if (pos <= cap)
            fwrite(ring, 4, pos, f);
        else
        {
            size_t head = pos & mask;
            fwrite(ring + head, 4, cap - head, f);
            fwrite(ring, 4, head, f);
        }
        fclose(f);
        fprintf(stderr, "[memtrace] wrote %zu accesses to %s\n",
                pos < cap ? pos : cap, path);
    }

    void init()
    {
        path = getenv("KRONOS_MEMTRACE");
        if (path == nullptr || *path == 0) return;
        size_t n = 1u << 24;                       // 16M accesses, 64 MB
        const char* e = getenv("KRONOS_MEMTRACE_N");
        if (e != nullptr && atoi(e) > 0)
        {
            size_t want = (size_t)atoi(e), p2 = 1;
            while (p2 < want) p2 <<= 1;            // ring needs a power of 2
            n = p2;
        }
        ring = (unsigned*)calloc(n, 4);
        if (ring == nullptr) return;
        mask = n - 1;
        pos  = 0;
        atexit(dump);
        // atexit does NOT run on a signal, and the way this gets used is
        // "boot, run a benchmark, kill it" -- so catch the usual stops and
        // dump before leaving, or the interesting run is lost.
        struct sigaction sa;
        memset(&sa, 0, sizeof sa);
        sa.sa_handler = [](int) { dump(); _exit(0); };
        sigaction(SIGTERM, &sa, nullptr);
        sigaction(SIGINT,  &sa, nullptr);
        fprintf(stderr, "[memtrace] recording the last %zu accesses to %s\n",
                n, path);
    }
}

MEMORY::MEMORY(int nMemorySizeBytes) :
    data(null),
    bOutOfRange(false)
{
    memtrace::init();

    nMemorySize = (nMemorySizeBytes + 3) / 4;
    
    assert(nMemorySize < IGD480bitmap + IGD480size);
    int nSizeWithIGD = IGD480bitmap + IGD480size;

    // allocate none commited memory
    byte* pReservered = null;
    pReservered = (byte*)::VirtualAlloc(null, nSizeWithIGD * 4, MEM_RESERVE, PAGE_READWRITE);

    data = (int*)::VirtualAlloc(pReservered, nMemorySize*4, MEM_COMMIT,  PAGE_READWRITE);
    assert(pReservered == (byte*)data);
//  trace("Memory: %08x\n", data);

    void* pIGDregisters = ::VirtualAlloc(pReservered + IGD480base*4, 4*K, MEM_COMMIT,  PAGE_READWRITE);
    assert(pIGDregisters == pReservered  + IGD480base*4);
    (void)pIGDregisters;

    void* pIGDbitmap = ::VirtualAlloc(pReservered + IGD480bitmap*4, IGD480size * 4, MEM_COMMIT,  PAGE_READWRITE);
    assert(pIGDbitmap == pReservered  + IGD480bitmap*4);
    (void)pIGDbitmap;
}


MEMORY::~MEMORY()
{
    // we do not necesseraly need VirtualFree(data) here
    if (data != null)
        ::VirtualFree(data, 0, MEM_RELEASE);
    data = null;
}

