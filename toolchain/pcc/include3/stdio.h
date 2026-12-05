/* stdio.h -- ANSI C for the Kronos pcc (SysV stdio + prototypes) */
#ifndef _STDIO_H
#define _STDIO_H
#include <stddef.h>
#define _NFILE	20
#define BUFSIZ	512
#define _SBFSIZ 8
typedef struct {
	int	_cnt;
	unsigned char	*_ptr;
	unsigned char	*_base;
	char	_flag;
	char	_file;
} FILE;
typedef long fpos_t;
#define _IOFBF		0000
#define _IOREAD		0001
#define _IOWRT		0002
#define _IONBF		0004
#define _IOMYBUF	0010
#define _IOEOF		0020
#define _IOERR		0040
#define _IOLBF		0100
#define _IORW		0200
#ifndef EOF
#define EOF		(-1)
#endif
#define FOPEN_MAX	_NFILE
#define FILENAME_MAX	64
#define L_tmpnam	50
#define TMP_MAX		1000
#define P_tmpdir	""
#define L_ctermid	9
#define SEEK_SET	0
#define SEEK_CUR	1
#define SEEK_END	2
#define stdin		(&_iob[0])
#define stdout		(&_iob[1])
#define stderr		(&_iob[2])
#define _bufend(p)	_bufendtab[(p)->_file]
#define _bufsiz(p)	(_bufend(p) - (p)->_base)
#define getc(p)		(--(p)->_cnt < 0 ? _filbuf(p) : (int) *(p)->_ptr++)
#define putc(x, p)	(--(p)->_cnt < 0 ? \
			_flsbuf((unsigned char) (x), (p)) : \
			(int) (*(p)->_ptr++ = (unsigned char) (x)))
#define getchar()	getc(stdin)
#define putchar(x)	putc((x), stdout)
#define clearerr(p)	((void) ((p)->_flag &= ~(_IOERR | _IOEOF)))
#define feof(p)		((p)->_flag & _IOEOF)
#define ferror(p)	((p)->_flag & _IOERR)
#define fileno(p)	(p)->_file
extern FILE	_iob[_NFILE];
extern unsigned char *_bufendtab[];
int _filbuf(FILE *f);
int _flsbuf(unsigned char c, FILE *f);
FILE *fopen(const char *name, const char *mode);
FILE *freopen(const char *name, const char *mode, FILE *f);
FILE *fdopen(int fd, const char *mode);
FILE *tmpfile(void);
char *tmpnam(char *s);
char *tempnam(const char *dir, const char *pfx);
int fclose(FILE *f);
int fflush(FILE *f);
int remove(const char *name);
int rename(const char *from, const char *to);
void setbuf(FILE *f, char *buf);
int setvbuf(FILE *f, char *buf, int mode, size_t size);
int fprintf(FILE *f, const char *fmt, ...);
int printf(const char *fmt, ...);
int sprintf(char *s, const char *fmt, ...);
int vfprintf(FILE *f, const char *fmt, int *ap);	/* ap: a va_list is an int * (see stdarg.h) */
int vprintf(const char *fmt, int *ap);
int vsprintf(char *s, const char *fmt, int *ap);
int snprintf(char *s, size_t n, const char *fmt, ...);
int vsnprintf(char *s, size_t n, const char *fmt, int *ap);
int fscanf(FILE *f, const char *fmt, ...);
int scanf(const char *fmt, ...);
int sscanf(const char *s, const char *fmt, ...);
int fgetc(FILE *f);
char *fgets(char *s, int n, FILE *f);
int fputc(int c, FILE *f);
int fputs(const char *s, FILE *f);
char *gets(char *s);
int puts(const char *s);
int ungetc(int c, FILE *f);
int getw(FILE *f);
int putw(int w, FILE *f);
size_t fread(void *buf, size_t size, size_t n, FILE *f);
size_t fwrite(const void *buf, size_t size, size_t n, FILE *f);
int fgetpos(FILE *f, fpos_t *pos);
int fsetpos(FILE *f, const fpos_t *pos);
int fseek(FILE *f, long off, int whence);
long ftell(FILE *f);
void rewind(FILE *f);
void perror(const char *s);
char *ctermid(char *s);
#endif
