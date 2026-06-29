// LCD Text Display for 240x135 SPI LCD
// Displays 30 columns x 16 rows of text (8x8 characters)
// Reads from text buffer and displays on LCD

module lcd_text_display(
    input clk,           // 27 MHz
    input resetn,

    // Text buffer interface (from VHDL)
    input [7:0] text_data,      // Character to display
    input text_wr,              // Write strobe
    input [9:0] text_addr,      // Address (0-479 for 30x16)

    // LCD SPI interface
    output lcd_resetn,
    output lcd_clk,
    output lcd_cs,
    output lcd_rs,
    output lcd_data
);

// Text buffer: 30 columns x 16 rows = 480 characters
reg [7:0] text_buffer [0:479];

// Initialize text buffer with spaces
integer k;
initial begin
    for (k = 0; k < 480; k = k + 1) begin
        text_buffer[k] = 8'h20; // Space character
    end
end

// Write to text buffer
always @(posedge clk) begin
    if (text_wr) begin
        text_buffer[text_addr] <= text_data;
    end
end

// Simple 8x8 font ROM (ASCII 32-127) - flattened to 1D array for better synthesis
// Array holds: character_index * 8 + row_number
// Total: 96 characters * 8 rows = 768 bytes
reg [7:0] font_rom [0:767];

