#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
int main(void) {
  FILE *f; int r;
  f = fopen("t1.txt", "w"); fprintf(f, "hello\n"); fclose(f);
  r = remove("t1.txt"); printf("remove closed t1.txt -> %d errno=%d\n", r, errno);
  f = fopen("t1.txt", "r"); printf("reopen after remove -> %s\n", f ? "EXISTS (remove failed)" : "gone");
  if (f) fclose(f);
  f = fopen("t2.txt", "w"); fprintf(f, "abc\n"); fclose(f);
  r = rename("t2.txt", "t3.txt"); printf("rename t2->t3 -> %d errno=%d\n", r, errno);
  f = fopen("t3.txt", "r"); printf("t3.txt -> %s\n", f ? "exists" : "missing"); if (f) fclose(f);
  f = fopen("t4.txt", "w"); fprintf(f, "x\n"); fflush(f);
  r = remove("t4.txt"); printf("remove OPEN t4.txt -> %d errno=%d\n", r, errno); fclose(f);
  f = fopen("t4.txt", "r"); printf("t4 after close -> %s\n", f ? "exists" : "gone"); if (f) fclose(f);
  return 0;
}
