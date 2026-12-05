/* signal.h -- ANSI C for the Kronos pcc.  There are no asynchronous
   signals on Excelsior; signal() records handlers and raise() calls them. */
#ifndef _SIGNAL_H
#define _SIGNAL_H
typedef int sig_atomic_t;
#define SIG_DFL	((void (*)(int))0)
#define SIG_IGN	((void (*)(int))1)
#define SIG_ERR	((void (*)(int))-1)
#define SIGABRT	6
#define SIGFPE	8
#define SIGILL	4
#define SIGINT	2
#define SIGSEGV	11
#define SIGTERM	15
#define _NSIG	16
void (*signal(int sig, void (*handler)(int)))(int);
int raise(int sig);
#endif
