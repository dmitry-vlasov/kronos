/* strmat -- char matrices initialised with strings whose rows are not whole
   words (DOOM's gammamsg[5][26]), next to aligned ones; struct members */
#include <stdio.h>
#include <string.h>
char g26[5][26] = { "Gamma correction OFF", "Gamma correction level 1", "x", "", "level 4" };
char g3[3][3] = { "ab", "cd", "e" };
char g6[3][6] = { "ab", "cde", "fghij" };
char g4[2][4] = { "abc", "def" };
static char s9[2][9] = { "12345678", "abc" };
struct rec { char name[9]; int n; char tag[3]; } recs[2] = { { "SHOTGUN", 7, "ab" }, { "PLASMA", 9, "c" } };
char after[4] = "end";
char exact[3][8] = { "abc", "spida1d1", "x" };   /* ANSI: an exact fit drops the NUL */
char ex5[2][5] = { "abcde", "fg" };
typedef enum { no, yes } boolean;
boolean flag;
static int bad;
static void chk(const char *got, const char *want, const char *what)
{
	if (strcmp(got, want) != 0) { printf("FAIL %s: '%s' want '%s'\n", what, got, want); bad++; }
}
int main(void)
{
	int i;
	chk(g26[0], "Gamma correction OFF", "g26[0]"); chk(g26[1], "Gamma correction level 1", "g26[1]");
	chk(g26[2], "x", "g26[2]"); chk(g26[3], "", "g26[3]"); chk(g26[4], "level 4", "g26[4]");
	chk(g3[0], "ab", "g3[0]"); chk(g3[1], "cd", "g3[1]"); chk(g3[2], "e", "g3[2]");
	chk(g6[0], "ab", "g6[0]"); chk(g6[1], "cde", "g6[1]"); chk(g6[2], "fghij", "g6[2]");
	chk(g4[0], "abc", "g4[0]"); chk(g4[1], "def", "g4[1]");
	chk(s9[0], "12345678", "s9[0]"); chk(s9[1], "abc", "s9[1]");
	chk(recs[0].name, "SHOTGUN", "recs[0].name"); chk(recs[1].name, "PLASMA", "recs[1].name");
	chk(recs[0].tag, "ab", "recs[0].tag"); chk(recs[1].tag, "c", "recs[1].tag");
	if (recs[0].n != 7 || recs[1].n != 9) { printf("FAIL recs n %d %d\n", recs[0].n, recs[1].n); bad++; }
	chk(after, "end", "after");
	for (i = 0; i < 26; i++) if (i >= 8 && g26[4][i] != 0) { printf("FAIL g26[4][%d]=%d\n", i, g26[4][i]); bad++; break; }
	if (memcmp(exact[1], "spida1d1", 8) != 0) { printf("FAIL exact[1]\n"); bad++; }
	chk(exact[0], "abc", "exact[0]"); chk(exact[2], "x", "exact[2]");
	if (memcmp(ex5[0], "abcde", 5) != 0) { printf("FAIL ex5[0]\n"); bad++; }
	chk(ex5[1], "fg", "ex5[1]");
	{
		char loc[4][6] = { "one", "two", "three", "fours!" };   /* auto, like d_main's name[23][8] */
		chk(loc[0], "one", "loc[0]"); chk(loc[1], "two", "loc[1]"); chk(loc[2], "three", "loc[2]");
		if (memcmp(loc[3], "fours!", 6) != 0) { printf("FAIL loc[3]\n"); bad++; }
	}
	flag = no; flag ^= 1; if (flag != yes) { printf("FAIL enum ^=\n"); bad++; }
	flag += 0; flag |= 1; if (flag != yes) { printf("FAIL enum |=\n"); bad++; }
	printf(bad ? "STRMAT FAIL %d\n" : "STRMAT PASS\n", bad);
	return 0;
}
