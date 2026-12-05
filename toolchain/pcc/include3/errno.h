/* errno.h -- ANSI C for the Kronos pcc */
#ifndef _ERRNO_H
#define _ERRNO_H
#include <sys_errno.h>
#ifndef EDOM
#define EDOM	33
#endif
#ifndef ERANGE
#define ERANGE	34
#endif
extern int errno;
#endif
