function init_cpu_test return ram_type is
    variable temp : ram_type := (others => (others => '0'));
begin
    -- Simple CPU execution test
    temp(0) := X"00314310";
    temp(1) := X"01315010";
    temp(2) := X"02315510";
    temp(3) := X"03312110";
    temp(4) := X"87878787";
    return temp;
end function;