integer i;
initial begin
    // Initialize all to zeros (blank)
    for (i = 0; i < 768; i = i + 1) begin
        font_rom[i] = 8'h00;
    end

    // Space (ASCII 32, index 0) - already blank

    // Letter 'A' (ASCII 65, index 33) - offset 33*8 = 264
    font_rom[264] = 8'b00111000;
    font_rom[265] = 8'b01000100;
    font_rom[266] = 8'b10000010;
    font_rom[267] = 8'b10000010;
    font_rom[268] = 8'b11111110;
    font_rom[269] = 8'b10000010;
    font_rom[270] = 8'b10000010;
    font_rom[271] = 8'b10000010;

    // Letter 'B' (ASCII 66, index 34) - offset 34*8 = 272
    font_rom[272] = 8'b11111100;
    font_rom[273] = 8'b10000010;
    font_rom[274] = 8'b10000010;
    font_rom[275] = 8'b11111100;
    font_rom[276] = 8'b10000010;
    font_rom[277] = 8'b10000010;
    font_rom[278] = 8'b10000010;
    font_rom[279] = 8'b11111100;

    // Letter 'C' (ASCII 67, index 35) - offset 35*8 = 280
    font_rom[280] = 8'b00111100;
    font_rom[281] = 8'b01000010;
    font_rom[282] = 8'b10000000;
    font_rom[283] = 8'b10000000;
    font_rom[284] = 8'b10000000;
    font_rom[285] = 8'b10000000;
    font_rom[286] = 8'b01000010;
    font_rom[287] = 8'b00111100;

    // Letter 'K' (ASCII 75, index 43) - offset 43*8 = 344
    font_rom[344] = 8'b10000010;
    font_rom[345] = 8'b10000100;
    font_rom[346] = 8'b10001000;
    font_rom[347] = 8'b10010000;
    font_rom[348] = 8'b11100000;
    font_rom[349] = 8'b10010000;
    font_rom[350] = 8'b10001000;
    font_rom[351] = 8'b10000100;

    // Letter 'P' (ASCII 80, index 48) - offset 48*8 = 384
    font_rom[384] = 8'b11111100;
    font_rom[385] = 8'b10000010;
    font_rom[386] = 8'b10000010;
    font_rom[387] = 8'b11111100;
    font_rom[388] = 8'b10000000;
    font_rom[389] = 8'b10000000;
    font_rom[390] = 8'b10000000;
    font_rom[391] = 8'b10000000;

    // Letter 'R' (ASCII 82, index 50) - offset 50*8 = 400
    font_rom[400] = 8'b11111100;
    font_rom[401] = 8'b10000010;
    font_rom[402] = 8'b10000010;
    font_rom[403] = 8'b11111100;
    font_rom[404] = 8'b10010000;
    font_rom[405] = 8'b10001000;
    font_rom[406] = 8'b10000100;
    font_rom[407] = 8'b10000010;

    // Letter 'U' (ASCII 85, index 53) - offset 53*8 = 424
    font_rom[424] = 8'b10000010;
    font_rom[425] = 8'b10000010;
    font_rom[426] = 8'b10000010;
    font_rom[427] = 8'b10000010;
    font_rom[428] = 8'b10000010;
    font_rom[429] = 8'b10000010;
    font_rom[430] = 8'b01000100;
    font_rom[431] = 8'b00111000;

    // '>' (ASCII 62, index 30) - offset 30*8 = 240
    font_rom[240] = 8'b01000000;
    font_rom[241] = 8'b00100000;
    font_rom[242] = 8'b00010000;
    font_rom[243] = 8'b00001000;
    font_rom[244] = 8'b00010000;
    font_rom[245] = 8'b00100000;
    font_rom[246] = 8'b01000000;
    font_rom[247] = 8'b00000000;

    // '<' (ASCII 60, index 28) - offset 28*8 = 224
    font_rom[224] = 8'b00000010;
    font_rom[225] = 8'b00000100;
    font_rom[226] = 8'b00001000;
    font_rom[227] = 8'b00010000;
    font_rom[228] = 8'b00001000;
    font_rom[229] = 8'b00000100;
    font_rom[230] = 8'b00000010;
    font_rom[231] = 8'b00000000;

    // Letter 'D' (ASCII 68, index 36) - offset 36*8 = 288
    font_rom[288] = 8'b11111000;
    font_rom[289] = 8'b10000100;
    font_rom[290] = 8'b10000010;
    font_rom[291] = 8'b10000010;
    font_rom[292] = 8'b10000010;
    font_rom[293] = 8'b10000010;
    font_rom[294] = 8'b10000100;
    font_rom[295] = 8'b11111000;

    // Letter 'E' (ASCII 69, index 37) - offset 37*8 = 296
    font_rom[296] = 8'b11111110;
    font_rom[297] = 8'b10000000;
    font_rom[298] = 8'b10000000;
    font_rom[299] = 8'b11111100;
    font_rom[300] = 8'b10000000;
    font_rom[301] = 8'b10000000;
    font_rom[302] = 8'b10000000;
    font_rom[303] = 8'b11111110;

    // Letter 'F' (ASCII 70, index 38) - offset 38*8 = 304
    font_rom[304] = 8'b11111110;
    font_rom[305] = 8'b10000000;
    font_rom[306] = 8'b10000000;
    font_rom[307] = 8'b11111100;
    font_rom[308] = 8'b10000000;
    font_rom[309] = 8'b10000000;
    font_rom[310] = 8'b10000000;
    font_rom[311] = 8'b10000000;

    // Letter 'G' (ASCII 71, index 39) - offset 39*8 = 312
    font_rom[312] = 8'b00111100;
    font_rom[313] = 8'b01000010;
    font_rom[314] = 8'b10000000;
    font_rom[315] = 8'b10000000;
    font_rom[316] = 8'b10001110;
    font_rom[317] = 8'b10000010;
    font_rom[318] = 8'b01000010;
    font_rom[319] = 8'b00111100;

    // Letter 'H' (ASCII 72, index 40) - offset 40*8 = 320
    font_rom[320] = 8'b10000010;
    font_rom[321] = 8'b10000010;
    font_rom[322] = 8'b10000010;
    font_rom[323] = 8'b11111110;
    font_rom[324] = 8'b10000010;
    font_rom[325] = 8'b10000010;
    font_rom[326] = 8'b10000010;
    font_rom[327] = 8'b10000010;

    // Letter 'I' (ASCII 73, index 41) - offset 41*8 = 328
    font_rom[328] = 8'b01111100;
    font_rom[329] = 8'b00010000;
    font_rom[330] = 8'b00010000;
    font_rom[331] = 8'b00010000;
    font_rom[332] = 8'b00010000;
    font_rom[333] = 8'b00010000;
    font_rom[334] = 8'b00010000;
    font_rom[335] = 8'b01111100;

    // Letter 'J' (ASCII 74, index 42) - offset 42*8 = 336
    font_rom[336] = 8'b00111110;
    font_rom[337] = 8'b00001000;
    font_rom[338] = 8'b00001000;
    font_rom[339] = 8'b00001000;
    font_rom[340] = 8'b00001000;
    font_rom[341] = 8'b10001000;
    font_rom[342] = 8'b10001000;
    font_rom[343] = 8'b01110000;

    // Letter 'L' (ASCII 76, index 44) - offset 44*8 = 352
    font_rom[352] = 8'b10000000;
    font_rom[353] = 8'b10000000;
    font_rom[354] = 8'b10000000;
    font_rom[355] = 8'b10000000;
    font_rom[356] = 8'b10000000;
    font_rom[357] = 8'b10000000;
    font_rom[358] = 8'b10000000;
    font_rom[359] = 8'b11111110;

    // Letter 'M' (ASCII 77, index 45) - offset 45*8 = 360
    font_rom[360] = 8'b10000010;
    font_rom[361] = 8'b11000110;
    font_rom[362] = 8'b10101010;
    font_rom[363] = 8'b10010010;
    font_rom[364] = 8'b10000010;
    font_rom[365] = 8'b10000010;
    font_rom[366] = 8'b10000010;
    font_rom[367] = 8'b10000010;

    // Letter 'N' (ASCII 78, index 46) - offset 46*8 = 368
    font_rom[368] = 8'b10000010;
    font_rom[369] = 8'b11000010;
    font_rom[370] = 8'b10100010;
    font_rom[371] = 8'b10010010;
    font_rom[372] = 8'b10001010;
    font_rom[373] = 8'b10000110;
    font_rom[374] = 8'b10000010;
    font_rom[375] = 8'b10000010;

    // Letter 'O' (ASCII 79, index 47) - offset 47*8 = 376
    font_rom[376] = 8'b00111100;
    font_rom[377] = 8'b01000010;
    font_rom[378] = 8'b10000001;
    font_rom[379] = 8'b10000001;
    font_rom[380] = 8'b10000001;
    font_rom[381] = 8'b10000001;
    font_rom[382] = 8'b01000010;
    font_rom[383] = 8'b00111100;

    // Letter 'Q' (ASCII 81, index 49) - offset 49*8 = 392
    font_rom[392] = 8'b00111100;
    font_rom[393] = 8'b01000010;
    font_rom[394] = 8'b10000001;
    font_rom[395] = 8'b10000001;
    font_rom[396] = 8'b10001001;
    font_rom[397] = 8'b10000101;
    font_rom[398] = 8'b01000010;
    font_rom[399] = 8'b00111101;

    // Letter 'R' (ASCII 82, index 50) - offset 50*8 = 400
    font_rom[400] = 8'b11111100;
    font_rom[401] = 8'b10000010;
    font_rom[402] = 8'b10000010;
    font_rom[403] = 8'b11111100;
    font_rom[404] = 8'b10010000;
    font_rom[405] = 8'b10001000;
    font_rom[406] = 8'b10000100;
    font_rom[407] = 8'b10000010;

    // Letter 'S' (ASCII 83, index 51) - offset 51*8 = 408
    font_rom[408] = 8'b01111100;
    font_rom[409] = 8'b10000010;
    font_rom[410] = 8'b10000000;
    font_rom[411] = 8'b01111100;
    font_rom[412] = 8'b00000010;
    font_rom[413] = 8'b00000010;
    font_rom[414] = 8'b10000010;
    font_rom[415] = 8'b01111100;

    // Letter 'T' (ASCII 84, index 52) - offset 52*8 = 416
    font_rom[416] = 8'b11111110;
    font_rom[417] = 8'b00010000;
    font_rom[418] = 8'b00010000;
    font_rom[419] = 8'b00010000;
    font_rom[420] = 8'b00010000;
    font_rom[421] = 8'b00010000;
    font_rom[422] = 8'b00010000;
    font_rom[423] = 8'b00010000;

    // Letter 'V' (ASCII 86, index 54) - offset 54*8 = 432
    font_rom[432] = 8'b10000010;
    font_rom[433] = 8'b10000010;
    font_rom[434] = 8'b10000010;
    font_rom[435] = 8'b10000010;
    font_rom[436] = 8'b01000100;
    font_rom[437] = 8'b01000100;
    font_rom[438] = 8'b00101000;
    font_rom[439] = 8'b00010000;

    // Letter 'W' (ASCII 87, index 55) - offset 55*8 = 440
    font_rom[440] = 8'b10000001;
    font_rom[441] = 8'b10000001;
    font_rom[442] = 8'b10000001;
    font_rom[443] = 8'b10010001;
    font_rom[444] = 8'b10101001;
    font_rom[445] = 8'b11000011;
    font_rom[446] = 8'b10000001;
    font_rom[447] = 8'b10000001;

    // Letter 'X' (ASCII 88, index 56) - offset 56*8 = 448
    font_rom[448] = 8'b10000010;
    font_rom[449] = 8'b01000100;
    font_rom[450] = 8'b00101000;
    font_rom[451] = 8'b00010000;
    font_rom[452] = 8'b00010000;
    font_rom[453] = 8'b00101000;
    font_rom[454] = 8'b01000100;
    font_rom[455] = 8'b10000010;

    // Letter 'Y' (ASCII 89, index 57) - offset 57*8 = 456
    font_rom[456] = 8'b10000010;
    font_rom[457] = 8'b01000100;
    font_rom[458] = 8'b00101000;
    font_rom[459] = 8'b00010000;
    font_rom[460] = 8'b00010000;
    font_rom[461] = 8'b00010000;
    font_rom[462] = 8'b00010000;
    font_rom[463] = 8'b00010000;

    // Letter 'Z' (ASCII 90, index 58) - offset 58*8 = 464
    font_rom[464] = 8'b11111110;
    font_rom[465] = 8'b00000010;
    font_rom[466] = 8'b00000100;
    font_rom[467] = 8'b00001000;
    font_rom[468] = 8'b00010000;
    font_rom[469] = 8'b00100000;
    font_rom[470] = 8'b01000000;
    font_rom[471] = 8'b11111110;

    // Letter 'a' (ASCII 97, index 65) - offset 65*8 = 520
    font_rom[520] = 8'b00000000;
    font_rom[521] = 8'b00000000;
    font_rom[522] = 8'b01111100;
    font_rom[523] = 8'b00000010;
    font_rom[524] = 8'b01111110;
    font_rom[525] = 8'b10000010;
    font_rom[526] = 8'b10000010;
    font_rom[527] = 8'b01111110;

    // Letter 'd' (ASCII 100, index 68) - offset 68*8 = 544
    font_rom[544] = 8'b00000010;
    font_rom[545] = 8'b00000010;
    font_rom[546] = 8'b00000010;
    font_rom[547] = 8'b01111110;
    font_rom[548] = 8'b10000010;
    font_rom[549] = 8'b10000010;
    font_rom[550] = 8'b10000010;
    font_rom[551] = 8'b01111110;

    // Letter 'e' (ASCII 101, index 69) - offset 69*8 = 552
    font_rom[552] = 8'b00000000;
    font_rom[553] = 8'b00000000;
    font_rom[554] = 8'b01111100;
    font_rom[555] = 8'b10000010;
    font_rom[556] = 8'b11111110;
    font_rom[557] = 8'b10000000;
    font_rom[558] = 8'b10000010;
    font_rom[559] = 8'b01111100;

    // Letter 'n' (ASCII 110, index 78) - offset 78*8 = 624
    font_rom[624] = 8'b00000000;
    font_rom[625] = 8'b00000000;
    font_rom[626] = 8'b10111100;
    font_rom[627] = 8'b11000010;
    font_rom[628] = 8'b10000010;
    font_rom[629] = 8'b10000010;
    font_rom[630] = 8'b10000010;
    font_rom[631] = 8'b10000010;

    // Letter 'o' (ASCII 111, index 79) - offset 79*8 = 632
    font_rom[632] = 8'b00000000;
    font_rom[633] = 8'b00000000;
    font_rom[634] = 8'b01111100;
    font_rom[635] = 8'b10000010;
    font_rom[636] = 8'b10000010;
    font_rom[637] = 8'b10000010;
    font_rom[638] = 8'b10000010;
    font_rom[639] = 8'b01111100;

    // Letter 'r' (ASCII 114, index 82) - offset 82*8 = 656
    font_rom[656] = 8'b00000000;
    font_rom[657] = 8'b00000000;
    font_rom[658] = 8'b10111100;
    font_rom[659] = 8'b11000010;
    font_rom[660] = 8'b10000000;
    font_rom[661] = 8'b10000000;
    font_rom[662] = 8'b10000000;
    font_rom[663] = 8'b10000000;

    // Letter 's' (ASCII 115, index 83) - offset 83*8 = 664
    font_rom[664] = 8'b00000000;
    font_rom[665] = 8'b00000000;
    font_rom[666] = 8'b01111110;
    font_rom[667] = 8'b10000000;
    font_rom[668] = 8'b01111100;
    font_rom[669] = 8'b00000010;
    font_rom[670] = 8'b10000010;
    font_rom[671] = 8'b01111100;

    // Letter 'y' (ASCII 121, index 89) - offset 89*8 = 712
    font_rom[712] = 8'b00000000;
    font_rom[713] = 8'b00000000;
    font_rom[714] = 8'b10000010;
    font_rom[715] = 8'b10000010;
    font_rom[716] = 8'b10000010;
    font_rom[717] = 8'b01111110;
    font_rom[718] = 8'b00000010;
    font_rom[719] = 8'b01111100;

    // '!' (ASCII 33, index 1) - offset 1*8 = 8
    font_rom[8]  = 8'b00010000;
    font_rom[9]  = 8'b00010000;
    font_rom[10] = 8'b00010000;
    font_rom[11] = 8'b00010000;
    font_rom[12] = 8'b00010000;
    font_rom[13] = 8'b00000000;
    font_rom[14] = 8'b00000000;
    font_rom[15] = 8'b00010000;

    // '"' (ASCII 34, index 2) - offset 2*8 = 16
    font_rom[16] = 8'b01100110;
    font_rom[17] = 8'b01100110;
    font_rom[18] = 8'b01100110;
    font_rom[19] = 8'b00000000;
    font_rom[20] = 8'b00000000;
    font_rom[21] = 8'b00000000;
    font_rom[22] = 8'b00000000;
    font_rom[23] = 8'b00000000;

    // '#' (ASCII 35, index 3) - offset 3*8 = 24
    font_rom[24] = 8'b00100100;
    font_rom[25] = 8'b00100100;
    font_rom[26] = 8'b01111110;
    font_rom[27] = 8'b00100100;
    font_rom[28] = 8'b01111110;
    font_rom[29] = 8'b00100100;
    font_rom[30] = 8'b00100100;
    font_rom[31] = 8'b00000000;

    // '$' (ASCII 36, index 4) - offset 4*8 = 32
    font_rom[32] = 8'b00010000;
    font_rom[33] = 8'b01111100;
    font_rom[34] = 8'b10010000;
    font_rom[35] = 8'b01111000;
    font_rom[36] = 8'b00010010;
    font_rom[37] = 8'b10010010;
    font_rom[38] = 8'b01111100;
    font_rom[39] = 8'b00010000;

    // '%' (ASCII 37, index 5) - offset 5*8 = 40
    font_rom[40] = 8'b01100010;
    font_rom[41] = 8'b10010100;
    font_rom[42] = 8'b01101000;
    font_rom[43] = 8'b00010000;
    font_rom[44] = 8'b00101100;
    font_rom[45] = 8'b01010010;
    font_rom[46] = 8'b10001100;
    font_rom[47] = 8'b00000000;

    // '&' (ASCII 38, index 6) - offset 6*8 = 48
    font_rom[48] = 8'b00110000;
    font_rom[49] = 8'b01001000;
    font_rom[50] = 8'b01001000;
    font_rom[51] = 8'b00110000;
    font_rom[52] = 8'b01010010;
    font_rom[53] = 8'b10001010;
    font_rom[54] = 8'b10000100;
    font_rom[55] = 8'b01111010;

    // ''' (ASCII 39, index 7) - offset 7*8 = 56
    font_rom[56] = 8'b00011000;
    font_rom[57] = 8'b00011000;
    font_rom[58] = 8'b00011000;
    font_rom[59] = 8'b00000000;
    font_rom[60] = 8'b00000000;
    font_rom[61] = 8'b00000000;
    font_rom[62] = 8'b00000000;
    font_rom[63] = 8'b00000000;

    // '(' (ASCII 40, index 8) - offset 8*8 = 64
    font_rom[64] = 8'b00001000;
    font_rom[65] = 8'b00010000;
    font_rom[66] = 8'b00100000;
    font_rom[67] = 8'b00100000;
    font_rom[68] = 8'b00100000;
    font_rom[69] = 8'b00100000;
    font_rom[70] = 8'b00010000;
    font_rom[71] = 8'b00001000;

    // ')' (ASCII 41, index 9) - offset 9*8 = 72
    font_rom[72] = 8'b00100000;
    font_rom[73] = 8'b00010000;
    font_rom[74] = 8'b00001000;
    font_rom[75] = 8'b00001000;
    font_rom[76] = 8'b00001000;
    font_rom[77] = 8'b00001000;
    font_rom[78] = 8'b00010000;
    font_rom[79] = 8'b00100000;

    // '*' (ASCII 42, index 10) - offset 10*8 = 80
    font_rom[80] = 8'b00000000;
    font_rom[81] = 8'b00100100;
    font_rom[82] = 8'b00011000;
    font_rom[83] = 8'b01111110;
    font_rom[84] = 8'b00011000;
    font_rom[85] = 8'b00100100;
    font_rom[86] = 8'b00000000;
    font_rom[87] = 8'b00000000;

    // '+' (ASCII 43, index 11) - offset 11*8 = 88
    font_rom[88] = 8'b00000000;
    font_rom[89] = 8'b00010000;
    font_rom[90] = 8'b00010000;
    font_rom[91] = 8'b01111100;
    font_rom[92] = 8'b00010000;
    font_rom[93] = 8'b00010000;
    font_rom[94] = 8'b00000000;
    font_rom[95] = 8'b00000000;

    // ',' (ASCII 44, index 12) - offset 12*8 = 96
    font_rom[96]  = 8'b00000000;
    font_rom[97]  = 8'b00000000;
    font_rom[98]  = 8'b00000000;
    font_rom[99]  = 8'b00000000;
    font_rom[100] = 8'b00000000;
    font_rom[101] = 8'b00011000;
    font_rom[102] = 8'b00011000;
    font_rom[103] = 8'b00110000;

    // '-' (ASCII 45, index 13) - offset 13*8 = 104
    font_rom[104] = 8'b00000000;
    font_rom[105] = 8'b00000000;
    font_rom[106] = 8'b00000000;
    font_rom[107] = 8'b01111100;
    font_rom[108] = 8'b00000000;
    font_rom[109] = 8'b00000000;
    font_rom[110] = 8'b00000000;
    font_rom[111] = 8'b00000000;

    // '.' (ASCII 46, index 14) - offset 14*8 = 112
    font_rom[112] = 8'b00000000;
    font_rom[113] = 8'b00000000;
    font_rom[114] = 8'b00000000;
    font_rom[115] = 8'b00000000;
    font_rom[116] = 8'b00000000;
    font_rom[117] = 8'b00000000;
    font_rom[118] = 8'b00011000;
    font_rom[119] = 8'b00011000;

    // '/' (ASCII 47, index 15) - offset 15*8 = 120
    font_rom[120] = 8'b00000010;
    font_rom[121] = 8'b00000100;
    font_rom[122] = 8'b00001000;
    font_rom[123] = 8'b00010000;
    font_rom[124] = 8'b00100000;
    font_rom[125] = 8'b01000000;
    font_rom[126] = 8'b10000000;
    font_rom[127] = 8'b00000000;

    // '0' (ASCII 48, index 16) - offset 16*8 = 128
    font_rom[128] = 8'b00111000;
    font_rom[129] = 8'b01000100;
    font_rom[130] = 8'b10000110;
    font_rom[131] = 8'b10001010;
    font_rom[132] = 8'b10010010;
    font_rom[133] = 8'b11000010;
    font_rom[134] = 8'b01000100;
    font_rom[135] = 8'b00111000;

    // '1' (ASCII 49, index 17) - offset 17*8 = 136
    font_rom[136] = 8'b00010000;
    font_rom[137] = 8'b00110000;
    font_rom[138] = 8'b01010000;
    font_rom[139] = 8'b00010000;
    font_rom[140] = 8'b00010000;
    font_rom[141] = 8'b00010000;
    font_rom[142] = 8'b00010000;
    font_rom[143] = 8'b01111100;

    // '2' (ASCII 50, index 18) - offset 18*8 = 144
    font_rom[144] = 8'b01111100;
    font_rom[145] = 8'b10000010;
    font_rom[146] = 8'b00000010;
    font_rom[147] = 8'b00001100;
    font_rom[148] = 8'b00110000;
    font_rom[149] = 8'b01000000;
    font_rom[150] = 8'b10000000;
    font_rom[151] = 8'b11111110;

    // '3' (ASCII 51, index 19) - offset 19*8 = 152
    font_rom[152] = 8'b01111100;
    font_rom[153] = 8'b10000010;
    font_rom[154] = 8'b00000010;
    font_rom[155] = 8'b00111100;
    font_rom[156] = 8'b00000010;
    font_rom[157] = 8'b00000010;
    font_rom[158] = 8'b10000010;
    font_rom[159] = 8'b01111100;

    // '4' (ASCII 52, index 20) - offset 20*8 = 160
    font_rom[160] = 8'b00001000;
    font_rom[161] = 8'b00011000;
    font_rom[162] = 8'b00101000;
    font_rom[163] = 8'b01001000;
    font_rom[164] = 8'b10001000;
    font_rom[165] = 8'b11111110;
    font_rom[166] = 8'b00001000;
    font_rom[167] = 8'b00001000;

    // '5' (ASCII 53, index 21) - offset 21*8 = 168
    font_rom[168] = 8'b11111110;
    font_rom[169] = 8'b10000000;
    font_rom[170] = 8'b10000000;
    font_rom[171] = 8'b11111100;
    font_rom[172] = 8'b00000010;
    font_rom[173] = 8'b00000010;
    font_rom[174] = 8'b10000010;
    font_rom[175] = 8'b01111100;

    // '6' (ASCII 54, index 22) - offset 22*8 = 176
    font_rom[176] = 8'b00111100;
    font_rom[177] = 8'b01000000;
    font_rom[178] = 8'b10000000;
    font_rom[179] = 8'b11111100;
    font_rom[180] = 8'b10000010;
    font_rom[181] = 8'b10000010;
    font_rom[182] = 8'b01000100;
    font_rom[183] = 8'b00111000;

    // '7' (ASCII 55, index 23) - offset 23*8 = 184
    font_rom[184] = 8'b11111110;
    font_rom[185] = 8'b00000010;
    font_rom[186] = 8'b00000100;
    font_rom[187] = 8'b00001000;
    font_rom[188] = 8'b00010000;
    font_rom[189] = 8'b00100000;
    font_rom[190] = 8'b00100000;
    font_rom[191] = 8'b00100000;

    // '8' (ASCII 56, index 24) - offset 24*8 = 192
    font_rom[192] = 8'b01111100;
    font_rom[193] = 8'b10000010;
    font_rom[194] = 8'b10000010;
    font_rom[195] = 8'b01111100;
    font_rom[196] = 8'b10000010;
    font_rom[197] = 8'b10000010;
    font_rom[198] = 8'b10000010;
    font_rom[199] = 8'b01111100;

    // '9' (ASCII 57, index 25) - offset 25*8 = 200
    font_rom[200] = 8'b01111100;
    font_rom[201] = 8'b10000010;
    font_rom[202] = 8'b10000010;
    font_rom[203] = 8'b10000010;
    font_rom[204] = 8'b01111110;
    font_rom[205] = 8'b00000010;
    font_rom[206] = 8'b00000100;
    font_rom[207] = 8'b01111000;

    // ':' (ASCII 58, index 26) - offset 26*8 = 208
    font_rom[208] = 8'b00000000;
    font_rom[209] = 8'b00011000;
    font_rom[210] = 8'b00011000;
    font_rom[211] = 8'b00000000;
    font_rom[212] = 8'b00000000;
    font_rom[213] = 8'b00011000;
    font_rom[214] = 8'b00011000;
    font_rom[215] = 8'b00000000;

    // ';' (ASCII 59, index 27) - offset 27*8 = 216
    font_rom[216] = 8'b00000000;
    font_rom[217] = 8'b00011000;
    font_rom[218] = 8'b00011000;
    font_rom[219] = 8'b00000000;
    font_rom[220] = 8'b00000000;
    font_rom[221] = 8'b00011000;
    font_rom[222] = 8'b00011000;
    font_rom[223] = 8'b00110000;

    // '=' (ASCII 61, index 29) - offset 29*8 = 232
    font_rom[232] = 8'b00000000;
    font_rom[233] = 8'b00000000;
    font_rom[234] = 8'b01111100;
    font_rom[235] = 8'b00000000;
    font_rom[236] = 8'b01111100;
    font_rom[237] = 8'b00000000;
    font_rom[238] = 8'b00000000;
    font_rom[239] = 8'b00000000;

    // '?' (ASCII 63, index 31) - offset 31*8 = 248
    font_rom[248] = 8'b01111100;
    font_rom[249] = 8'b10000010;
    font_rom[250] = 8'b00000010;
    font_rom[251] = 8'b00001100;
    font_rom[252] = 8'b00010000;
    font_rom[253] = 8'b00000000;
    font_rom[254] = 8'b00000000;
    font_rom[255] = 8'b00010000;

    // '@' (ASCII 64, index 32) - offset 32*8 = 256
    font_rom[256] = 8'b01111100;
    font_rom[257] = 8'b10000010;
    font_rom[258] = 8'b10011010;
    font_rom[259] = 8'b10101010;
    font_rom[260] = 8'b10101010;
    font_rom[261] = 8'b10011100;
    font_rom[262] = 8'b10000000;
    font_rom[263] = 8'b01111100;

    // '[' (ASCII 91, index 59) - offset 59*8 = 472
    font_rom[472] = 8'b00111100;
    font_rom[473] = 8'b00100000;
    font_rom[474] = 8'b00100000;
    font_rom[475] = 8'b00100000;
    font_rom[476] = 8'b00100000;
    font_rom[477] = 8'b00100000;
    font_rom[478] = 8'b00100000;
    font_rom[479] = 8'b00111100;

    // '\' (ASCII 92, index 60) - offset 60*8 = 480
    font_rom[480] = 8'b10000000;
    font_rom[481] = 8'b01000000;
    font_rom[482] = 8'b00100000;
    font_rom[483] = 8'b00010000;
    font_rom[484] = 8'b00001000;
    font_rom[485] = 8'b00000100;
    font_rom[486] = 8'b00000010;
    font_rom[487] = 8'b00000000;

    // ']' (ASCII 93, index 61) - offset 61*8 = 488
    font_rom[488] = 8'b00111100;
    font_rom[489] = 8'b00000100;
    font_rom[490] = 8'b00000100;
    font_rom[491] = 8'b00000100;
    font_rom[492] = 8'b00000100;
    font_rom[493] = 8'b00000100;
    font_rom[494] = 8'b00000100;
    font_rom[495] = 8'b00111100;

    // '^' (ASCII 94, index 62) - offset 62*8 = 496
    font_rom[496] = 8'b00010000;
    font_rom[497] = 8'b00101000;
    font_rom[498] = 8'b01000100;
    font_rom[499] = 8'b00000000;
    font_rom[500] = 8'b00000000;
    font_rom[501] = 8'b00000000;
    font_rom[502] = 8'b00000000;
    font_rom[503] = 8'b00000000;

    // '_' (ASCII 95, index 63) - offset 63*8 = 504
    font_rom[504] = 8'b00000000;
    font_rom[505] = 8'b00000000;
    font_rom[506] = 8'b00000000;
    font_rom[507] = 8'b00000000;
    font_rom[508] = 8'b00000000;
    font_rom[509] = 8'b00000000;
    font_rom[510] = 8'b00000000;
    font_rom[511] = 8'b11111111;

    // '`' (ASCII 96, index 64) - offset 64*8 = 512
    font_rom[512] = 8'b00110000;
    font_rom[513] = 8'b00011000;
    font_rom[514] = 8'b00001000;
    font_rom[515] = 8'b00000000;
    font_rom[516] = 8'b00000000;
    font_rom[517] = 8'b00000000;
    font_rom[518] = 8'b00000000;
    font_rom[519] = 8'b00000000;

    // Letter 'b' (ASCII 98, index 66) - offset 66*8 = 528
    font_rom[528] = 8'b10000000;
    font_rom[529] = 8'b10000000;
    font_rom[530] = 8'b10000000;
    font_rom[531] = 8'b11111100;
    font_rom[532] = 8'b10000010;
    font_rom[533] = 8'b10000010;
    font_rom[534] = 8'b10000010;
    font_rom[535] = 8'b11111100;

    // Letter 'c' (ASCII 99, index 67) - offset 67*8 = 536
    font_rom[536] = 8'b00000000;
    font_rom[537] = 8'b00000000;
    font_rom[538] = 8'b01111100;
    font_rom[539] = 8'b10000010;
    font_rom[540] = 8'b10000000;
    font_rom[541] = 8'b10000000;
    font_rom[542] = 8'b10000010;
    font_rom[543] = 8'b01111100;

    // Letter 'f' (ASCII 102, index 70) - offset 70*8 = 560
    font_rom[560] = 8'b00011100;
    font_rom[561] = 8'b00100010;
    font_rom[562] = 8'b00100000;
    font_rom[563] = 8'b11111000;
    font_rom[564] = 8'b00100000;
    font_rom[565] = 8'b00100000;
    font_rom[566] = 8'b00100000;
    font_rom[567] = 8'b00100000;

    // Letter 'g' (ASCII 103, index 71) - offset 71*8 = 568
    font_rom[568] = 8'b00000000;
    font_rom[569] = 8'b00000000;
    font_rom[570] = 8'b01111110;
    font_rom[571] = 8'b10000010;
    font_rom[572] = 8'b10000010;
    font_rom[573] = 8'b01111110;
    font_rom[574] = 8'b00000010;
    font_rom[575] = 8'b01111100;

    // Letter 'h' (ASCII 104, index 72) - offset 72*8 = 576
    font_rom[576] = 8'b10000000;
    font_rom[577] = 8'b10000000;
    font_rom[578] = 8'b10000000;
    font_rom[579] = 8'b11111100;
    font_rom[580] = 8'b10000010;
    font_rom[581] = 8'b10000010;
    font_rom[582] = 8'b10000010;
    font_rom[583] = 8'b10000010;

    // Letter 'i' (ASCII 105, index 73) - offset 73*8 = 584
    font_rom[584] = 8'b00010000;
    font_rom[585] = 8'b00000000;
    font_rom[586] = 8'b00000000;
    font_rom[587] = 8'b00110000;
    font_rom[588] = 8'b00010000;
    font_rom[589] = 8'b00010000;
    font_rom[590] = 8'b00010000;
    font_rom[591] = 8'b00111000;

    // Letter 'j' (ASCII 106, index 74) - offset 74*8 = 592
    font_rom[592] = 8'b00001000;
    font_rom[593] = 8'b00000000;
    font_rom[594] = 8'b00000000;
    font_rom[595] = 8'b00011000;
    font_rom[596] = 8'b00001000;
    font_rom[597] = 8'b00001000;
    font_rom[598] = 8'b10001000;
    font_rom[599] = 8'b01110000;

    // Letter 'k' (ASCII 107, index 75) - offset 75*8 = 600
    font_rom[600] = 8'b10000000;
    font_rom[601] = 8'b10000000;
    font_rom[602] = 8'b10000100;
    font_rom[603] = 8'b10001000;
    font_rom[604] = 8'b10110000;
    font_rom[605] = 8'b11001000;
    font_rom[606] = 8'b10000100;
    font_rom[607] = 8'b10000010;

    // Letter 'l' (ASCII 108, index 76) - offset 76*8 = 608
    font_rom[608] = 8'b00110000;
    font_rom[609] = 8'b00010000;
    font_rom[610] = 8'b00010000;
    font_rom[611] = 8'b00010000;
    font_rom[612] = 8'b00010000;
    font_rom[613] = 8'b00010000;
    font_rom[614] = 8'b00010000;
    font_rom[615] = 8'b00111000;

    // Letter 'm' (ASCII 109, index 77) - offset 77*8 = 616
    font_rom[616] = 8'b00000000;
    font_rom[617] = 8'b00000000;
    font_rom[618] = 8'b11010110;
    font_rom[619] = 8'b10101010;
    font_rom[620] = 8'b10101010;
    font_rom[621] = 8'b10101010;
    font_rom[622] = 8'b10000010;
    font_rom[623] = 8'b10000010;

    // Letter 'p' (ASCII 112, index 80) - offset 80*8 = 640
    font_rom[640] = 8'b00000000;
    font_rom[641] = 8'b00000000;
    font_rom[642] = 8'b11111100;
    font_rom[643] = 8'b10000010;
    font_rom[644] = 8'b10000010;
    font_rom[645] = 8'b11111100;
    font_rom[646] = 8'b10000000;
    font_rom[647] = 8'b10000000;

    // Letter 'q' (ASCII 113, index 81) - offset 81*8 = 648
    font_rom[648] = 8'b00000000;
    font_rom[649] = 8'b00000000;
    font_rom[650] = 8'b01111110;
    font_rom[651] = 8'b10000010;
    font_rom[652] = 8'b10000010;
    font_rom[653] = 8'b01111110;
    font_rom[654] = 8'b00000010;
    font_rom[655] = 8'b00000010;

    // Letter 't' (ASCII 116, index 84) - offset 84*8 = 672
    font_rom[672] = 8'b00100000;
    font_rom[673] = 8'b00100000;
    font_rom[674] = 8'b11111000;
    font_rom[675] = 8'b00100000;
    font_rom[676] = 8'b00100000;
    font_rom[677] = 8'b00100000;
    font_rom[678] = 8'b00100010;
    font_rom[679] = 8'b00011100;

    // Letter 'u' (ASCII 117, index 85) - offset 85*8 = 680
    font_rom[680] = 8'b00000000;
    font_rom[681] = 8'b00000000;
    font_rom[682] = 8'b10000010;
    font_rom[683] = 8'b10000010;
    font_rom[684] = 8'b10000010;
    font_rom[685] = 8'b10000010;
    font_rom[686] = 8'b10000010;
    font_rom[687] = 8'b01111110;

    // Letter 'v' (ASCII 118, index 86) - offset 86*8 = 688
    font_rom[688] = 8'b00000000;
    font_rom[689] = 8'b00000000;
    font_rom[690] = 8'b10000010;
    font_rom[691] = 8'b10000010;
    font_rom[692] = 8'b01000100;
    font_rom[693] = 8'b01000100;
    font_rom[694] = 8'b00101000;
    font_rom[695] = 8'b00010000;

    // Letter 'w' (ASCII 119, index 87) - offset 87*8 = 696
    font_rom[696] = 8'b00000000;
    font_rom[697] = 8'b00000000;
    font_rom[698] = 8'b10000010;
    font_rom[699] = 8'b10000010;
    font_rom[700] = 8'b10101010;
    font_rom[701] = 8'b10101010;
    font_rom[702] = 8'b11010110;
    font_rom[703] = 8'b10000010;

    // Letter 'x' (ASCII 120, index 88) - offset 88*8 = 704
    font_rom[704] = 8'b00000000;
    font_rom[705] = 8'b00000000;
    font_rom[706] = 8'b10000010;
    font_rom[707] = 8'b01000100;
    font_rom[708] = 8'b00101000;
    font_rom[709] = 8'b00101000;
    font_rom[710] = 8'b01000100;
    font_rom[711] = 8'b10000010;

    // Letter 'z' (ASCII 122, index 90) - offset 90*8 = 720
    font_rom[720] = 8'b00000000;
    font_rom[721] = 8'b00000000;
    font_rom[722] = 8'b11111110;
    font_rom[723] = 8'b00000100;
    font_rom[724] = 8'b00001000;
    font_rom[725] = 8'b00010000;
    font_rom[726] = 8'b00100000;
    font_rom[727] = 8'b11111110;

    // '{' (ASCII 123, index 91) - offset 91*8 = 728
    font_rom[728] = 8'b00001100;
    font_rom[729] = 8'b00010000;
    font_rom[730] = 8'b00010000;
    font_rom[731] = 8'b01100000;
    font_rom[732] = 8'b00010000;
    font_rom[733] = 8'b00010000;
    font_rom[734] = 8'b00010000;
    font_rom[735] = 8'b00001100;

    // '|' (ASCII 124, index 92) - offset 92*8 = 736
    font_rom[736] = 8'b00010000;
    font_rom[737] = 8'b00010000;
    font_rom[738] = 8'b00010000;
    font_rom[739] = 8'b00010000;
    font_rom[740] = 8'b00010000;
    font_rom[741] = 8'b00010000;
    font_rom[742] = 8'b00010000;
    font_rom[743] = 8'b00010000;

    // '}' (ASCII 125, index 93) - offset 93*8 = 744
    font_rom[744] = 8'b01100000;
    font_rom[745] = 8'b00010000;
    font_rom[746] = 8'b00010000;
    font_rom[747] = 8'b00001100;
    font_rom[748] = 8'b00010000;
    font_rom[749] = 8'b00010000;
    font_rom[750] = 8'b00010000;
    font_rom[751] = 8'b01100000;

    // '~' (ASCII 126, index 94) - offset 94*8 = 752
    font_rom[752] = 8'b00000000;
    font_rom[753] = 8'b00000000;
    font_rom[754] = 8'b01100010;
    font_rom[755] = 8'b10010010;
    font_rom[756] = 8'b10001100;
    font_rom[757] = 8'b00000000;
    font_rom[758] = 8'b00000000;
    font_rom[759] = 8'b00000000;
