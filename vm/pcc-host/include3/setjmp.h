/* setjmp.h -- ANSI C for the Kronos pcc */
#ifndef _SETJMP_H
#define _SETJMP_H
#define _JBLEN	20
typedef int jmp_buf[_JBLEN];
int setjmp(jmp_buf env);
void longjmp(jmp_buf env, int val);
#endif
