/* ginit -- do initialized globals of every flavour arrive intact? */
#include <stdio.h>
int a = 1;
static int b = 0;
int c = 0;
int d = -1;
int e;
static int arr[2];
static char name[24];
int main(void)
{
	printf("GINIT a=%d b=%d c=%d d=%d e=%d arr=%d name=%d\n", a, b, c, d, e, arr[1], name[3]);
	return 0;
}