end

// LCD initialization commands (ST7789)
localparam MAX_CMDS = 69;
wire [8:0] init_cmd[MAX_CMDS:0];

assign init_cmd[ 0] = 9'h036;
assign init_cmd[ 1] = 9'h170;
assign init_cmd[ 2] = 9'h03A;
assign init_cmd[ 3] = 9'h105;
assign init_cmd[ 4] = 9'h0B2;
assign init_cmd[ 5] = 9'h10C;
assign init_cmd[ 6] = 9'h10C;
assign init_cmd[ 7] = 9'h100;
assign init_cmd[ 8] = 9'h133;
assign init_cmd[ 9] = 9'h133;
assign init_cmd[10] = 9'h0B7;
assign init_cmd[11] = 9'h135;
assign init_cmd[12] = 9'h0BB;
assign init_cmd[13] = 9'h119;
assign init_cmd[14] = 9'h0C0;
assign init_cmd[15] = 9'h12C;
assign init_cmd[16] = 9'h0C2;
assign init_cmd[17] = 9'h101;
assign init_cmd[18] = 9'h0C3;
assign init_cmd[19] = 9'h112;
assign init_cmd[20] = 9'h0C4;
assign init_cmd[21] = 9'h120;
assign init_cmd[22] = 9'h0C6;
assign init_cmd[23] = 9'h10F;
assign init_cmd[24] = 9'h0D0;
assign init_cmd[25] = 9'h1A4;
assign init_cmd[26] = 9'h1A1;
assign init_cmd[27] = 9'h0E0;
assign init_cmd[28] = 9'h1D0;
assign init_cmd[29] = 9'h104;
assign init_cmd[30] = 9'h10D;
assign init_cmd[31] = 9'h111;
assign init_cmd[32] = 9'h113;
assign init_cmd[33] = 9'h12B;
assign init_cmd[34] = 9'h13F;
assign init_cmd[35] = 9'h154;
assign init_cmd[36] = 9'h14C;
assign init_cmd[37] = 9'h118;
assign init_cmd[38] = 9'h10D;
assign init_cmd[39] = 9'h10B;
assign init_cmd[40] = 9'h11F;
assign init_cmd[41] = 9'h123;
assign init_cmd[42] = 9'h0E1;
assign init_cmd[43] = 9'h1D0;
assign init_cmd[44] = 9'h104;
assign init_cmd[45] = 9'h10C;
assign init_cmd[46] = 9'h111;
assign init_cmd[47] = 9'h113;
assign init_cmd[48] = 9'h12C;
assign init_cmd[49] = 9'h13F;
assign init_cmd[50] = 9'h144;
assign init_cmd[51] = 9'h151;
assign init_cmd[52] = 9'h12F;
assign init_cmd[53] = 9'h11F;
assign init_cmd[54] = 9'h11F;
assign init_cmd[55] = 9'h120;
assign init_cmd[56] = 9'h123;
assign init_cmd[57] = 9'h021;
assign init_cmd[58] = 9'h029;
assign init_cmd[59] = 9'h02A; // column
assign init_cmd[60] = 9'h100;
assign init_cmd[61] = 9'h128;
assign init_cmd[62] = 9'h101;
assign init_cmd[63] = 9'h117;
assign init_cmd[64] = 9'h02B; // row
assign init_cmd[65] = 9'h100;
assign init_cmd[66] = 9'h135;
assign init_cmd[67] = 9'h100;
assign init_cmd[68] = 9'h1BB;
assign init_cmd[69] = 9'h02C; // start

