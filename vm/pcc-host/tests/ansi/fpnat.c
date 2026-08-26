/* fpnat -- native text<->float conversions (the compiler prints FCONs with %e
   and the assembler reads them with %f) */
#include <stdio.h>
#include <stdlib.h>
int main(void)
{
	double d = atof("7.9"), e = atof("2.5"), g = atof("3");
	float f;
	printf("A %d %d %d\n", (int)(d * 10), (int)(e * 10), (int)g);
	printf("B %e | %e | %e\n", d, 3.0, 7.9);
	printf("C %f | %f\n", e, 7.9);
	sscanf("7.900000000000000355e+00", "%f", &f);
	printf("D %d\n", (int)(f * 10));
	sscanf("2.5", "%f", &f);
	printf("E %d\n", (int)(f * 10));
	d = strtod("0.25", (char **)0);
	printf("F %d\n", (int)(d * 100));
	printf("G %.9e | %.9e | %.9e\n", 7.9, 3.0, 0.1);
	return 0;
}
