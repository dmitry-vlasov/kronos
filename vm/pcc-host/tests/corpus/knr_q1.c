char *cp; int *ip; h(){ cp = (char*)ip; ip = (int*)cp; return *cp + cp[3] + ip[3]; }
