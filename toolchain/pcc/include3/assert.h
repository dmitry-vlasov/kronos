/* assert.h -- ANSI C for the Kronos pcc */
#undef assert
#ifdef NDEBUG
#define assert(EX)	((void)0)
#else
void _assert(const char *expr, const char *file, int line);
#define assert(EX)	((EX) ? (void)0 : _assert("EX", __FILE__, __LINE__))
#endif
