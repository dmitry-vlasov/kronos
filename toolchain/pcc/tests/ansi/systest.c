/* systest -- the bridge's system(): run an OS command from a C program.
   Needs the 2026-08 bridge (Execute.run_task in bridge/c_run.m); with the
   old stub every call returns -1 and the first check fails.
   metamath-exe's issue129/underscores tests need exactly this. */
#include <stdio.h>
#include <stdlib.h>

int main(void)
{
    int r, fail = 0;
    FILE *f;

    printf("SYSTEST\n");

    r = system((char *)0);
    printf("  system(NULL) = %d\n", r);
    if (r == 0) { printf("  FAIL: no command processor reported\n"); fail = 1; }

    f = fopen("systmp.txt", "w");
    if (f == 0) { printf("  FAIL: cannot create systmp.txt\n"); return 1; }
    fprintf(f, "hello from systest\n");
    fclose(f);

    r = system("cat systmp.txt");        /* prints the line above */
    printf("  system(\"cat systmp.txt\") = %d\n", r);
    if (r != 0) { printf("  FAIL: cat returned %d\n", r); fail = 1; }

    r = system("nosuchcommandatall");
    printf("  system(\"nosuchcommandatall\") = %d\n", r);
    if (r == 0) { printf("  FAIL: a missing command reported success\n"); fail = 1; }

    remove("systmp.txt");
    printf("SYSTEST: %s\n", fail ? "FAILED" : "ALL PASS");
    return fail;
}
