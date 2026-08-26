/* ftest -- the stdio file primitives ANSI programs lean on: fopen "rb",
   fseek SEEK_END, ftell, rewind, fread, fgets, fgetc, feof, fclose */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(int argc, char *argv[])
{
	FILE *f;
	long size, n, lines = 0;
	char *buf, line[200];
	const char *name = argc > 1 ? argv[1] : "anatomy.mm";
	f = fopen(name, "rb");
	if (!f) { printf("FTEST: cannot open %s\n", name); return 1; }
	printf("A fseek(SEEK_END)=%d\n", fseek(f, 0, SEEK_END));
	size = ftell(f);
	printf("B ftell=%ld\n", size);
	rewind(f);
	printf("C ftell after rewind=%ld\n", ftell(f));
	buf = malloc(size + 10);
	n = fread(buf, 1, size, f);
	printf("D fread=%ld first=%c last=%c\n", n, buf[0], buf[n - 1]);
	fclose(f);
	f = fopen(name, "r");
	while (fgets(line, sizeof line, f)) lines++;
	printf("E fgets lines=%ld feof=%d\n", lines, feof(f) != 0);
	fseek(f, 5, SEEK_SET);
	printf("F fgetc at 5=%c ftell=%ld\n", fgetc(f), ftell(f));
	fclose(f);
	printf("FTEST DONE\n");
	return 0;
}
