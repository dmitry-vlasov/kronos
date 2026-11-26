/* sys/stat.h for DOOM on Kronos: only st_size, filled by fstat() in i_system.c
   (lseek to the end); mkdir is a no-op that fails */
#ifndef _SYS_STAT_H
#define _SYS_STAT_H
#include <sys/types.h>
struct stat { long st_size; int st_mode; };
int fstat(int fd, struct stat *st);
int mkdir(const char *path, int mode);
#endif
