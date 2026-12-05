/* tnam -- does clib's tmpnam() still build the full name?
   tmpnam does:  strcpy(p, P_tmpdir="")  then  strcat(p, seed2)  then
   strcat(p, "XXXXXX")  then mktemp(p).
   With the aopt R10 leak the FIRST strcat gets the string pool's word
   address as its destination instead of p, so the seed prefix is lost and
   the name comes out 6 chars instead of 9 -- and the pool address is
   written to at pool/4, which is what corrupts the loaded modules. */
#include <stdio.h>
#include <string.h>

int main(void)
{
 char b1[60], b2[60];

 tmpnam(b1);
 printf("N1=[%s] len=%d\n", b1, (int)strlen(b1));
 tmpnam(b2);
 printf("N2=[%s] len=%d\n", b2, (int)strlen(b2));
 if (strlen(b1) == 9 && strlen(b2) == 9 && b1[0] == 'a' && b2[0] == 'b')
  printf("TNAM: ALL PASS\n");
 else
  printf("TNAM: FAIL (seed prefix lost -> strcat wrote somewhere else)\n");
 return 0;
}
