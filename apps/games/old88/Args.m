IMPLEMENTATION MODULE Args; (* 2026-11-25 *)
IMPORT arg: tskArgs;
PROCEDURE Num?(VAR n: INTEGER): BOOLEAN;
  VAR i,j,v: INTEGER; ok: BOOLEAN;
BEGIN
  FOR i:=0 TO HIGH(arg.words) DO
    v:=0; ok:=HIGH(arg.words[i])>=0; j:=0;
    WHILE ok & (j<=HIGH(arg.words[i])) & (arg.words[i][j]#0c) DO
      IF (arg.words[i][j]>='0') & (arg.words[i][j]<='9') THEN v:=v*10+ORD(arg.words[i][j])-ORD('0')
      ELSE ok:=FALSE END;
      INC(j)
    END;
    IF ok & (j>0) THEN n:=v; RETURN FALSE END
  END;
  RETURN TRUE
END Num?;
END Args.
