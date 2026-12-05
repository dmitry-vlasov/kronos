/* unistd.h for DOOM on Kronos: the POSIX file calls clib provides (crts/clib.c,
   through the C bridge's _open/_read/... in Modula) */
#ifndef _UNISTD_H
#define _UNISTD_H
#include <sys/types.h>
#define R_OK 4
#define W_OK 2
#define X_OK 1
#define F_OK 0
int open(char *name, int oflag, ...);
int creat(char *name, int mode);
int close(int fd);
int read(int fd, void *buf, unsigned cnt);
int write(int fd, void *buf, unsigned cnt);
long lseek(int fd, long offs, int whence);
int access(char *path, int amode);
/* the C bridge's _access always fails: DOOM's own, by opening the file */
int I_Access(char *path, int amode);
#define access(p,m) I_Access(p,m)
int unlink(char *path);
int isatty(int fd);
#endif