// State machine states
localparam INIT_RESET   = 4'b0000;
localparam INIT_PREPARE = 4'b0001;
localparam INIT_WAKEUP  = 4'b0010;
localparam INIT_SNOOZE  = 4'b0011;
localparam INIT_WORKING = 4'b0100;
localparam INIT_DONE    = 4'b0101;

// Timing constants
// For synthesis: use actual millisecond delays at 27 MHz
// For simulation: can reduce these values for faster testing
`ifdef SIMULATION
localparam CNT_100MS = 32'd270;      // 10us for simulation
localparam CNT_120MS = 32'd324;      // 12us for simulation
localparam CNT_200MS = 32'd540;      // 20us for simulation
`else
localparam CNT_100MS = 32'd2700000;  // 100ms at 27 MHz
localparam CNT_120MS = 32'd3240000;  // 120ms at 27 MHz
localparam CNT_200MS = 32'd5400000;  // 200ms at 27 MHz
`endif

reg [ 3:0] init_state;
reg [ 6:0] cmd_index;
reg [31:0] clk_cnt;
reg [ 4:0] bit_loop;

reg [15:0] pixel_cnt;

reg lcd_cs_r;
reg lcd_rs_r;
reg lcd_reset_r;

reg [7:0] spi_data;

assign lcd_resetn = lcd_reset_r;
assign lcd_clk    = ~clk;
assign lcd_cs     = lcd_cs_r;
assign lcd_rs     = lcd_rs_r;
assign lcd_data   = spi_data[7]; // MSB first

// Calculate current pixel position
// We need to track x,y properly as pixel_cnt increments
// Total pixels = 240 x 135 = 32400
reg [7:0] pixel_x_reg;
reg [7:0] pixel_y_reg;

wire [7:0] pixel_x = pixel_x_reg;
wire [7:0] pixel_y = pixel_y_reg;

// Calculate which character we're rendering
// Use bit shifts instead of division for synthesis
wire [4:0] char_col = pixel_x[7:3];  // pixel_x / 8, gives 0-29 (30 columns)
wire [4:0] char_row = pixel_y[7:3];  // pixel_y / 8, gives 0-16 (need 5 bits for values up to 16)
wire [2:0] char_x_offset = pixel_x[2:0];  // pixel_x % 8
wire [2:0] char_y_offset = pixel_y[2:0];  // pixel_y % 8

// Get character from text buffer
wire [9:0] char_addr = char_row * 30 + char_col;
wire [7:0] current_char = text_buffer[char_addr];

// Get font data for current character
// Calculate font ROM address: (char_index * 8) + row
wire [6:0] font_index = (current_char >= 32 && current_char < 128) ?
                         (current_char - 32) : 0;
wire [9:0] font_addr = {font_index, char_y_offset};  // font_index * 8 + char_y_offset
wire [7:0] font_line = font_rom[font_addr];
wire pixel_on = font_line[7 - char_x_offset];

// RGB565 colors - Text rendering with white on black
wire [15:0] pixel_color = pixel_on ? 16'hFFFF : 16'h0000; // White text on black background

// Debug tests (disabled):
// wire [4:0] char_red = current_char[7:3];
// wire [5:0] char_green = {current_char[5:0]};
// wire [4:0] char_blue = current_char[4:0];
// wire [15:0] pixel_color = {char_red, char_green, char_blue};
// wire is_not_space = (current_char != 8'h20);
// wire [15:0] pixel_color = is_not_space ? 16'hF800 : 16'h0000;
// wire [5:0] green_intensity = pixel_y[7:2];
// wire [15:0] pixel_color = {5'b00000, green_intensity, 5'b00000};
// wire first_row = (char_row == 5'd0);
// wire [15:0] pixel_color = first_row ? 16'hF800 : 16'hFFFF;
// wire addr_matches_text = (char_addr < 16);
// wire [15:0] pixel_color = addr_matches_text ? 16'hF800 : 16'hFFFF;

always @(posedge clk or negedge resetn) begin
    if (~resetn) begin
        clk_cnt <= 0;
        cmd_index <= 0;
        init_state <= INIT_RESET;

        lcd_cs_r <= 1;
        lcd_rs_r <= 1;
        lcd_reset_r <= 0;
        spi_data <= 8'hFF;
        bit_loop <= 0;

        pixel_cnt <= 0;
        pixel_x_reg <= 0;
        pixel_y_reg <= 0;
    end else begin

        case (init_state)

            INIT_RESET : begin
                if (clk_cnt == CNT_100MS) begin
                    clk_cnt <= 0;
                    init_state <= INIT_PREPARE;
                    lcd_reset_r <= 1;
                end else begin
                    clk_cnt <= clk_cnt + 1;
                end
            end

            INIT_PREPARE : begin
                if (clk_cnt == CNT_200MS) begin
                    clk_cnt <= 0;
                    init_state <= INIT_WAKEUP;
                end else begin
                    clk_cnt <= clk_cnt + 1;
                end
            end

            INIT_WAKEUP : begin
                if (bit_loop == 0) begin
                    lcd_cs_r <= 0;
                    lcd_rs_r <= 0;
                    spi_data <= 8'h11; // exit sleep
                    bit_loop <= bit_loop + 1;
                end else if (bit_loop == 8) begin
                    lcd_cs_r <= 1;
                    lcd_rs_r <= 1;
                    bit_loop <= 0;
                    init_state <= INIT_SNOOZE;
                end else begin
                    spi_data <= { spi_data[6:0], 1'b1 };
                    bit_loop <= bit_loop + 1;
                end
            end

            INIT_SNOOZE : begin
                if (clk_cnt == CNT_120MS) begin
                    clk_cnt <= 0;
                    init_state <= INIT_WORKING;
                end else begin
                    clk_cnt <= clk_cnt + 1;
                end
            end

            INIT_WORKING : begin
                if (cmd_index == MAX_CMDS + 1) begin
                    init_state <= INIT_DONE;
                end else begin
                    if (bit_loop == 0) begin
                        lcd_cs_r <= 0;
                        lcd_rs_r <= init_cmd[cmd_index][8];
                        spi_data <= init_cmd[cmd_index][7:0];
                        bit_loop <= bit_loop + 1;
                    end else if (bit_loop == 8) begin
                        lcd_cs_r <= 1;
                        lcd_rs_r <= 1;
                        bit_loop <= 0;
                        cmd_index <= cmd_index + 1;
                    end else begin
                        spi_data <= { spi_data[6:0], 1'b1 };
                        bit_loop <= bit_loop + 1;
                    end
                end
            end

            INIT_DONE : begin
                if (pixel_cnt == 32400) begin
                    pixel_cnt <= 0; // Restart refresh
                    pixel_x_reg <= 0;
                    pixel_y_reg <= 0;
                end else begin
                    if (bit_loop == 0) begin
                        lcd_cs_r <= 0;
                        lcd_rs_r <= 1;
                        spi_data <= pixel_color[15:8]; // High byte
                        bit_loop <= bit_loop + 1;
                    end else if (bit_loop == 8) begin
                        spi_data <= pixel_color[7:0]; // Low byte
                        bit_loop <= bit_loop + 1;
                    end else if (bit_loop == 16) begin
                        lcd_cs_r <= 1;
                        lcd_rs_r <= 1;
                        bit_loop <= 0;
                        pixel_cnt <= pixel_cnt + 1;

                        // Update pixel coordinates when we finish a pixel
                        if (pixel_x_reg == 239) begin
                            pixel_x_reg <= 0;
                            if (pixel_y_reg == 134) begin
                                pixel_y_reg <= 0;
                            end else begin
                                pixel_y_reg <= pixel_y_reg + 1;
                            end
                        end else begin
                            pixel_x_reg <= pixel_x_reg + 1;
                        end
                    end else begin
                        spi_data <= { spi_data[6:0], 1'b1 };
                        bit_loop <= bit_loop + 1;
                    end
                end
            end

        endcase

    end
end

endmodule
