struct s { char name[8]; short n; }; struct s v; int sz = sizeof(struct s); w(){ return v.name[3] + v.n; }
