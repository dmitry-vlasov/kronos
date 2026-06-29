function init_hello_test return ram_type is
    variable temp : ram_type := (others => (others => '0'));
begin
    -- Simple test: LIB 'H', LIB 'E', LIB 'L', LIB 'L', LIB 'O', IDLE
    -- This proves CPU is fetching and executing instructions
    temp(0) := X"45104810";
    temp(1) := X"4C104C10";
    temp(2) := X"87874F10";
    temp(3) := X"00008787";
    return temp;
end function;