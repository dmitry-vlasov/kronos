int (*fp)(); int g(){ return (*fp)(1) + fp(2); }
