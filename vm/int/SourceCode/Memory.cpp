#include <stdlib.h>
#include "preCompiled.h"
#include "Memory.h"


MEMORY::MEMORY(int nMemorySizeBytes) :
    data(null),
    bOutOfRange(false)
{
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

    // KRONOS_FILL=<hex>: prefill RAM with a pattern instead of zeros.  Fresh
    // VM memory is zeroed, so a program that reads an uninitialised global
    // sees 0 here and GARBAGE on the board (the Kronos loader does not zero
    // BSS, and pcc elides all-zero static initialisers) -- a whole bug class
    // the VM used to hide.  Fill to reproduce board behaviour.
    if (const char* f = ::getenv("KRONOS_FILL"))
    {
        unsigned pat = (unsigned)::strtoul(f, 0, 16);
        for (int i = 0; i < nMemorySize; i++) data[i] = (int)pat;
    }
}


MEMORY::~MEMORY()
{
    // we do not necesseraly need VirtualFree(data) here
    if (data != null)
        ::VirtualFree(data, 0, MEM_RELEASE);
    data = null;
}

